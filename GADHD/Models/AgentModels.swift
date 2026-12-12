import Foundation

enum CommandActor: Equatable, Sendable {
    case user
    case agent(id: String)

    var agentID: String? {
        switch self {
        case .user:
            return nil
        case .agent(let id):
            return id
        }
    }
}

enum AgentEventType: String, CaseIterable, Codable, Sendable {
    case work = "agent_work"
    case attach = "agent_attach"
    case merge
    case release
    case promote
    case pin = "agent_pin"
    case unpin = "agent_unpin"
    case undo = "agent_undo"
    case redo = "agent_redo"

    static var agentWork: AgentEventType { .work }
    static var agentAttach: AgentEventType { .attach }
}

typealias ItemEventType = AgentEventType

enum AgentScope: String, CaseIterable, Codable, Hashable, Sendable {
    case read
    case meta
    case work
    case lifecycle
    case merge
    case undo
}

struct AgentGrant: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let tokenHash: String
    var scopes: Set<AgentScope>
    var confirmScopes: Set<AgentScope>
    let createdAt: Date
    var lastUsedAt: Date?
    var revokedAt: Date?

    init(
        id: String = UUID().uuidString,
        name: String,
        tokenHash: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope> = [],
        createdAt: Date,
        lastUsedAt: Date? = nil,
        revokedAt: Date? = nil
    ) {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = normalizedName.isEmpty ? "Agent" : normalizedName
        self.tokenHash = tokenHash.lowercased()
        self.scopes = scopes
        self.confirmScopes = confirmScopes
            .intersection(scopes)
            .intersection([.lifecycle, .merge])
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.revokedAt = revokedAt
    }

    var isRevoked: Bool { revokedAt != nil }

    func allows(_ scope: AgentScope) -> Bool {
        !isRevoked && scopes.contains(scope)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case tokenHash
        case scopes
        case confirmScopes
        case createdAt
        case lastUsedAt
        case revokedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            tokenHash: try container.decode(String.self, forKey: .tokenHash),
            scopes: try container.decodeIfPresent(Set<AgentScope>.self, forKey: .scopes) ?? [],
            confirmScopes: try container.decodeIfPresent(Set<AgentScope>.self, forKey: .confirmScopes) ?? [],
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            lastUsedAt: try container.decodeIfPresent(Date.self, forKey: .lastUsedAt),
            revokedAt: try container.decodeIfPresent(Date.self, forKey: .revokedAt)
        )
    }
}

struct MintedAgent: Equatable, Sendable {
    let grant: AgentGrant
    let token: String
}

enum GraphEventAppendResult: Equatable, Sendable {
    case appended
    case duplicate
}

struct ItemCounts: Codable, Equatable, Sendable {
    let act: Int
    let unAct: Int
    let `defer`: Int
    let forget: Int
    let unforget: Int
    let done: Int
    let reopen: Int
    let agent: Int

    static let zero = ItemCounts()

    init(
        act: Int = 0,
        unAct: Int = 0,
        `defer`: Int = 0,
        forget: Int = 0,
        unforget: Int = 0,
        done: Int = 0,
        reopen: Int = 0,
        agent: Int = 0
    ) {
        self.act = act
        self.unAct = unAct
        self.defer = `defer`
        self.forget = forget
        self.unforget = unforget
        self.done = done
        self.reopen = reopen
        self.agent = agent
    }

    func adding(_ other: ItemCounts) -> ItemCounts {
        ItemCounts(
            act: act + other.act,
            unAct: unAct + other.unAct,
            defer: `defer` + other.defer,
            forget: forget + other.forget,
            unforget: unforget + other.unforget,
            done: done + other.done,
            reopen: reopen + other.reopen,
            agent: agent + other.agent
        )
    }
}

struct ItemMetadataBundle: Equatable, Sendable {
    let sessionId: String?
    let tags: [String]
    let folder: String?
    let tokens: [String: Int]
    let fields: [String: String]
    let summary: String?

    private let projectedSessionIDs: [String]
    private let projectedFolders: [String]

    static let empty = ItemMetadataBundle()

    init(
        sessionId: String? = nil,
        tags: [String] = [],
        folder: String? = nil,
        tokens: [String: Int] = [:],
        fields: [String: String] = [:],
        summary: String? = nil,
        sessionIDs: [String] = [],
        folders: [String] = []
    ) {
        let sessions = Self.orderedUnique(sessionIDs + (sessionId.map { [$0] } ?? []))
        let allFolders = Self.orderedUnique(folders + (folder.map { [$0] } ?? []))

        self.sessionId = sessionId ?? sessions.last
        self.tags = Self.orderedUnique(tags)
        self.folder = folder ?? allFolders.last
        self.tokens = tokens
        self.fields = fields
        self.summary = summary
        self.projectedSessionIDs = sessions
        self.projectedFolders = allFolders
    }

    var sessionIDs: [String] { projectedSessionIDs }
    var sessionIds: [String] { projectedSessionIDs }
    var folders: [String] { projectedFolders }

    static func project(_ bundles: [ItemMetadataBundle]) -> ItemMetadataBundle {
        var sessions: [String] = []
        var tags: [String] = []
        var folders: [String] = []
        var tokens: [String: Int] = [:]
        var fields: [String: String] = [:]
        var summary: String?

        for bundle in bundles {
            sessions.append(contentsOf: bundle.sessionIDs)
            tags.append(contentsOf: bundle.tags)
            folders.append(contentsOf: bundle.folders)
            for (key, value) in bundle.tokens {
                tokens[key, default: 0] += value
            }
            fields.merge(bundle.fields) { _, latest in latest }
            if let latest = bundle.summary {
                summary = latest
            }
        }

        let uniqueSessions = orderedUnique(sessions)
        let uniqueFolders = orderedUnique(folders)
        return ItemMetadataBundle(
            sessionId: uniqueSessions.last,
            tags: orderedUnique(tags),
            folder: uniqueFolders.last,
            tokens: tokens,
            fields: fields,
            summary: summary,
            sessionIDs: uniqueSessions,
            folders: uniqueFolders
        )
    }

    static func merging(_ bundles: [ItemMetadataBundle]) -> ItemMetadataBundle {
        project(bundles)
    }

    func merging(_ other: ItemMetadataBundle) -> ItemMetadataBundle {
        Self.project([self, other])
    }

    private static func orderedUnique<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }
}

extension ItemMetadataBundle: Codable {
    private enum CodingKeys: String, CodingKey {
        case sessionId
        case tags
        case folder
        case tokens
        case fields
        case summary
        case sessionIds
        case folders
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sessionId: try container.decodeIfPresent(String.self, forKey: .sessionId),
            tags: try container.decodeIfPresent([String].self, forKey: .tags) ?? [],
            folder: try container.decodeIfPresent(String.self, forKey: .folder),
            tokens: try container.decodeIfPresent([String: Int].self, forKey: .tokens) ?? [:],
            fields: try container.decodeIfPresent([String: String].self, forKey: .fields) ?? [:],
            summary: try container.decodeIfPresent(String.self, forKey: .summary),
            sessionIDs: try container.decodeIfPresent([String].self, forKey: .sessionIds) ?? [],
            folders: try container.decodeIfPresent([String].self, forKey: .folders) ?? []
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(sessionId, forKey: .sessionId)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(folder, forKey: .folder)
        try container.encode(tokens, forKey: .tokens)
        try container.encode(fields, forKey: .fields)
        try container.encodeIfPresent(summary, forKey: .summary)

        let directSessionIDs = sessionId.map { [$0] } ?? []
        if projectedSessionIDs != directSessionIDs {
            try container.encode(projectedSessionIDs, forKey: .sessionIds)
        }
        let directFolders = folder.map { [$0] } ?? []
        if projectedFolders != directFolders {
            try container.encode(projectedFolders, forKey: .folders)
        }
    }
}

typealias ItemMetadataProjection = ItemMetadataBundle
