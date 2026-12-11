import Foundation

// MARK: - Pluggable Source Contract (docs/autodo-interaction-spec.md §8)

enum SourceCapability: String, Codable, Hashable, Sendable {
    case poll
    case push
    case deepLink
    case workspaceHint
}

struct SourceDescriptor: Codable, Hashable, Sendable {
    /// Stable adapter identity, such as `github`, `ado:my-org`, `local:ideas`, or `mail:graph`.
    let sourceID: String
    let displayName: String
    let shortBadge: String
    let capabilities: Set<SourceCapability>
}

struct NormalizedWorkItem: Equatable, Sendable {
    let canonicalID: String
    let sourceID: String
    let kind: WorkItemKind
    let remoteState: WorkItemState
    let number: Int?
    let title: String
    let url: URL?
    let repositoryKey: String?
    let organization: String?
    let roles: [ParticipationRole]
    let labels: [String]
    let people: [String]
    let parent: ParentIssueReference?
    let remoteUpdatedAt: Date
    let createdAt: Date
    let wasHydrated: Bool
}

/// A `nil` field means the source reports no change to that field.
struct SourceStatusPatch: Equatable, Sendable {
    let remoteState: WorkItemState?
    let roles: [ParticipationRole]?
    let reviewStatus: ReviewerStatus?
    let labels: [String]?
    let summary: String

    init(
        remoteState: WorkItemState? = nil,
        roles: [ParticipationRole]? = nil,
        reviewStatus: ReviewerStatus? = nil,
        labels: [String]? = nil,
        summary: String
    ) {
        self.remoteState = remoteState
        self.roles = roles
        self.reviewStatus = reviewStatus
        self.labels = labels
        self.summary = summary
    }
}

enum SourceSignal: Equatable, Sendable {
    case upsertItem(NormalizedWorkItem)
    /// `sourceID` names the producer. The engine prefixes the event ID with it, so two producers never share an ID.
    case humanActivity(taskID: String, sourceID: String, activity: RemoteActivity)
    case statusChanged(taskID: String, patch: SourceStatusPatch, occurredAt: Date)
    case closedUpstream(taskID: String, state: WorkItemState, occurredAt: Date)
}

extension SourceSignal {
    /// The store allows one event ID once per provider. A producer prefix keeps the raw IDs of two producers apart.
    /// An ID that has the prefix already stays as it is.
    static func scopedEventID(sourceID: String, rawEventID: String) -> String {
        let prefix = "\(sourceID.lowercased())::"
        return rawEventID.hasPrefix(prefix) ? rawEventID : prefix + rawEventID
    }
}

struct SourceSyncBatch: Equatable, Sendable {
    let signals: [SourceSignal]
    let openCanonicalIDs: Set<String>
    let isCompleteOpenSnapshot: Bool
}

protocol WorkSourceAdapter: Sendable {
    var descriptor: SourceDescriptor { get }

    func poll(
        watermarks: [String: Date],
        knownExternalEventIDs: Set<String>
    ) async throws -> SourceSyncBatch

    func signalStream() -> AsyncStream<SourceSignal>?
}

enum SourceAdapterError: LocalizedError {
    case invalidBatch(String)

    var errorDescription: String? {
        switch self {
        case .invalidBatch(let sourceID):
            return "The adapter returned an invalid batch for \(sourceID)."
        }
    }
}

// MARK: - DEFER Scheduling

/// Draws the delay for one `DEFER` action. `AutodoStateMachine` never reads a clock or a random source.
protocol DeferDelayProviding: Sendable {
    func nextDelaySeconds(minHours: Int, maxHours: Int) -> TimeInterval
}

struct BoundedRandomDeferDelayProvider: DeferDelayProviding {
    func nextDelaySeconds(minHours: Int, maxHours: Int) -> TimeInterval {
        let lowerHours = max(0, minHours)
        let upperHours = max(lowerHours, maxHours)
        return TimeInterval.random(in: (Double(lowerHours) * 3_600)...(Double(upperHours) * 3_600))
    }
}

struct FixedDeferDelayProvider: DeferDelayProviding {
    let seconds: TimeInterval

    func nextDelaySeconds(minHours: Int, maxHours: Int) -> TimeInterval {
        seconds
    }
}
