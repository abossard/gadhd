import CryptoKit
import Foundation

protocol MCPAgentPort: Sendable {
    func mcpGrant(for token: String) async -> AgentGrant?
    func mcpPerformAgentOperation(
        _ operation: AgentOperation,
        token: String
    ) async throws -> AgentOutcome
}

extension GADHDAppModel: MCPAgentPort {
    func mcpGrant(for token: String) async -> AgentGrant? {
        _ = await apiSnapshot()
        return AgentRegistry().grant(for: token, in: agents)
    }

    func mcpPerformAgentOperation(
        _ operation: AgentOperation,
        token: String
    ) async throws -> AgentOutcome {
        try await performAgentOperation(operation, token: token)
    }
}

enum MCPProtocolVersion {
    static let latest = "2026-07-28"
    static let supported = [latest, "2025-11-25", "2025-06-18"]
}

struct MCPServerIdentity: Equatable, Sendable {
    let name = "com.abossard/gadhd"
    let title = "GADHD"
    let description = "A local work queue for agents on this Mac."
    let version: String

    static func bundled() -> MCPServerIdentity {
        let version = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return MCPServerIdentity(version: version ?? "1.0")
    }

    var json: JSONValue {
        .object([
            "name": .string(name),
            "title": .string(title),
            "version": .string(version),
            "description": .string(description)
        ])
    }
}

struct MCPServerContext: Sendable {
    let identity: MCPServerIdentity
    let skill: MCPSkill?

    static func bundled() -> MCPServerContext {
        MCPServerContext(
            identity: .bundled(),
            skill: MCPSkill.bundled()
        )
    }
}

struct MCPSkill: Equatable, Sendable {
    static let uri = "skill://gadhd/SKILL.md"

    let data: Data
    let name: String
    let description: String
    let digest: String

    var text: String? {
        String(data: data, encoding: .utf8)
    }

    var entry: JSONValue {
        .object([
            "uri": .string(Self.uri),
            "frontmatter": .object([
                "name": .string(name),
                "description": .string(description)
            ]),
            "resources": .array([
                .object([
                    "uri": .string(Self.uri),
                    "digest": .string(digest),
                    "size": .integer(data.count)
                ])
            ])
        ])
    }

    var resource: JSONValue {
        .object([
            "uri": .string(Self.uri),
            "name": .string(name),
            "title": .string("\(title) Skill"),
            "description": .string(description),
            "mimeType": .string("text/markdown"),
            "size": .integer(data.count)
        ])
    }

    private var title: String {
        name.prefix(1).uppercased() + name.dropFirst()
    }

    static func bundled() -> MCPSkill? {
        let bundle = Bundle.main
        let directURLs = [
            bundle.url(forResource: "SKILL", withExtension: "md", subdirectory: "gadhd"),
            bundle.url(forResource: "SKILL", withExtension: "md", subdirectory: "Skill/gadhd"),
            bundle.url(forResource: "SKILL", withExtension: "md"),
        ]
        .compactMap { $0 }

        let discoveredURL = bundle.resourceURL.flatMap { resourceURL in
            FileManager.default.enumerator(
                at: resourceURL,
                includingPropertiesForKeys: nil
            )?
            .compactMap { $0 as? URL }
            .first {
                $0.lastPathComponent == "SKILL.md"
                    && $0.deletingLastPathComponent().lastPathComponent == "gadhd"
            }
        }

        return (directURLs + [discoveredURL].compactMap { $0 })
            .lazy
            .compactMap(Self.load)
            .first
    }

    private static func load(from url: URL) -> MCPSkill? {
        guard let data = try? Data(contentsOf: url),
              let frontmatter = frontmatter(in: data),
              let name = frontmatter["name"],
              let description = frontmatter["description"]
        else {
            return nil
        }

        let hex = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        return MCPSkill(
            data: data,
            name: name,
            description: description,
            digest: "sha256:\(hex)"
        )
    }

    private static func frontmatter(in data: Data) -> [String: String]? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        guard lines.first == "---",
              let end = lines.dropFirst().firstIndex(of: "---")
        else {
            return nil
        }

        var values: [String: String] = [:]
        for line in lines[lines.index(after: lines.startIndex)..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\""))
                || (value.hasPrefix("'") && value.hasSuffix("'"))
            {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }
}
