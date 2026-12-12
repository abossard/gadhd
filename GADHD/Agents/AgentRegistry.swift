import CryptoKit
import Foundation
import Security

typealias AgentRandomBytes = @Sendable (Int) throws -> [UInt8]

enum AgentRegistryError: Error, Equatable, LocalizedError, Sendable {
    case invalidRandomByteCount(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case .invalidRandomByteCount(let expected, let actual):
            return "Cannot make a token. GADHD expected \(expected) random bytes, but received \(actual)."
        }
    }
}

struct AgentRegistry: Sendable {
    private let randomBytes: AgentRandomBytes

    init(randomBytes: @escaping AgentRandomBytes = AgentRegistry.secureRandomBytes) {
        self.randomBytes = randomBytes
    }

    func mint(
        name: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope> = [],
        now: Date
    ) throws -> MintedAgent {
        let bytes = try randomBytes(32)
        guard bytes.count == 32 else {
            throw AgentRegistryError.invalidRandomByteCount(
                expected: 32,
                actual: bytes.count
            )
        }
        let token = "gadhd_" + Self.base64URL(bytes)
        let grant = AgentGrant(
            name: name,
            tokenHash: Self.hash(token),
            scopes: scopes,
            confirmScopes: confirmScopes,
            createdAt: now
        )
        return MintedAgent(grant: grant, token: token)
    }

    static func mint(
        name: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope> = [],
        now: Date
    ) throws -> MintedAgent {
        try AgentRegistry().mint(
            name: name,
            scopes: scopes,
            confirmScopes: confirmScopes,
            now: now
        )
    }

    static func mint(
        name: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope> = [],
        now: Date,
        randomBytes: @escaping AgentRandomBytes
    ) throws -> MintedAgent {
        try AgentRegistry(randomBytes: randomBytes).mint(
            name: name,
            scopes: scopes,
            confirmScopes: confirmScopes,
            now: now
        )
    }

    func grant(for token: String, in grants: [AgentGrant]) -> AgentGrant? {
        guard Self.isWellFormedToken(token) else { return nil }
        let candidate = Self.hash(token).utf8.map { $0 }
        return grants.first { grant in
            grant.revokedAt == nil
                && Self.constantTimeEqual(candidate, grant.tokenHash.utf8.map { $0 })
        }
    }

    func lookup(token: String, in grants: [AgentGrant]) -> AgentGrant? {
        grant(for: token, in: grants)
    }

    func revoke(_ grant: AgentGrant, at now: Date) -> AgentGrant {
        var next = grant
        next.revokedAt = next.revokedAt ?? now
        return next
    }

    func update(
        _ grant: AgentGrant,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope>
    ) -> AgentGrant {
        var next = grant
        next.scopes = scopes
        next.confirmScopes = confirmScopes
            .intersection(scopes)
            .intersection([.lifecycle, .merge])
        return next
    }

    func touch(_ grant: AgentGrant, at now: Date) -> AgentGrant {
        var next = grant
        next.lastUsedAt = now
        return next
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func isWellFormedToken(_ token: String) -> Bool {
        guard token.hasPrefix("gadhd_") else { return false }
        let payload = token.dropFirst("gadhd_".count)
        guard payload.count == 43 else { return false }
        return payload.allSatisfy { character in
            character.isLetter
                || character.isNumber
                || character == "-"
                || character == "_"
        }
    }

    private static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func secureRandomBytes(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { pointer in
            SecRandomCopyBytes(
                kSecRandomDefault,
                count,
                pointer.baseAddress!
            )
        }
        guard status == errSecSuccess else {
            throw AgentRegistryError.invalidRandomByteCount(expected: count, actual: 0)
        }
        return bytes
    }

    private static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) {
            difference |= left ^ right
        }
        return difference == 0
    }
}
