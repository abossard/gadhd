import CryptoKit
import Foundation
import Testing
@testable import GADHD

@Suite("GADHD MCP server")
@MainActor
struct MCPServerTests {
    @Test(arguments: MCPMethodCase.allCases, MCPAuthCase.allCases)
    fileprivate func authenticatesEveryMethod(
        _ method: MCPMethodCase,
        _ auth: MCPAuthCase
    ) async throws {
        let fixture = try await MCPTestFixture.make(
            scopes: Set(AgentScope.allCases)
        )
        defer { fixture.server.stop() }

        let exchange = try await fixture.post(
            body: method.body,
            authorization: auth.header(in: fixture)
        )
        let expectedStatus = auth == .valid
            ? method.validStatus
            : HTTPStatus.unauthorized
        #expect(exchange.response.statusCode == expectedStatus.rawValue)
        #expect(exchange.response.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(exchange.response.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)

        if auth != .valid {
            #expect(
                exchange.response.value(forHTTPHeaderField: "WWW-Authenticate")
                    == #"Bearer realm="GADHD""#
            )
            #expect(exchange.data.count > 0)
            return
        }
        if method.isNotification {
            #expect(exchange.data.isEmpty)
            return
        }
        let object = try jsonObject(exchange.data)
        #expect(object["jsonrpc"] as? String == "2.0")
        #expect(object["id"] != nil)
    }

    @Test(arguments: MCPToolScopeCase.allCases)
    fileprivate func listsOnlyToolsAllowedByTheGrant(
        _ testCase: MCPToolScopeCase
    ) async throws {
        let fixture = try await MCPTestFixture.make(scopes: testCase.scopes)
        defer { fixture.server.stop() }

        let exchange = try await fixture.rpc(
            method: "tools/list",
            id: 1,
            params: [:]
        )
        let result = try rpcResult(exchange.data)
        let tools = try objects(result["tools"])
        #expect(Set(tools.compactMap { $0["name"] as? String }) == testCase.expectedNames)
        for tool in tools {
            #expect(tool["title"] is String)
            #expect(tool["description"] is String)
            #expect(tool["inputSchema"] is [String: Any])
            #expect(tool["annotations"] is [String: Any])
        }
    }

    @Test
    func treatsAScopeDeniedKnownToolAsUnknown() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        let exchange = try await fixture.rpc(
            method: "tools/call",
            id: 2,
            params: [
                "name": "gadhd_act",
                "arguments": [
                    "itemId": "missing",
                    "idempotencyKey": "denied"
                ]
            ]
        )
        let error = try rpcError(exchange.data)
        #expect(error["code"] as? Int == -32602)
        #expect(error["message"] as? String == "Unknown tool")
    }

    @Test
    func returnsToolArgumentsAndOperationErrorsAsToolErrors() async throws {
        let fixture = try await MCPTestFixture.make(
            scopes: [.read, .lifecycle]
        )
        defer { fixture.server.stop() }

        let badArguments = try await fixture.rpc(
            method: "tools/call",
            id: 3,
            params: [
                "name": "gadhd_get_item",
                "arguments": [:]
            ]
        )
        let badResult = try rpcResult(badArguments.data)
        #expect(badResult["isError"] as? Bool == true)
        #expect(
            (badResult["structuredContent"] as? [String: Any])?["error"] as? String
                == "Argument 'id' must be a non-empty string."
        )

        let operationError = try await fixture.rpc(
            method: "tools/call",
            id: 4,
            params: [
                "name": "gadhd_get_item",
                "arguments": ["id": "missing"]
            ]
        )
        let operationResult = try rpcResult(operationError.data)
        #expect(operationResult["isError"] as? Bool == true)
        #expect(
            (operationResult["structuredContent"] as? [String: Any])?["error"] as? String
                == "The item missing was not found."
        )
    }

    @Test
    func recordsOneAgentWorkEventWithoutStartingTheItem() async throws {
        let fixture = try await MCPTestFixture.make(
            scopes: [.read, .work]
        )
        defer { fixture.server.stop() }
        let item = try #require(fixture.model.addLocalIdea("MCP work"))

        let arguments: [String: Any] = [
            "itemId": item.id,
            "idempotencyKey": "work-1",
            "summary": "Read and update the item",
            "sessionId": "session-1",
            "folder": "/Users/test/project",
            "tokens": ["input": 12, "output": 5]
        ]
        let first = try await fixture.rpc(
            method: "tools/call",
            id: 5,
            params: [
                "name": "gadhd_record_work",
                "arguments": arguments
            ]
        )
        let firstResult = try rpcResult(first.data)
        let firstStructured = try object(firstResult["structuredContent"])
        #expect(firstResult["isError"] as? Bool == false)
        #expect(firstStructured["tool"] as? String == "gadhd_record_work")
        #expect(firstStructured["itemID"] as? String == item.id)
        #expect(firstResult["content"] is [[String: Any]])
        let compact = try stringContent(firstResult)
        #expect(compact == compactJSON(firstStructured))

        let detailExchange = try await fixture.rpc(
            method: "tools/call",
            id: 6,
            params: [
                "name": "gadhd_get_item",
                "arguments": ["id": item.id]
            ]
        )
        let detail = try object(
            (try rpcResult(detailExchange.data))["structuredContent"]
        )
        let detailItem = try object(detail["item"])
        let summary = try object(detailItem["summary"])
        let counts = try object(summary["counts"])
        let ownCounts = try object(summary["ownCounts"])
        #expect(summary["lifecycle"] as? String == "idle")
        #expect(counts["agent"] as? Int == 1)
        #expect(ownCounts["agent"] as? Int == 1)
        #expect((try objects(detailItem["activeIntervals"])).isEmpty)

        let second = try await fixture.rpc(
            method: "tools/call",
            id: 7,
            params: [
                "name": "gadhd_record_work",
                "arguments": arguments
            ]
        )
        let duplicate = try object(
            (try rpcResult(second.data))["structuredContent"]
        )
        #expect(duplicate["status"] as? String == "duplicate")
        #expect(duplicate["tool"] as? String == "gadhd_record_work")
        #expect(duplicate["itemID"] as? String == item.id)
        #expect(fixture.model.itemCounts[item.id]?.agent == 1)
    }

    @Test
    func returnsPendingUntilTheUserConfirmsInGADHD() async throws {
        let fixture = try await MCPTestFixture.make(
            scopes: [.lifecycle],
            confirmScopes: [.lifecycle]
        )
        defer { fixture.server.stop() }
        let item = try #require(fixture.model.addLocalIdea("Confirm MCP action"))

        let exchange = try await fixture.rpc(
            method: "tools/call",
            id: 8,
            params: [
                "name": "gadhd_act",
                "arguments": [
                    "itemId": item.id,
                    "idempotencyKey": "pending-act-1"
                ]
            ]
        )
        let structured = try object(
            (try rpcResult(exchange.data))["structuredContent"]
        )
        let actionID = try requiredString(structured["actionId"])
        #expect(structured["status"] as? String == "pending")
        #expect(
            structured["message"] as? String
                == "Confirm this action in GADHD."
        )
        #expect(fixture.model.pendingAgentActions.count == 1)
        #expect(fixture.model.actingTask == nil)

        let outcome = try await fixture.model.approvePendingAgentAction(
            id: actionID
        )
        if case .done = outcome {
            #expect(fixture.model.actingTask?.id == item.id)
        } else {
            Issue.record("The confirmed operation did not complete.")
        }
    }

    @Test
    func validatesBothProtocolEras() async throws {
        let fixture = try await MCPTestFixture.make(
            scopes: Set(AgentScope.allCases)
        )
        defer { fixture.server.stop() }

        let initialize = try await fixture.post(
            body: jsonData([
                "jsonrpc": "2.0",
                "id": 9,
                "method": "initialize",
                "params": [
                    "protocolVersion": "2025-06-18",
                    "capabilities": [:],
                    "clientInfo": [
                        "name": "MCP Test",
                        "version": "1"
                    ]
                ]
            ]),
            authorization: fixture.validAuthorization,
            protocolVersion: nil
        )
        let initializeResult = try rpcResult(initialize.data)
        #expect(initializeResult["protocolVersion"] as? String == "2025-06-18")
        #expect(initializeResult["resultType"] == nil)
        #expect(initializeResult["capabilities"] is [String: Any])

        let initialized = try await fixture.post(
            body: jsonData([
                "jsonrpc": "2.0",
                "method": "notifications/initialized",
                "params": [:]
            ]),
            authorization: fixture.validAuthorization,
            protocolVersion: "2025-06-18"
        )
        #expect(initialized.response.statusCode == HTTPStatus.accepted.rawValue)
        #expect(initialized.data.isEmpty)

        let discover = try await fixture.rpc(
            method: "server/discover",
            id: 10,
            params: [:]
        )
        let discoverResult = try rpcResult(discover.data)
        #expect(discoverResult["resultType"] as? String == "complete")
        #expect(
            (discoverResult["supportedVersions"] as? [String])
                == MCPProtocolVersion.supported
        )
        #expect(discoverResult["_meta"] is [String: Any])
    }

    @Test
    func rejectsAnUnsupportedProtocolVersionHeader() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        let exchange = try await fixture.post(
            body: jsonData([
                "jsonrpc": "2.0",
                "id": 11,
                "method": "ping",
                "params": [:]
            ]),
            authorization: fixture.validAuthorization,
            protocolVersion: "2099-01-01"
        )
        #expect(exchange.response.statusCode == HTTPStatus.badRequest.rawValue)
        let error = try rpcError(exchange.data)
        #expect(error["code"] as? Int == -32022)
        #expect(
            (error["data"] as? [String: Any])?["requested"] as? String
                == "2099-01-01"
        )
    }

    @Test
    func validatesModernMirroredHeaders() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }
        var request = URLRequest(url: fixture.mcpURL)
        request.httpMethod = "POST"
        request.setValue(
            fixture.validAuthorization,
            forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            MCPProtocolVersion.latest,
            forHTTPHeaderField: "MCP-Protocol-Version"
        )
        request.setValue("tools/list", forHTTPHeaderField: "Mcp-Method")
        request.httpBody = MCPMethodCase.toolsList.body

        let (_, response) = try await URLSession(configuration: .ephemeral)
            .data(for: request)
        let http = try requiredHTTP(response)
        #expect(http.statusCode == HTTPStatus.ok.rawValue)

        request.setValue("tools/call", forHTTPHeaderField: "Mcp-Method")
        let (data, mismatchResponse) = try await URLSession(
            configuration: .ephemeral
        ).data(for: request)
        #expect(
            try requiredHTTP(mismatchResponse).statusCode
                == HTTPStatus.badRequest.rawValue
        )
        #expect(try rpcError(data)["code"] as? Int == -32020)
    }

    @Test(arguments: [HTTPMethod.get, .delete])
    fileprivate func rejectsUnsupportedMCPMethods(
        _ method: HTTPMethod
    ) async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        var request = URLRequest(url: fixture.mcpURL)
        request.httpMethod = method.rawValue
        let (_, response) = try await URLSession(configuration: .ephemeral)
            .data(for: request)
        let http = try requiredHTTP(response)
        #expect(http.statusCode == HTTPStatus.methodNotAllowed.rawValue)
        #expect(http.value(forHTTPHeaderField: "Allow") == "POST")
    }

    @Test
    func enforcesOriginHostBatchAndNotificationTransportRules() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        var originRequest = URLRequest(url: fixture.mcpURL)
        originRequest.httpMethod = "POST"
        originRequest.setValue(
            fixture.validAuthorization,
            forHTTPHeaderField: "Authorization"
        )
        originRequest.setValue(
            MCPProtocolVersion.latest,
            forHTTPHeaderField: "MCP-Protocol-Version"
        )
        originRequest.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        originRequest.httpBody = MCPMethodCase.ping.body
        let (_, originResponse) = try await URLSession(configuration: .ephemeral)
            .data(for: originRequest)
        #expect(try requiredHTTP(originResponse).statusCode == HTTPStatus.forbidden.rawValue)

        let badHost = await LocalEventAPIRouter.response(
            for: LocalAPIRequest(
                method: "POST",
                path: "/mcp",
                query: [:],
                headers: [
                    "host": "evil.example:\(fixture.port)",
                    "authorization": fixture.validAuthorization
                ],
                body: MCPMethodCase.ping.body
            ),
            port: fixture.port,
            handler: fixture.model,
            now: Date()
        )
        #expect(badHost.status == .forbidden)

        let batch = try await fixture.post(
            body: Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8),
            authorization: fixture.validAuthorization
        )
        #expect(batch.response.statusCode == HTTPStatus.ok.rawValue)
        #expect(try rpcError(batch.data)["code"] as? Int == -32600)

        let notification = try await fixture.post(
            body: MCPMethodCase.initialized.body,
            authorization: fixture.validAuthorization
        )
        #expect(notification.response.statusCode == HTTPStatus.accepted.rawValue)
        #expect(notification.data.isEmpty)
    }

    @Test
    func servesAPublicWellFormedServerCard() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        let (data, response) = try await URLSession(configuration: .ephemeral)
            .data(from: fixture.baseURL.appendingPathComponent("mcp/server-card"))
        let http = try requiredHTTP(response)
        #expect(http.statusCode == HTTPStatus.ok.rawValue)
        #expect(
            http.value(forHTTPHeaderField: "Content-Type")
                == "application/mcp-server-card+json"
        )
        let card = try jsonObject(data)
        #expect(
            card["$schema"] as? String
                == "https://static.modelcontextprotocol.io/schemas/v1/server-card.schema.json"
        )
        #expect(card["name"] as? String == "com.abossard/gadhd")
        #expect(card["title"] as? String == "GADHD")
        #expect(card["description"] is String)
        #expect(card["version"] is String)
        let remote = try #require(
            try objects(card["remotes"]).first
        )
        let remoteURL = try requiredString(remote["url"])
        #expect(remoteURL == "http://127.0.0.1:\(fixture.port)/mcp")
        let header = try #require(try objects(remote["headers"]).first)
        #expect(header["name"] as? String == "Authorization")
        #expect(header["value"] as? String == "Bearer {token}")
        #expect(card["_meta"] is [String: Any])
    }

    @Test
    func servesTheSkillManifestDigestAndBytesTogether() async throws {
        let fixture = try await MCPTestFixture.make(scopes: [.read])
        defer { fixture.server.stop() }

        let list = try await fixture.rpc(
            method: "skills/list",
            id: 12,
            params: [:]
        )
        let listedSkill = try #require(
            try objects((try rpcResult(list.data))["skills"]).first
        )
        let resource = try #require(
            try objects(listedSkill["resources"]).first
        )
        #expect(listedSkill["uri"] as? String == MCPSkill.uri)
        let expectedDigest = try requiredString(resource["digest"])
        let expectedSize = try #require(resource["size"] as? Int)

        let get = try await fixture.rpc(
            method: "skills/get",
            id: 13,
            params: ["uri": MCPSkill.uri]
        )
        let fetchedSkill = try object(
            (try rpcResult(get.data))["skill"]
        )
        #expect(fetchedSkill["uri"] as? String == MCPSkill.uri)
        #expect(fetchedSkill["frontmatter"] is [String: Any])

        let read = try await fixture.rpc(
            method: "resources/read",
            id: 14,
            params: ["uri": MCPSkill.uri]
        )
        let content = try #require(
            try objects((try rpcResult(read.data))["contents"]).first
        )
        let text = try requiredString(content["text"])
        let bytes = Data(text.utf8)
        let digest = SHA256.hash(data: bytes)
            .map { String(format: "%02x", $0) }
            .joined()
        #expect(expectedDigest == "sha256:\(digest)")
        #expect(expectedSize == bytes.count)
        #expect(content["mimeType"] as? String == "text/markdown")
        #expect(text.hasPrefix("---\nname: gadhd"))
    }
}

private enum HTTPStatus: Int, Sendable {
    case ok = 200
    case accepted = 202
    case badRequest = 400
    case unauthorized = 401
    case forbidden = 403
    case notFound = 404
    case methodNotAllowed = 405
}

private enum HTTPMethod: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case get = "GET"
    case delete = "DELETE"

    var testDescription: String { rawValue }
}

private enum MCPAuthCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case missing
    case malformed
    case unknown
    case revoked
    case valid

    var testDescription: String { rawValue }

    @MainActor
    func header(in fixture: MCPTestFixture) -> String? {
        switch self {
        case .missing:
            return nil
        case .malformed:
            return "Basic invalid"
        case .unknown:
            return "Bearer gadhd_\(String(repeating: "z", count: 43))"
        case .revoked:
            return fixture.revokedAuthorization
        case .valid:
            return fixture.validAuthorization
        }
    }
}

private enum MCPMethodCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case initialize
    case ping
    case discover
    case toolsList
    case toolsCall
    case resourcesList
    case resourcesRead
    case templatesList
    case skillsList
    case skillsGet
    case initialized
    case unknown

    var testDescription: String { rawValue }

    var isNotification: Bool { self == .initialized }

    var validStatus: HTTPStatus {
        if isNotification { return .accepted }
        if self == .unknown { return .notFound }
        return .ok
    }

    var method: String {
        switch self {
        case .initialize: return "initialize"
        case .ping: return "ping"
        case .discover: return "server/discover"
        case .toolsList: return "tools/list"
        case .toolsCall: return "tools/call"
        case .resourcesList: return "resources/list"
        case .resourcesRead: return "resources/read"
        case .templatesList: return "resources/templates/list"
        case .skillsList: return "skills/list"
        case .skillsGet: return "skills/get"
        case .initialized: return "notifications/initialized"
        case .unknown: return "unknown/method"
        }
    }

    var params: [String: Any] {
        var value: [String: Any]
        switch self {
        case .initialize:
            value = [
                "protocolVersion": MCPProtocolVersion.latest,
                "capabilities": [:],
                "clientInfo": [
                    "name": "MCP Test",
                    "version": "1"
                ]
            ]
        case .toolsCall:
            value = [
                "name": "gadhd_list_items",
                "arguments": [:]
            ]
        case .resourcesRead:
            value = ["uri": MCPSkill.uri]
        case .skillsGet:
            value = ["uri": MCPSkill.uri]
        case .ping, .discover, .toolsList, .resourcesList,
             .templatesList, .skillsList, .initialized, .unknown:
            value = [:]
        }
        value["_meta"] = [
            "io.modelcontextprotocol/protocolVersion": MCPProtocolVersion.latest,
            "io.modelcontextprotocol/clientInfo": [
                "name": "MCP Test",
                "version": "1"
            ],
            "io.modelcontextprotocol/clientCapabilities": [:]
        ]
        return value
    }

    var body: Data {
        var request: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method,
            "params": params
        ]
        if !isNotification {
            request["id"] = 1
        }
        return try! jsonData(request)
    }
}

private struct MCPToolScopeCase: Sendable, CustomTestStringConvertible {
    let scopes: Set<AgentScope>

    var testDescription: String {
        scopes.map(\.rawValue).sorted().joined(separator: "-")
    }

    var expectedNames: Set<String> {
        let grant = AgentGrant(
            id: "scope",
            name: "Scope",
            tokenHash: String(repeating: "a", count: 64),
            scopes: scopes,
            createdAt: Date(timeIntervalSince1970: 0)
        )
        return Set(AgentToolCatalog.tools(for: grant).map(\.name))
    }

    static var allCases: [MCPToolScopeCase] {
        AgentScope.allCases.map {
            MCPToolScopeCase(scopes: [$0])
        }
    }
}

@MainActor
private final class MCPTestFixture {
    let model: GADHDAppModel
    let server: LocalEventAPIServer
    let port: UInt16
    let validToken: String
    let revokedToken: String

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    var mcpURL: URL {
        baseURL.appendingPathComponent("mcp")
    }

    var validAuthorization: String {
        "Bearer \(validToken)"
    }

    var revokedAuthorization: String {
        "Bearer \(revokedToken)"
    }

    private init(
        model: GADHDAppModel,
        server: LocalEventAPIServer,
        port: UInt16,
        validToken: String,
        revokedToken: String
    ) {
        self.model = model
        self.server = server
        self.port = port
        self.validToken = validToken
        self.revokedToken = revokedToken
    }

    static func make(
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope> = []
    ) async throws -> MCPTestFixture {
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )
        let valid = try model.mintAgent(
            name: "Valid",
            scopes: scopes,
            confirmScopes: confirmScopes
        )
        let revoked = try model.mintAgent(
            name: "Revoked",
            scopes: scopes,
            confirmScopes: confirmScopes
        )
        _ = model.revokeAgent(id: revoked.grant.id)
        let server = LocalEventAPIServer(handler: model)
        let port = try await server.start(port: 0)
        return MCPTestFixture(
            model: model,
            server: server,
            port: port,
            validToken: valid.token,
            revokedToken: revoked.token
        )
    }

    func rpc(
        method: String,
        id: Int,
        params: [String: Any]
    ) async throws -> MCPExchange {
        var values = params
        values["_meta"] = [
            "io.modelcontextprotocol/protocolVersion": MCPProtocolVersion.latest,
            "io.modelcontextprotocol/clientInfo": [
                "name": "MCP Test",
                "version": "1"
            ],
            "io.modelcontextprotocol/clientCapabilities": [:]
        ]
        return try await post(
            body: jsonData([
                "jsonrpc": "2.0",
                "id": id,
                "method": method,
                "params": values
            ]),
            authorization: validAuthorization
        )
    }

    func post(
        body: Data,
        authorization: String?,
        protocolVersion: String? = MCPProtocolVersion.latest
    ) async throws -> MCPExchange {
        var request = URLRequest(url: mcpURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            "application/json, text/event-stream",
            forHTTPHeaderField: "Accept"
        )
        if let protocolVersion {
            request.setValue(
                protocolVersion,
                forHTTPHeaderField: "MCP-Protocol-Version"
            )
            if protocolVersion == MCPProtocolVersion.latest {
                let object = (try? jsonObject(body)) ?? [:]
                if let method = object["method"] as? String {
                    request.setValue(method, forHTTPHeaderField: "Mcp-Method")
                }
                let params = object["params"] as? [String: Any]
                if let name = params?["name"] as? String {
                    request.setValue(name, forHTTPHeaderField: "Mcp-Name")
                } else if let uri = params?["uri"] as? String {
                    request.setValue(uri, forHTTPHeaderField: "Mcp-Name")
                }
            }
        }
        if let authorization {
            request.setValue(
                authorization,
                forHTTPHeaderField: "Authorization"
            )
        }
        request.httpBody = body
        let (data, response) = try await URLSession(
            configuration: .ephemeral
        ).data(for: request)
        return MCPExchange(
            data: data,
            response: try requiredHTTP(response)
        )
    }
}

private struct MCPExchange: Sendable {
    let data: Data
    let response: HTTPURLResponse
}

private enum MCPTestError: Error {
    case shape(String)
}

private func jsonData(_ value: Any) throws -> Data {
    try JSONSerialization.data(
        withJSONObject: value,
        options: [.sortedKeys]
    )
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data)
        as? [String: Any]
    else {
        throw MCPTestError.shape("Expected a JSON object.")
    }
    return object
}

private func rpcResult(_ data: Data) throws -> [String: Any] {
    guard let result = (try jsonObject(data))["result"]
        as? [String: Any]
    else {
        throw MCPTestError.shape("Expected a JSON-RPC result.")
    }
    return result
}

private func rpcError(_ data: Data) throws -> [String: Any] {
    guard let error = (try jsonObject(data))["error"]
        as? [String: Any]
    else {
        throw MCPTestError.shape("Expected a JSON-RPC error.")
    }
    return error
}

private func objects(_ value: Any?) throws -> [[String: Any]] {
    guard let values = value as? [Any] else {
        throw MCPTestError.shape("Expected a JSON array.")
    }
    return try values.map {
        guard let object = $0 as? [String: Any] else {
            throw MCPTestError.shape("Expected an array of JSON objects.")
        }
        return object
    }
}

private func object(_ value: Any?) throws -> [String: Any] {
    guard let object = value as? [String: Any] else {
        throw MCPTestError.shape("Expected a JSON object.")
    }
    return object
}

private func requiredString(_ value: Any?) throws -> String {
    guard let string = value as? String else {
        throw MCPTestError.shape("Expected a string.")
    }
    return string
}

private func stringContent(_ result: [String: Any]) throws -> String {
    let content = try objects(result["content"])
    return try requiredString(content.first?["text"])
}

private func compactJSON(_ value: [String: Any]) -> String {
    let data = try! jsonData(value)
    return String(decoding: data, as: UTF8.self)
}

private func requiredHTTP(_ response: URLResponse) throws -> HTTPURLResponse {
    guard let http = response as? HTTPURLResponse else {
        throw MCPTestError.shape("Expected an HTTP response.")
    }
    return http
}
