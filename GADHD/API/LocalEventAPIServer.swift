import Foundation
import Network
import os

// MARK: - Handler Contract

/// What the API reads from the app: the task list and the active database path.
struct LocalAPISnapshot: Equatable, Sendable {
    let databasePath: String
    let tasks: [WorkTask]
}

/// The result of one ingest call. `ingestedCount` counts the signals that changed a task and that the app saved.
struct LocalAPIIngestResult: Equatable, Sendable {
    let ingestedCount: Int
    let taskIDs: [String]
}

/// The only seam between the HTTP server and the app. The server never references `GADHDAppModel`.
protocol LocalEventAPIHandling: Sendable {
    func apiSnapshot() async -> LocalAPISnapshot
    /// Applies the signals in order and saves them. Throws when the save fails.
    /// `taskIDs` lists the tasks that changed.
    func apiIngest(_ signals: [SourceSignal]) async throws -> LocalAPIIngestResult
}

enum LocalEventAPIError: LocalizedError, Equatable, Sendable {
    case alreadyRunning
    case portInUse(UInt16)
    case listenFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "The local API is already running."
        case .portInUse(let port):
            return "Port \(port) is already in use."
        case .listenFailed(let detail):
            return "The local API cannot listen. \(detail)"
        }
    }
}

// MARK: - Loopback HTTP/1.1 Server

/// A JSON HTTP/1.1 server on `127.0.0.1` only. The listener never binds a LAN address.
/// `start(port:)` returns the bound port, so port `0` picks a free port.
final class LocalEventAPIServer: Sendable {
    private static let logger = Logger(subsystem: "com.abossard.GADHD", category: "local-api")
    private static let readTimeout: Duration = .seconds(10)
    private static let drainTimeout: Duration = .seconds(2)

    private struct State {
        var listener: NWListener?
        var port: UInt16 = 0
        var connections: [ObjectIdentifier: NWConnection] = [:]
        /// Ends when the last listener reaches `.cancelled`. Only then is its port free again.
        var closing: Task<Void, Never>?
    }

    private let handler: any LocalEventAPIHandling
    private let queue = DispatchQueue(label: "com.abossard.GADHD.local-api")
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(handler: any LocalEventAPIHandling) {
        self.handler = handler
    }

    deinit {
        stop()
    }

    /// Waits until the listener is `.ready` and returns the port that it bound.
    func start(port: UInt16) async throws -> UInt16 {
        let previousClose = try state.withLock { state -> Task<Void, Never>? in
            guard state.listener == nil else {
                throw LocalEventAPIError.alreadyRunning
            }
            return state.closing
        }
        await previousClose?.value

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw Self.startError(error, port: port)
        }

        let (states, stateContinuation) = AsyncStream.makeStream(of: NWListener.State.self)
        let (closed, closedContinuation) = AsyncStream.makeStream(of: Void.self)
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            // The port is stored before `.ready` reaches `start(port:)`, so a request never sees port 0.
            switch newState {
            case .ready:
                let boundPort = listener?.port?.rawValue ?? port
                self?.state.withLock { $0.port = boundPort }
            case .failed, .waiting:
                self?.stop()
            case .cancelled:
                closedContinuation.finish()
            default:
                break
            }
            stateContinuation.yield(newState)
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        // Start under the lock, so a `stop()` cannot cancel a listener that has not started yet.
        try state.withLock { state in
            guard state.listener == nil else {
                throw LocalEventAPIError.alreadyRunning
            }
            state.listener = listener
            state.closing = Task { for await _ in closed {} }
            listener.start(queue: queue)
        }

        for await newState in states {
            switch newState {
            case .ready:
                let boundPort = state.withLock { $0.port }
                // `stop()` clears the port. Port 0 here means a stop came right after `.ready`.
                guard boundPort != 0 else { throw CancellationError() }
                Self.logger.info("Local API listening on 127.0.0.1:\(boundPort, privacy: .public)")
                return boundPort
            case .failed(let error), .waiting(let error):
                throw Self.startError(error, port: port)
            case .cancelled:
                throw CancellationError()
            case .setup:
                continue
            @unknown default:
                continue
            }
        }
        throw CancellationError()
    }

    /// Cancels the listener and every open connection. A later `start(port:)` waits until the port is free.
    func stop() {
        let (listener, connections) = state.withLock { state -> (NWListener?, [NWConnection]) in
            let stopped = (state.listener, Array(state.connections.values))
            state.listener = nil
            state.port = 0
            state.connections = [:]
            return stopped
        }
        guard let listener else { return }
        listener.cancel()
        for connection in connections {
            connection.cancel()
        }
        Self.logger.info("Local API stopped")
    }

    private static func startError(_ error: any Error, port: UInt16) -> LocalEventAPIError {
        guard case .posix(let code)? = error as? NWError else {
            return .listenFailed(error.localizedDescription)
        }
        return code == .EADDRINUSE ? .portInUse(port) : .listenFailed(POSIXError(code).localizedDescription)
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let accepted = state.withLock { state -> Bool in
            guard state.listener != nil else { return false }
            state.connections[ObjectIdentifier(connection)] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }
        Task { [self] in
            await serve(connection)
        }
    }

    private func serve(_ connection: NWConnection) async {
        defer {
            connection.cancel()
            state.withLock { _ = $0.connections.removeValue(forKey: ObjectIdentifier(connection)) }
        }
        connection.start(queue: queue)

        let readDeadline = Self.cancel(connection, after: Self.readTimeout)
        var parser = LocalAPIRequestParser()
        var request: LocalAPIRequest?
        var rejection: LocalAPIResponse?
        reading: while true {
            guard let chunk = await Self.receive(from: connection) else {
                readDeadline.cancel()
                return
            }
            switch parser.append(chunk.data) {
            case .complete(let parsed):
                request = parsed
                break reading
            case .rejected(let response):
                rejection = response
                break reading
            case .needsContinue:
                await Self.send(LocalAPIResponse.continueInterim, on: connection, context: .defaultMessage)
            case .needsMoreData:
                break
            }
            if chunk.isComplete {
                readDeadline.cancel()
                return
            }
        }
        readDeadline.cancel()

        let response: LocalAPIResponse
        if let rejection {
            response = rejection
        } else if let request {
            let port = state.withLock { $0.port }
            response = await LocalEventAPIRouter.response(for: request, port: port, handler: handler, now: Date())
        } else {
            return
        }
        await Self.send(response.serialized(), on: connection, context: .finalMessage)

        // A rejected request can leave unread body bytes. Closing now would reset the connection and lose the response.
        if rejection != nil {
            await Self.drain(connection)
        }
    }

    private static func cancel(_ connection: NWConnection, after timeout: Duration) -> Task<Void, Never> {
        Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            connection.cancel()
        }
    }

    private static func receive(from connection: NWConnection) async -> (data: Data, isComplete: Bool)? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                continuation.resume(returning: error == nil ? (data ?? Data(), isComplete) : nil)
            }
        }
    }

    private static func send(_ data: Data, on connection: NWConnection, context: NWConnection.ContentContext) async {
        await withCheckedContinuation { continuation in
            connection.send(
                content: data,
                contentContext: context,
                isComplete: true,
                completion: .contentProcessed { _ in continuation.resume() }
            )
        }
    }

    private static func drain(_ connection: NWConnection) async {
        let deadline = cancel(connection, after: drainTimeout)
        defer { deadline.cancel() }
        while let chunk = await receive(from: connection), !chunk.isComplete {}
    }
}

// MARK: - HTTP Messages

enum LocalAPIStatus: Int, Sendable {
    case ok = 200
    case accepted = 202
    case badRequest = 400
    case unauthorized = 401
    case forbidden = 403
    case notFound = 404
    case methodNotAllowed = 405
    case payloadTooLarge = 413
    case headerFieldsTooLarge = 431
    case internalServerError = 500
    case notImplemented = 501

    var reason: String {
        switch self {
        case .ok:
            return "OK"
        case .accepted:
            return "Accepted"
        case .badRequest:
            return "Bad Request"
        case .unauthorized:
            return "Unauthorized"
        case .forbidden:
            return "Forbidden"
        case .notFound:
            return "Not Found"
        case .methodNotAllowed:
            return "Method Not Allowed"
        case .payloadTooLarge:
            return "Payload Too Large"
        case .headerFieldsTooLarge:
            return "Request Header Fields Too Large"
        case .internalServerError:
            return "Internal Server Error"
        case .notImplemented:
            return "Not Implemented"
        }
    }
}

struct LocalAPIRequest: Equatable, Sendable {
    let method: String
    let path: String
    let query: [String: String]
    /// Header names are lowercase.
    let headers: [String: String]
    let body: Data
}

struct LocalAPIResponse: Equatable, Sendable {
    static let continueInterim = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)

    let status: LocalAPIStatus
    let body: Data
    let allow: String?
    let contentType: String
    let additionalHeaders: [String: String]

    init(
        status: LocalAPIStatus,
        body: Data,
        allow: String? = nil,
        contentType: String = "application/json",
        additionalHeaders: [String: String] = [:]
    ) {
        self.status = status
        self.body = body
        self.allow = allow
        self.contentType = contentType
        self.additionalHeaders = additionalHeaders
    }

    static func json(
        _ value: some Encodable,
        status: LocalAPIStatus = .ok,
        contentType: String = "application/json"
    ) -> LocalAPIResponse {
        guard let body = encode(value) else {
            return error(.internalServerError, "Cannot encode the response.")
        }
        return LocalAPIResponse(
            status: status,
            body: body,
            contentType: contentType
        )
    }

    static func error(
        _ status: LocalAPIStatus,
        _ message: String,
        allow: String? = nil,
        additionalHeaders: [String: String] = [:]
    ) -> LocalAPIResponse {
        let body = encode(ErrorBody(error: message)) ?? Data(#"{"error":"Request failed."}"#.utf8)
        return LocalAPIResponse(
            status: status,
            body: body,
            allow: allow,
            additionalHeaders: additionalHeaders
        )
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(status.rawValue) \(status.reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        if let allow {
            head += "Allow: \(allow)\r\n"
        }
        for (name, value) in additionalHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    private struct ErrorBody: Encodable {
        let error: String
    }

    private static func encode(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(value)
    }
}

/// Collects TCP chunks into one request. Pure: it reads no socket and no clock.
struct LocalAPIRequestParser: Sendable {
    static let maxHeaderBytes = 16_384
    static let maxBodyBytes = 1_048_576

    enum Progress: Equatable, Sendable {
        case needsMoreData
        /// The client sent `Expect: 100-continue` and waits for the interim response before it sends the body.
        case needsContinue
        case complete(LocalAPIRequest)
        case rejected(LocalAPIResponse)
    }

    private struct Head: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let contentLength: Int
    }

    private enum HeadResult {
        case parsed(Head)
        case rejected(LocalAPIResponse)
    }

    private static let headerTerminator = Data("\r\n\r\n".utf8)

    private var buffer = Data()
    private var head: Head?
    private var sentContinue = false

    mutating func append(_ chunk: Data) -> Progress {
        buffer.append(chunk)

        if head == nil {
            guard let terminator = buffer.range(of: Self.headerTerminator) else {
                return buffer.count > Self.maxHeaderBytes
                    ? .rejected(.error(.headerFieldsTooLarge, "The request headers are too large."))
                    : .needsMoreData
            }
            guard terminator.lowerBound <= Self.maxHeaderBytes else {
                return .rejected(.error(.headerFieldsTooLarge, "The request headers are too large."))
            }
            switch Self.parseHead(buffer[..<terminator.lowerBound]) {
            case .rejected(let response):
                return .rejected(response)
            case .parsed(let parsed):
                head = parsed
            }
            buffer = Data(buffer[terminator.upperBound...])
        }

        guard let head else { return .needsMoreData }
        if buffer.count >= head.contentLength {
            return .complete(LocalAPIRequest(
                method: head.method,
                path: head.path,
                query: head.query,
                headers: head.headers,
                body: Data(buffer.prefix(head.contentLength))
            ))
        }
        if !sentContinue, head.headers["expect"]?.lowercased() == "100-continue" {
            sentContinue = true
            return .needsContinue
        }
        return .needsMoreData
    }

    private static func parseHead(_ data: Data) -> HeadResult {
        let notHTTP = LocalAPIResponse.error(.badRequest, "The request is not valid HTTP.")
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3,
              requestLine[2].hasPrefix("HTTP/1."),
              let target = URLComponents(string: String(requestLine[1])),
              target.path.hasPrefix("/")
        else {
            return .rejected(notHTTP)
        }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .rejected(notHTTP)
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }

        if headers["transfer-encoding"] != nil {
            return .rejected(.error(
                .notImplemented,
                "Chunked request bodies are not supported. Send a Content-Length header."
            ))
        }
        var contentLength = 0
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }) else {
                return .rejected(.error(.badRequest, "The Content-Length header is not valid."))
            }
            guard let length = Int(raw), length <= maxBodyBytes else {
                return .rejected(.error(.payloadTooLarge, "The request body is larger than 1 MB."))
            }
            contentLength = length
        }

        let query = Dictionary(
            (target.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        return .parsed(Head(
            method: String(requestLine[0]),
            path: target.path,
            query: query,
            headers: headers,
            contentLength: contentLength
        ))
    }
}

// MARK: - Routes

enum LocalEventAPIRouter {
    private struct HealthBody: Encodable {
        let dbPath: String
        let taskCount: Int
        let port: UInt16
        let actingTaskID: String?

        enum CodingKeys: String, CodingKey {
            case status, dbPath, taskCount, port, actingTaskID
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("ok", forKey: .status)
            try container.encode(dbPath, forKey: .dbPath)
            try container.encode(taskCount, forKey: .taskCount)
            try container.encode(port, forKey: .port)
            // An explicit null keeps the response shape stable when no task is acting.
            try container.encode(actingTaskID, forKey: .actingTaskID)
        }
    }

    private struct TasksBody: Encodable {
        let count: Int
        let tasks: [WorkTask]
    }

    private struct IngestBody: Encodable {
        let ingested: Int
        let taskIDs: [String]
    }

    static func response(
        for request: LocalAPIRequest,
        port: UInt16,
        handler: any LocalEventAPIHandling,
        now: Date
    ) async -> LocalAPIResponse {
        // A rebound DNS name reaches this port with a foreign `Host`. Every route answers only to a loopback `Host`.
        guard hasLoopbackHost(request, port: port) else {
            return .error(.forbidden, "Invalid Host header.")
        }

        // Browsers add `Origin` to a cross-site `POST`. curl, Shortcuts, Python, and URLSession do not.
        if request.method == "POST", hasOrigin(request) {
            return .error(.forbidden, "Cross-origin browser requests are not allowed.")
        }

        switch request.path {
        case "/mcp":
            guard request.method == "POST" else { return methodNotAllowed("POST") }
            guard let token = MCPRequestHandler.bearerToken(
                from: request.headers["authorization"]
            ) else {
                return MCPRequestHandler.unauthorized
            }
            guard let mcpPort = handler as? any MCPAgentPort else {
                return .error(.internalServerError, "The MCP service is not available.")
            }
            return await MCPRequestHandler(port: mcpPort).response(
                for: request.body,
                bearerToken: token,
                protocolVersionHeader: request.headers["mcp-protocol-version"],
                methodHeader: request.headers["mcp-method"],
                nameHeader: request.headers["mcp-name"]
            )

        case "/mcp/server-card":
            guard request.method == "GET" else { return methodNotAllowed("GET") }
            return MCPRequestHandler.serverCard(
                host: request.headers["host"] ?? "127.0.0.1",
                port: port,
                context: .bundled()
            )

        case "/v1/health":
            guard request.method == "GET" else { return methodNotAllowed("GET") }
            let snapshot = await handler.apiSnapshot()
            return .json(HealthBody(
                dbPath: snapshot.databasePath,
                taskCount: snapshot.tasks.count,
                port: port,
                actingTaskID: snapshot.tasks.first { $0.lifecycle == .acting }?.id
            ))

        case "/v1/tasks":
            guard request.method == "GET" else { return methodNotAllowed("GET") }
            do {
                let query = try LocalAPITaskQuery(query: request.query)
                let tasks = query.apply(to: await handler.apiSnapshot().tasks)
                return .json(TasksBody(count: tasks.count, tasks: tasks))
            } catch let error as LocalAPIRequestError {
                return .error(.badRequest, error.message)
            } catch {
                return .error(.internalServerError, "Cannot read the tasks.")
            }

        case "/v1/signals", "/v1/events":
            guard request.method == "POST" else { return methodNotAllowed("POST") }
            return await ingest(request.body, handler: handler, now: now)

        default:
            return .error(
                .notFound,
                "Unknown path. Use /mcp, /v1/health, /v1/tasks, or /v1/signals."
            )
        }
    }

    /// The parser joins repeated headers with a comma, so a list of hosts never matches.
    private static func hasLoopbackHost(_ request: LocalAPIRequest, port: UInt16) -> Bool {
        guard let host = request.headers["host"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return ["127.0.0.1", "127.0.0.1:\(port)", "localhost", "localhost:\(port)"].contains(host)
    }

    private static func hasOrigin(_ request: LocalAPIRequest) -> Bool {
        request.headers["origin"] != nil
    }

    private static func methodNotAllowed(_ allowed: String) -> LocalAPIResponse {
        .error(.methodNotAllowed, "Method not allowed. Use \(allowed).", allow: allowed)
    }

    private static func ingest(
        _ body: Data,
        handler: any LocalEventAPIHandling,
        now: Date
    ) async -> LocalAPIResponse {
        do {
            let requests = try LocalEventSignalParser.decode(body)
            var taskURLs: [String: URL] = [:]
            if LocalEventSignalParser.needsTaskURLs(requests) {
                for task in await handler.apiSnapshot().tasks {
                    taskURLs[task.id] = task.url
                }
            }
            let signals = try LocalEventSignalParser.signals(from: requests, now: now, taskURLs: taskURLs)
            guard !signals.isEmpty else {
                return .json(IngestBody(ingested: 0, taskIDs: []))
            }
            do {
                let result = try await handler.apiIngest(signals)
                return .json(IngestBody(ingested: result.ingestedCount, taskIDs: result.taskIDs))
            } catch {
                return .error(.internalServerError, error.localizedDescription)
            }
        } catch let error as LocalAPIRequestError {
            return .error(.badRequest, error.message)
        } catch {
            return .error(.internalServerError, "Cannot ingest the signals.")
        }
    }
}

struct LocalAPIRequestError: Error, Equatable, Sendable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// Filters for `GET /v1/tasks`.
struct LocalAPITaskQuery: Equatable, Sendable {
    let state: AutodoLifecycleState?
    let source: String?
    let limit: Int?

    init(query: [String: String]) throws {
        if let raw = query["state"] {
            guard let state = AutodoLifecycleState(rawValue: raw.lowercased()) else {
                throw LocalAPIRequestError("Unknown state '\(raw)'. Use idle, acting, deferred, forgotten, or done.")
            }
            self.state = state
        } else {
            state = nil
        }
        source = query["source"].flatMap { $0.isEmpty ? nil : $0 }
        if let raw = query["limit"] {
            guard let limit = Int(raw), limit > 0 else {
                throw LocalAPIRequestError("The limit must be a positive whole number.")
            }
            self.limit = limit
        } else {
            limit = nil
        }
    }

    /// `source` matches the provider (`external`) or the adapter ID (`mail:graph`), without case.
    func apply(to tasks: [WorkTask]) -> [WorkTask] {
        let matches = tasks.filter { task in
            if let state, task.lifecycle != state {
                return false
            }
            if let source {
                return task.source.rawValue.caseInsensitiveCompare(source) == .orderedSame
                    || task.sourceID.caseInsensitiveCompare(source) == .orderedSame
            }
            return true
        }
        return limit.map { Array(matches.prefix($0)) } ?? matches
    }
}

// MARK: - Signal JSON

/// One signal object as a client sends it. Every field is optional here. The rules per `type` apply later.
struct LocalAPISignalRequest: Decodable, Sendable {
    let type: String?
    let id: String?
    let sourceID: String?
    let kind: String?
    let title: String?
    let url: String?
    let repository: String?
    let organization: String?
    let labels: [String]?
    let people: [String]?
    let roles: [String]?
    let updatedAt: String?
    let taskID: String?
    let eventID: String?
    let author: String?
    let authorKind: String?
    let preview: String?
    let occurredAt: String?
    let summary: String?
    let remoteState: String?
    let state: String?
}

/// Turns the JSON of `POST /v1/signals` into `SourceSignal` values. Pure apart from generated IDs.
enum LocalEventSignalParser {
    private static let typeHint = "Use upsert, comment, activity, status, or closed."
    private static let fallbackEventURL = URL(string: "https://localhost/event")!
    private static let defaultSourceID = "external:api"

    /// Reads one JSON object or an array of JSON objects.
    static func decode(_ body: Data) throws -> [LocalAPISignalRequest] {
        guard let first = body.first(where: { !" \t\r\n".utf8.contains($0) }) else {
            throw LocalAPIRequestError("The body is empty. Send one JSON object or an array of JSON objects.")
        }
        let decoder = JSONDecoder()
        do {
            switch first {
            case UInt8(ascii: "{"):
                return [try decoder.decode(LocalAPISignalRequest.self, from: body)]
            case UInt8(ascii: "["):
                return try decoder.decode([LocalAPISignalRequest].self, from: body)
            default:
                throw LocalAPIRequestError("Send one JSON object or an array of JSON objects.")
            }
        } catch let error as DecodingError {
            throw LocalAPIRequestError(message(for: error))
        }
    }

    /// A comment without `url` falls back to the URL of its task.
    static func needsTaskURLs(_ requests: [LocalAPISignalRequest]) -> Bool {
        requests.contains { request in
            let type = request.type?.lowercased()
            return (type == "comment" || type == "activity") && trimmed(request.url) == nil
        }
    }

    static func signals(
        from requests: [LocalAPISignalRequest],
        now: Date,
        taskURLs: [String: URL]
    ) throws -> [SourceSignal] {
        // A comment can follow the upsert of its task in the same request.
        var taskURLs = taskURLs
        for request in requests where request.type?.lowercased() == "upsert" {
            if let id = trimmed(request.id), let url = trimmed(request.url).flatMap(URL.init(string:)) {
                taskURLs[id] = url
            }
        }

        let isBatch = requests.count > 1
        return try requests.enumerated().map { index, request in
            do {
                return try signal(from: request, now: now, taskURLs: taskURLs)
            } catch let error as LocalAPIRequestError {
                throw isBatch ? LocalAPIRequestError("Signal \(index + 1): \(error.message)") : error
            }
        }
    }

    private static func signal(
        from request: LocalAPISignalRequest,
        now: Date,
        taskURLs: [String: URL]
    ) throws -> SourceSignal {
        guard let type = trimmed(request.type)?.lowercased() else {
            throw LocalAPIRequestError("Field 'type' is required. \(typeHint)")
        }

        switch type {
        case "upsert":
            let sourceID = trimmed(request.sourceID) ?? defaultSourceID
            let updatedAt = try date(request.updatedAt, field: "updatedAt", default: now)
            return .upsertItem(NormalizedWorkItem(
                canonicalID: trimmed(request.id) ?? "ext:\(sourceID):\(UUID().uuidString)",
                sourceID: sourceID,
                kind: try choice(request.kind, field: "kind", options: [.issue, .pullRequest, .idea], default: .idea),
                remoteState: .open,
                number: nil,
                title: try required(request.title, field: "title"),
                url: try url(request.url, field: "url"),
                repositoryKey: trimmed(request.repository),
                organization: trimmed(request.organization),
                roles: try roles(request.roles),
                labels: texts(request.labels),
                people: texts(request.people),
                parent: nil,
                remoteUpdatedAt: updatedAt,
                createdAt: updatedAt,
                wasHydrated: false
            ))

        case "comment", "activity":
            let taskID = try required(request.taskID, field: "taskID")
            return .humanActivity(
                taskID: taskID,
                sourceID: trimmed(request.sourceID) ?? defaultSourceID,
                activity: RemoteActivity(
                    externalEventID: trimmed(request.eventID) ?? "ext:event:\(UUID().uuidString)",
                    kind: .comment,
                    actorLogin: trimmed(request.author) ?? "External",
                    actorKind: try choice(
                        request.authorKind,
                        field: "authorKind",
                        options: [.human, .viewer, .bot, .system],
                        default: .human
                    ),
                    occurredAt: try date(request.occurredAt, field: "occurredAt", default: now),
                    deepLinkURL: try url(request.url, field: "url") ?? taskURLs[taskID] ?? fallbackEventURL,
                    preview: try required(request.preview, field: "preview")
                )
            )

        case "status":
            return .statusChanged(
                taskID: try required(request.taskID, field: "taskID"),
                patch: SourceStatusPatch(
                    remoteState: try optionalChoice(
                        request.remoteState,
                        field: "remoteState",
                        options: [.open, .closed, .merged]
                    ),
                    labels: request.labels.map(texts),
                    summary: try required(request.summary, field: "summary")
                ),
                occurredAt: try date(request.occurredAt, field: "occurredAt", default: now)
            )

        case "closed":
            return .closedUpstream(
                taskID: try required(request.taskID, field: "taskID"),
                state: try choice(request.state, field: "state", options: [.closed, .merged], default: .closed),
                occurredAt: try date(request.occurredAt, field: "occurredAt", default: now)
            )

        default:
            throw LocalAPIRequestError("Unknown type '\(type)'. \(typeHint)")
        }
    }

    // MARK: - Field Rules

    private static func trimmed(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func texts(_ values: [String]?) -> [String] {
        (values ?? []).compactMap { trimmed($0) }
    }

    private static func required(_ value: String?, field: String) throws -> String {
        guard let text = trimmed(value) else {
            throw LocalAPIRequestError("Field '\(field)' is required.")
        }
        return text
    }

    private static func url(_ value: String?, field: String) throws -> URL? {
        guard let text = trimmed(value) else { return nil }
        guard let url = URL(string: text), url.scheme != nil else {
            throw LocalAPIRequestError("Field '\(field)' must be a full URL.")
        }
        return url
    }

    private static func date(_ value: String?, field: String, default fallback: Date) throws -> Date {
        guard let text = trimmed(value) else { return fallback }
        guard let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) else {
            throw LocalAPIRequestError("Field '\(field)' must be an ISO-8601 date, such as 2026-01-31T09:30:00Z.")
        }
        return date
    }

    private static func choice<T: RawRepresentable>(
        _ value: String?,
        field: String,
        options: [T],
        default fallback: T
    ) throws -> T where T.RawValue == String {
        try optionalChoice(value, field: field, options: options) ?? fallback
    }

    private static func optionalChoice<T: RawRepresentable>(
        _ value: String?,
        field: String,
        options: [T]
    ) throws -> T? where T.RawValue == String {
        guard let text = trimmed(value) else { return nil }
        guard let match = options.first(where: { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame }) else {
            throw LocalAPIRequestError(
                "Field '\(field)' must be one of: \(options.map(\.rawValue).joined(separator: ", "))."
            )
        }
        return match
    }

    private static func roles(_ values: [String]?) throws -> [ParticipationRole] {
        var roles: [ParticipationRole] = []
        for value in values ?? [] {
            guard let role = try optionalChoice(value, field: "roles", options: ParticipationRole.allCases) else {
                throw LocalAPIRequestError("Field 'roles' must not contain an empty value.")
            }
            if !roles.contains(role) {
                roles.append(role)
            }
        }
        return roles
    }

    private static func message(for error: DecodingError) -> String {
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .keyNotFound(_, let context):
            let signal = context.codingPath.first?.intValue.map { "Signal \($0 + 1): " } ?? ""
            guard let field = context.codingPath.last(where: { $0.intValue == nil })?.stringValue else {
                return "\(signal)Each signal must be a JSON object."
            }
            return "\(signal)Field '\(field)' has the wrong type."
        default:
            return "The body is not valid JSON."
        }
    }
}
