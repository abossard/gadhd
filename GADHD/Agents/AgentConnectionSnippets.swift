import Foundation

struct AgentConnectionSnippets: Equatable, Sendable {
    let copilotCLI: String
    let claudeCode: String
    let vscodeJSON: String
    let urlAndHeader: String

    init(token: String, url: String) {
        copilotCLI = "copilot mcp add --transport http --header \"Authorization: Bearer \(token)\" gadhd \(url)"
        claudeCode = "claude mcp add --transport http gadhd \(url) --header \"Authorization: Bearer \(token)\""
        urlAndHeader = "URL: \(url)\nAuthorization: Bearer \(token)"

        let object: [String: Any] = [
            "servers": [
                "gadhd": [
                    "type": "http",
                    "url": url,
                    "headers": [
                        "Authorization": "Bearer \(token)"
                    ]
                ]
            ]
        ]
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let json = String(data: data, encoding: .utf8)
        else {
            vscodeJSON = "{}"
            return
        }
        vscodeJSON = json
    }
}
