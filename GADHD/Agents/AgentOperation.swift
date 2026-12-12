import Foundation

enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer() {
            if container.decodeNil() {
                self = .null
                return
            }
            if let value = try? container.decode(Bool.self) {
                self = .bool(value)
                return
            }
            if let value = try? container.decode(Int.self) {
                self = .integer(value)
                return
            }
            if let value = try? container.decode(Double.self) {
                self = .number(value)
                return
            }
            if let value = try? container.decode(String.self) {
                self = .string(value)
                return
            }
            if let value = try? container.decode([JSONValue].self) {
                self = .array(value)
                return
            }
            if let value = try? container.decode([String: JSONValue].self) {
                self = .object(value)
                return
            }
        }
        throw DecodingError.dataCorrupted(
            .init(
                codingPath: decoder.codingPath,
                debugDescription: "The value is not valid JSON."
            )
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .integer(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let values):
            try container.encode(values)
        case .object(let values):
            try container.encode(values)
        }
    }
}

enum AgentItemStateFilter: String, CaseIterable, Codable, Sendable {
    case all
    case open
    case closed
}

enum AgentItemSourceFilter: String, CaseIterable, Codable, Sendable {
    case all
    case github
    case azureDevOps
    case local
    case external
}

enum AgentOperation: Equatable, Sendable {
    case listItems(
        query: String?,
        state: AgentItemStateFilter,
        source: AgentItemSourceFilter,
        tag: String?,
        folder: String?,
        limit: Int
    )
    case getItem(id: String)
    case readCounts(id: String?)
    case recordWork(itemId: String, key: String, bundle: ItemMetadataBundle)
    case attachMetadata(itemId: String, key: String, bundle: ItemMetadataBundle)
    case act(itemId: String, key: String)
    case unAct(itemId: String, key: String)
    case `defer`(itemId: String, key: String)
    case forget(itemId: String, key: String)
    case unforget(itemId: String, key: String)
    case done(itemId: String, key: String)
    case reopen(itemId: String, key: String)
    case pin(itemId: String, key: String)
    case unpin(itemId: String, key: String)
    case merge(itemId: String, leadId: String, key: String)
    case release(itemId: String, key: String)
    case makeLead(itemId: String, key: String)
    case undo(key: String)
    case redo(key: String)

    var scope: AgentScope {
        switch self {
        case .listItems, .getItem, .readCounts:
            return .read
        case .attachMetadata:
            return .meta
        case .recordWork:
            return .work
        case .act, .unAct, .defer, .forget, .unforget, .done, .reopen, .pin, .unpin:
            return .lifecycle
        case .merge, .release, .makeLead:
            return .merge
        case .undo, .redo:
            return .undo
        }
    }

    var toolName: String {
        switch self {
        case .listItems: return "gadhd_list_items"
        case .getItem: return "gadhd_get_item"
        case .readCounts: return "gadhd_read_counts"
        case .recordWork: return "gadhd_record_work"
        case .attachMetadata: return "gadhd_attach_metadata"
        case .act: return "gadhd_act"
        case .unAct: return "gadhd_un_act"
        case .defer: return "gadhd_defer"
        case .forget: return "gadhd_forget"
        case .unforget: return "gadhd_unforget"
        case .done: return "gadhd_done"
        case .reopen: return "gadhd_reopen"
        case .pin: return "gadhd_pin"
        case .unpin: return "gadhd_unpin"
        case .merge: return "gadhd_merge"
        case .release: return "gadhd_release"
        case .makeLead: return "gadhd_make_lead"
        case .undo: return "gadhd_undo"
        case .redo: return "gadhd_redo"
        }
    }

    var itemID: String? {
        switch self {
        case .getItem(let id):
            return id
        case .readCounts(let id):
            return id
        case .recordWork(let itemId, _, _),
             .attachMetadata(let itemId, _, _),
             .act(let itemId, _),
             .unAct(let itemId, _),
             .defer(let itemId, _),
             .forget(let itemId, _),
             .unforget(let itemId, _),
             .done(let itemId, _),
             .reopen(let itemId, _),
             .pin(let itemId, _),
             .unpin(let itemId, _),
             .merge(let itemId, _, _),
             .release(let itemId, _),
             .makeLead(let itemId, _):
            return itemId
        case .listItems, .undo, .redo:
            return nil
        }
    }

    var idempotencyKey: String? {
        switch self {
        case .recordWork(_, let key, _),
             .attachMetadata(_, let key, _),
             .act(_, let key),
             .unAct(_, let key),
             .defer(_, let key),
             .forget(_, let key),
             .unforget(_, let key),
             .done(_, let key),
             .reopen(_, let key),
             .pin(_, let key),
             .unpin(_, let key),
             .merge(_, _, let key),
             .release(_, let key),
             .makeLead(_, let key),
             .undo(let key),
             .redo(let key):
            return key
        case .listItems, .getItem, .readCounts:
            return nil
        }
    }

    var isKeyedWrite: Bool { idempotencyKey != nil }
}

struct AgentToolAnnotations: Codable, Equatable, Sendable {
    let readOnlyHint: Bool
    let destructiveHint: Bool
    let idempotentHint: Bool
    let openWorldHint: Bool
}

struct AgentToolDefinition: Codable, Equatable, Sendable {
    let name: String
    let scope: AgentScope
    let description: String
    let inputSchema: JSONValue
    let annotations: AgentToolAnnotations
}

enum AgentOperationError: Error, Equatable, LocalizedError, Sendable {
    case scopeDenied(AgentScope)
    case itemNotFound(String)
    case hiddenMember(String)
    case mergeWhileActing
    case mergeRejected(MergeError)
    case invalidArgument(String)
    case rateLimited
    case grantRevoked
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .scopeDenied(let scope):
            return "This agent cannot use the \(scope.rawValue) scope."
        case .itemNotFound(let itemID):
            return "The item \(itemID) was not found."
        case .hiddenMember(let leadID):
            return "This item is inside lead \(leadID). Use the lead."
        case .mergeWhileActing:
            return "Stop the item first."
        case .mergeRejected(let error):
            return error.localizedDescription
        case .invalidArgument(let detail):
            return detail
        case .rateLimited:
            return "This agent sent too many actions. Try again later."
        case .grantRevoked:
            return "This agent grant was revoked."
        case .unavailable(let detail):
            return detail
        }
    }
}

struct PendingAgentAction: Equatable, Identifiable, Sendable {
    let id: String
    let agentID: String
    let agentName: String
    let operation: AgentOperation
    let summary: String
    let createdAt: Date
}

struct AgentAuditEntry: Codable, Equatable, Sendable {
    let time: Date
    let agentID: String
    let tool: String
    let itemID: String?
    let outcome: String
}

extension AgentOutcome {
    var auditDescription: String {
        switch self {
        case .done: return "done"
        case .duplicate: return "duplicate"
        case .pending: return "pending"
        }
    }
}
