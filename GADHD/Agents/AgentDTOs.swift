import Foundation

struct AgentItemSummary: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let url: URL?
    let source: WorkSource
    let repository: String?
    let number: Int?
    let kind: WorkItemKind
    let remoteState: WorkItemState
    let lifecycle: AutodoLifecycleState
    let mergedInto: String?
    let memberIDs: [String]
    let counts: ItemCounts
    let ownCounts: ItemCounts
    let metadata: ItemMetadataBundle
}

struct AgentActiveInterval: Codable, Equatable, Sendable {
    let start: Date
    let end: Date?
    let seconds: TimeInterval
}

struct AgentRecentEvent: Codable, Equatable, Sendable {
    let type: String
    let agentID: String
    let summary: String
    let at: Date
}

struct AgentItemDetail: Codable, Equatable, Sendable {
    let summary: AgentItemSummary
    let activeIntervals: [AgentActiveInterval]
    let metadata: ItemMetadataBundle
    let members: [AgentItemSummary]
    let recentAgentEvents: [AgentRecentEvent]
}

struct AgentItemCounts: Codable, Equatable, Sendable {
    let id: String
    let counts: ItemCounts
    let ownCounts: ItemCounts
}

struct AgentCountsResult: Codable, Equatable, Sendable {
    let items: [AgentItemCounts]
}

struct AgentMutationResult: Codable, Equatable, Sendable {
    let tool: String
    let itemID: String?
}

enum AgentOperationResult: Codable, Equatable, Sendable {
    case items([AgentItemSummary])
    case item(AgentItemDetail)
    case counts(AgentCountsResult)
    case mutation(AgentMutationResult)
}

enum AgentOutcome: Codable, Equatable, Sendable {
    case done(AgentOperationResult)
    case duplicate(AgentOperationResult)
    case pending(String)
}
