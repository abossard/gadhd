import Foundation

enum HTTPTransportError: LocalizedError, Equatable, Sendable {
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The server returned an invalid HTTP response."
        }
    }
}

struct HTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let data: Data

    func header(_ name: String) -> String? {
        if let direct = headers[name.lowercased()] {
            return direct
        }
        return headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var isJSONContentType: Bool {
        guard let contentType = header("content-type")?.lowercased() else {
            return false
        }
        return contentType.contains("json")
    }

    var dataWithoutUTF8BOM: Data {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        if data.count >= 3, data.prefix(3).elementsEqual(bom) {
            return data.dropFirst(3)
        }
        return data
    }
}

protocol HTTPTransporting: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

final class RedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

struct URLSessionHTTPTransport: HTTPTransporting {
    private let session: URLSession
    private let delegate: RedirectBlockingDelegate?

    init(session: URLSession = .shared) {
        self.session = session
        self.delegate = nil
    }

    static func noRedirect() -> URLSessionHTTPTransport {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        let delegate = RedirectBlockingDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        return URLSessionHTTPTransport(session: session, delegate: delegate)
    }

    private init(session: URLSession, delegate: RedirectBlockingDelegate) {
        self.session = session
        self.delegate = delegate
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw HTTPTransportError.invalidResponse
        }

        var headers: [String: String] = [:]
        for (key, value) in httpResponse.allHeaderFields {
            guard let name = key as? String else {
                continue
            }
            headers[name.lowercased()] = String(describing: value)
        }

        return HTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: headers,
            data: data
        )
    }
}
