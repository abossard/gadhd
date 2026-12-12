import Foundation

// MARK: - Provider & Account Identity

enum WorkSource: String, CaseIterable, Codable, Hashable, Sendable {
    case github
    case azureDevOps
    case local
    /// Pluggable sources such as mail, files, webhooks, and Shortcuts.
    case external

    var title: String {
        switch self {
        case .github:
            return "GitHub"
        case .azureDevOps:
            return "Azure DevOps"
        case .local:
            return "Ideas"
        case .external:
            return "External"
        }
    }

    var shortBadge: String {
        switch self {
        case .github:
            return "GH"
        case .azureDevOps:
            return "ADO"
        case .local:
            return "Idea"
        case .external:
            return "API"
        }
    }
}

struct GitHubAccount: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let login: String
    let organizations: [String]
}

struct AzureDevOpsOrgConfig: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let organization: String
    var tenantID: String?
    var includeTeamReviews: Bool
    var userID: String?
    var displayName: String?
    var uniqueName: String?

    init(
        organization: String,
        tenantID: String? = nil,
        includeTeamReviews: Bool = false,
        userID: String? = nil,
        displayName: String? = nil,
        uniqueName: String? = nil
    ) {
        let normalized = Self.normalizeOrganization(organization)
        self.id = normalized.lowercased()
        self.organization = normalized
        self.tenantID = tenantID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.includeTeamReviews = includeTeamReviews
        self.userID = userID
        self.displayName = displayName
        self.uniqueName = uniqueName
    }

    static func normalizeOrganization(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://dev.azure.com/", "http://dev.azure.com/", "dev.azure.com/"] {
            if value.lowercased().hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count))
                break
            }
        }
        if value.lowercased().contains(".visualstudio.com") {
            value = value
                .replacingOccurrences(of: "https://", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "http://", with: "", options: .caseInsensitive)
            if let dot = value.firstIndex(of: ".") {
                value = String(value[..<dot])
            }
        }
        if let slash = value.firstIndex(of: "/") {
            value = String(value[..<slash])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractTenantGUID(fromAuthority value: String) -> String? {
        let pattern = #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }
        return String(value[range]).lowercased()
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Work Item & Activity Metadata

enum RepositoryOwnerKind: String, Codable, Hashable, Sendable {
    case organization
    case user
    case unknown
}

enum WorkItemKind: String, Codable, Hashable, Sendable {
    case issue
    case pullRequest
    case idea
}

enum WorkItemState: String, Codable, Hashable, Sendable {
    case open
    case closed
    case merged
}

enum ParticipationRole: String, CaseIterable, Codable, Hashable, Sendable {
    case assigned
    case authored
    case reviewer
    case local

    var title: String {
        switch self {
        case .assigned:
            return "Assigned"
        case .authored:
            return "Authored"
        case .reviewer:
            return "Review"
        case .local:
            return "Idea"
        }
    }
}

struct ReviewerStatus: Codable, Hashable, Sendable {
    let userVote: Int?
    let isRequired: Bool
    let hasDeclined: Bool
    let isDraft: Bool
    let teamReview: Bool

    init(
        userVote: Int? = nil,
        isRequired: Bool = false,
        hasDeclined: Bool = false,
        isDraft: Bool = false,
        teamReview: Bool = false
    ) {
        self.userVote = userVote
        self.isRequired = isRequired
        self.hasDeclined = hasDeclined
        self.isDraft = isDraft
        self.teamReview = teamReview
    }

    var voteLabel: String? {
        guard let userVote else { return nil }
        switch userVote {
        case 10:
            return "Approved"
        case 5:
            return "Approved w/ suggestions"
        case 15:
            return "Bypassed"
        case -5:
            return "Waiting for author"
        case -10:
            return "Rejected"
        default:
            return "Needs vote"
        }
    }
}

enum ActorKind: String, Codable, Hashable, Sendable {
    case viewer
    case human
    case bot
    case system
    case unknown
}

enum RemoteActivityKind: String, Codable, Hashable, Sendable {
    case comment
    case review
    case reviewComment
}

struct RemoteActivity: Codable, Hashable, Sendable {
    let externalEventID: String
    let kind: RemoteActivityKind
    let actorLogin: String
    let actorKind: ActorKind
    let occurredAt: Date
    let deepLinkURL: URL
    let preview: String
}

struct ParentIssueReference: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let canonicalID: String
    let number: Int
    let title: String
    let url: URL
    let repository: String

    init(
        id: String,
        canonicalID: String? = nil,
        number: Int,
        title: String,
        url: URL,
        repository: String
    ) {
        self.id = id
        self.canonicalID = canonicalID ?? "gh:issue:\(repository.lowercased())#\(number)"
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
    }

    enum CodingKeys: String, CodingKey {
        case id, canonicalID, number, title, url, repository
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decode(URL.self, forKey: .url)
        repository = try container.decode(String.self, forKey: .repository)
        canonicalID = try container.decodeIfPresent(String.self, forKey: .canonicalID)
            ?? "gh:issue:\(repository.lowercased())#\(number)"
    }
}

// MARK: - Autodo FSM & Chronological Line Records

enum AutodoLane: Int, Comparable, CaseIterable, Sendable {
    case acting = 0
    case surged = 1
    case focus = 2
    case stream = 3
    case deferred = 4
    case forgotten = 5
    case done = 6

    static func < (lhs: AutodoLane, rhs: AutodoLane) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum PresentationUpdateCause: Equatable, Sendable {
    case localAction
    case filterOrSourceChange
    case userRefresh
    case backgroundSync
}

enum AutodoLifecycleState: String, CaseIterable, Codable, Hashable, Sendable {
    case idle
    case acting
    case deferred
    case forgotten
    case done

    var title: String {
        switch self {
        case .idle:
            return "Open"
        case .acting:
            return "Acting"
        case .deferred:
            return "Deferred"
        case .forgotten:
            return "Forgotten"
        case .done:
            return "Done"
        }
    }

    /// Reads rows saved before Autodo v2: `working` becomes `acting` and `waiting` becomes `deferred`.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        switch rawValue {
        case "working":
            self = .acting
        case "waiting":
            self = .deferred
        default:
            guard let state = AutodoLifecycleState(rawValue: rawValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown lifecycle state '\(rawValue)'."
                )
            }
            self = state
        }
    }
}

enum AutodoLineOrigin: String, Codable, Hashable, Sendable {
    case created
    case workReentry
    case externalSurge
    case reopened
    case deferExpired
}

struct AutodoLine: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let taskID: String
    let origin: AutodoLineOrigin
    let createdAt: Date
    var passedOn: Bool
    var startAt: Date?
    var endAt: Date?
    var durationSeconds: TimeInterval?
    var deepLinkURL: URL?
    var summary: String?
    var triggerEventID: String?

    init(
        id: String = UUID().uuidString,
        taskID: String,
        origin: AutodoLineOrigin,
        createdAt: Date,
        passedOn: Bool = false,
        startAt: Date? = nil,
        endAt: Date? = nil,
        durationSeconds: TimeInterval? = nil,
        deepLinkURL: URL? = nil,
        summary: String? = nil,
        triggerEventID: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.origin = origin
        self.createdAt = createdAt
        self.passedOn = passedOn
        self.startAt = startAt
        self.endAt = endAt
        self.durationSeconds = durationSeconds
        self.deepLinkURL = deepLinkURL
        self.summary = summary
        self.triggerEventID = triggerEventID
    }
}

enum AttentionKind: String, Codable, Hashable, Sendable {
    case newComment
    case reviewRequested
    case changesRequested

    var title: String {
        switch self {
        case .newComment:
            return "New comment"
        case .reviewRequested:
            return "Review requested"
        case .changesRequested:
            return "Changes requested"
        }
    }
}

struct AttentionSignal: Codable, Hashable, Sendable {
    let externalEventID: String
    let kind: AttentionKind
    let actorLogin: String
    let preview: String
    let deepLinkURL: URL
    let occurredAt: Date
}

struct WorkTimeSummary: Equatable, Sendable {
    let todaySeconds: TimeInterval
    let todaySessionCount: Int
    let topTags: [(name: String, seconds: TimeInterval)]
    let topPeople: [(name: String, seconds: TimeInterval)]
    let todayTouchCount: Int
    /// Today's touches by kind (`act`, `un_act`, `defer`, `forget`, `unforget`, `done`, `reopen`).
    let touchBreakdown: [String: Int]

    static let empty = WorkTimeSummary(
        todaySeconds: 0,
        todaySessionCount: 0,
        topTags: [],
        topPeople: [],
        todayTouchCount: 0,
        touchBreakdown: [:]
    )

    init(
        todaySeconds: TimeInterval,
        todaySessionCount: Int,
        topTags: [(name: String, seconds: TimeInterval)],
        topPeople: [(name: String, seconds: TimeInterval)],
        todayTouchCount: Int = 0,
        touchBreakdown: [String: Int] = [:]
    ) {
        self.todaySeconds = todaySeconds
        self.todaySessionCount = todaySessionCount
        self.topTags = topTags
        self.topPeople = topPeople
        self.todayTouchCount = todayTouchCount
        self.touchBreakdown = touchBreakdown
    }

    static func == (lhs: WorkTimeSummary, rhs: WorkTimeSummary) -> Bool {
        lhs.todaySeconds == rhs.todaySeconds
            && lhs.todaySessionCount == rhs.todaySessionCount
            && lhs.todayTouchCount == rhs.todayTouchCount
            && lhs.touchBreakdown == rhs.touchBreakdown
            && lhs.topTags.map(\.name) == rhs.topTags.map(\.name)
            && lhs.topTags.map(\.seconds) == rhs.topTags.map(\.seconds)
            && lhs.topPeople.map(\.name) == rhs.topPeople.map(\.name)
            && lhs.topPeople.map(\.seconds) == rhs.topPeople.map(\.seconds)
    }
}

struct GraphNodeSummary: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let url: URL?
    let depth: Int
}

// MARK: - Unified Work Task (GitHub Issues, GitHub PRs, ADO PRs, Personal Ideas)

struct WorkTask: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let source: WorkSource
    /// Identifies the adapter instance that owns this task, such as `github`, `ado:my-org`, or `mail:graph`.
    var sourceID: String
    let kind: WorkItemKind
    var remoteState: WorkItemState
    let number: Int?
    var title: String
    var url: URL?
    var repository: String?
    var organization: String?
    var project: String?
    var repositoryOwnerKind: RepositoryOwnerKind
    var roles: [ParticipationRole]
    var reviewStatus: ReviewerStatus?
    var labels: [String]
    var people: [String]
    var issueType: String?
    var parent: ParentIssueReference?
    var mergedInto: String?
    var lifecycle: AutodoLifecycleState
    var currentLine: AutodoLine?
    var totalWorkSeconds: TimeInterval
    var sessionCount: Int
    var attention: AttentionSignal?
    var latestActivity: RemoteActivity?
    var remoteUpdatedAt: Date
    /// Dedicated DP3 watermark for GitHub Phase 2 hydration; updated ONLY when Phase 2 actually hydrated this task.
    var hydratedRemoteUpdatedAt: Date?
    var createdAt: Date
    var rankTimestamp: Date
    var headerFingerprint: String?
    /// One stored wake-up time for a `deferred` task; set once by `DEFER` and never re-rolled.
    var deferUntil: Date?
    /// Last time the current user touched this item locally or remotely (comment, review, or authored PR).
    var lastMyActivityAt: Date?
    /// Last time someone else updated or commented on this item remotely.
    var lastOtherActivityAt: Date?
    /// Display name or login of the last other human actor, used in the exact-datetime hover tooltip.
    var lastOtherActorLogin: String?
    /// `true` while an item of a first baseline waits for its first hydration. That hydration stores old activity without a surge.
    var needsBaselineHydration: Bool = false
    var baselineActivityCutoffAt: Date?

    init(
        id: String,
        source: WorkSource,
        sourceID: String? = nil,
        kind: WorkItemKind,
        remoteState: WorkItemState,
        number: Int?,
        title: String,
        url: URL? = nil,
        repository: String? = nil,
        organization: String? = nil,
        project: String? = nil,
        repositoryOwnerKind: RepositoryOwnerKind,
        roles: [ParticipationRole],
        reviewStatus: ReviewerStatus? = nil,
        labels: [String],
        people: [String],
        issueType: String? = nil,
        parent: ParentIssueReference? = nil,
        mergedInto: String? = nil,
        lifecycle: AutodoLifecycleState,
        currentLine: AutodoLine? = nil,
        totalWorkSeconds: TimeInterval,
        sessionCount: Int,
        attention: AttentionSignal? = nil,
        latestActivity: RemoteActivity? = nil,
        remoteUpdatedAt: Date,
        hydratedRemoteUpdatedAt: Date? = nil,
        createdAt: Date,
        rankTimestamp: Date,
        headerFingerprint: String? = nil,
        deferUntil: Date? = nil,
        lastMyActivityAt: Date? = nil,
        lastOtherActivityAt: Date? = nil,
        lastOtherActorLogin: String? = nil,
        needsBaselineHydration: Bool = false,
        baselineActivityCutoffAt: Date? = nil
    ) {
        self.id = id
        self.source = source
        self.sourceID = sourceID ?? source.rawValue
        self.kind = kind
        self.remoteState = remoteState
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.organization = organization
        self.project = project
        self.repositoryOwnerKind = repositoryOwnerKind
        self.roles = roles
        self.reviewStatus = reviewStatus
        self.labels = labels
        self.people = people
        self.issueType = issueType
        self.parent = parent
        self.mergedInto = mergedInto
        self.lifecycle = lifecycle
        self.currentLine = currentLine
        self.totalWorkSeconds = totalWorkSeconds
        self.sessionCount = sessionCount
        self.attention = attention
        self.latestActivity = latestActivity
        self.remoteUpdatedAt = remoteUpdatedAt
        self.hydratedRemoteUpdatedAt = hydratedRemoteUpdatedAt
        self.createdAt = createdAt
        self.rankTimestamp = rankTimestamp
        self.headerFingerprint = headerFingerprint
        self.deferUntil = deferUntil
        self.lastMyActivityAt = lastMyActivityAt
        self.lastOtherActivityAt = lastOtherActivityAt
        self.lastOtherActorLogin = lastOtherActorLogin
        self.needsBaselineHydration = needsBaselineHydration
        self.baselineActivityCutoffAt = baselineActivityCutoffAt
    }

    var directCommentURL: URL? {
        attention?.deepLinkURL ?? latestActivity?.deepLinkURL
    }

    var primaryOpenURL: URL? {
        directCommentURL ?? url
    }

    func elapsedWorkSeconds(at now: Date) -> TimeInterval {
        guard lifecycle == .acting, let startAt = currentLine?.startAt else {
            return totalWorkSeconds
        }
        return totalWorkSeconds + max(0, now.timeIntervalSince(startAt))
    }

    func activeSessionSeconds(at now: Date) -> TimeInterval {
        guard lifecycle == .acting, let startAt = currentLine?.startAt else {
            return 0
        }
        return max(0, now.timeIntervalSince(startAt))
    }
}

extension WorkTask {
    private enum CodingKeys: String, CodingKey {
        case id, source, sourceID, kind, remoteState, number, title, url
        case repository, organization, project, repositoryOwnerKind, roles
        case reviewStatus, labels, people, issueType, parent, mergedInto, lifecycle
        case currentLine, totalWorkSeconds, sessionCount, attention
        case latestActivity, remoteUpdatedAt, hydratedRemoteUpdatedAt
        case createdAt, rankTimestamp, headerFingerprint, deferUntil
        case lastMyActivityAt, lastOtherActivityAt, lastOtherActorLogin
        case needsBaselineHydration, baselineActivityCutoffAt
    }

    /// Reads rows saved before Autodo v2 and fills missing activity stamps from existing metadata.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        source = try container.decode(WorkSource.self, forKey: .source)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID) ?? source.rawValue
        kind = try container.decode(WorkItemKind.self, forKey: .kind)
        remoteState = try container.decode(WorkItemState.self, forKey: .remoteState)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decodeIfPresent(URL.self, forKey: .url)
        repository = try container.decodeIfPresent(String.self, forKey: .repository)
        organization = try container.decodeIfPresent(String.self, forKey: .organization)
        project = try container.decodeIfPresent(String.self, forKey: .project)
        repositoryOwnerKind = try container.decode(RepositoryOwnerKind.self, forKey: .repositoryOwnerKind)
        roles = try container.decode([ParticipationRole].self, forKey: .roles)
        reviewStatus = try container.decodeIfPresent(ReviewerStatus.self, forKey: .reviewStatus)
        labels = try container.decode([String].self, forKey: .labels)
        people = try container.decode([String].self, forKey: .people)
        issueType = try container.decodeIfPresent(String.self, forKey: .issueType)
        parent = try container.decodeIfPresent(ParentIssueReference.self, forKey: .parent)
        mergedInto = try container.decodeIfPresent(String.self, forKey: .mergedInto)
        lifecycle = try container.decode(AutodoLifecycleState.self, forKey: .lifecycle)
        currentLine = try container.decodeIfPresent(AutodoLine.self, forKey: .currentLine)
        totalWorkSeconds = try container.decode(TimeInterval.self, forKey: .totalWorkSeconds)
        sessionCount = try container.decode(Int.self, forKey: .sessionCount)
        attention = try container.decodeIfPresent(AttentionSignal.self, forKey: .attention)
        latestActivity = try container.decodeIfPresent(RemoteActivity.self, forKey: .latestActivity)
        remoteUpdatedAt = try container.decode(Date.self, forKey: .remoteUpdatedAt)
        hydratedRemoteUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .hydratedRemoteUpdatedAt)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        rankTimestamp = try container.decode(Date.self, forKey: .rankTimestamp)
        headerFingerprint = try container.decodeIfPresent(String.self, forKey: .headerFingerprint)
        deferUntil = try container.decodeIfPresent(Date.self, forKey: .deferUntil)
        needsBaselineHydration = try container.decodeIfPresent(Bool.self, forKey: .needsBaselineHydration) ?? false
        baselineActivityCutoffAt = try container.decodeIfPresent(Date.self, forKey: .baselineActivityCutoffAt)

        let decodedMine = try container.decodeIfPresent(Date.self, forKey: .lastMyActivityAt)
        let decodedOther = try container.decodeIfPresent(Date.self, forKey: .lastOtherActivityAt)
        let decodedOtherActor = try container.decodeIfPresent(String.self, forKey: .lastOtherActorLogin)

        if let decodedMine {
            lastMyActivityAt = decodedMine
        } else if source == .local {
            lastMyActivityAt = max(createdAt, currentLine?.createdAt ?? createdAt)
        } else if let latestActivity, latestActivity.actorKind == .viewer {
            lastMyActivityAt = latestActivity.occurredAt
        } else if roles.contains(.authored) {
            lastMyActivityAt = createdAt
        } else {
            lastMyActivityAt = nil
        }

        if let decodedOther {
            lastOtherActivityAt = decodedOther
            lastOtherActorLogin = decodedOtherActor
        } else if let latestActivity, latestActivity.actorKind == .human {
            lastOtherActivityAt = latestActivity.occurredAt
            lastOtherActorLogin = latestActivity.actorLogin
        } else if source != .local && !roles.contains(.authored) {
            lastOtherActivityAt = remoteUpdatedAt
            lastOtherActorLogin = nil
        } else {
            lastOtherActivityAt = nil
            lastOtherActorLogin = nil
        }
    }
}

// MARK: - Remote Sync Snapshot (Normalized Provider Output)

struct RemoteWorkItem: Equatable, Sendable {
    let canonicalID: String
    let source: WorkSource
    let kind: WorkItemKind
    let remoteState: WorkItemState
    let number: Int
    let title: String
    let url: URL
    let repository: String
    let organization: String
    let project: String?
    let repositoryOwnerKind: RepositoryOwnerKind
    let roles: [ParticipationRole]
    let reviewStatus: ReviewerStatus?
    let labels: [String]
    let people: [String]
    let issueType: String?
    let parent: ParentIssueReference?
    let remoteUpdatedAt: Date
    let createdAt: Date
    let headerFingerprint: String?
    let activities: [RemoteActivity]
    let wasHydrated: Bool

    init(
        canonicalID: String,
        source: WorkSource,
        kind: WorkItemKind,
        remoteState: WorkItemState,
        number: Int,
        title: String,
        url: URL,
        repository: String,
        organization: String,
        project: String?,
        repositoryOwnerKind: RepositoryOwnerKind,
        roles: [ParticipationRole],
        reviewStatus: ReviewerStatus?,
        labels: [String],
        people: [String],
        issueType: String?,
        parent: ParentIssueReference?,
        remoteUpdatedAt: Date,
        createdAt: Date,
        headerFingerprint: String?,
        activities: [RemoteActivity],
        wasHydrated: Bool = true
    ) {
        self.canonicalID = canonicalID
        self.source = source
        self.kind = kind
        self.remoteState = remoteState
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.organization = organization
        self.project = project
        self.repositoryOwnerKind = repositoryOwnerKind
        self.roles = roles
        self.reviewStatus = reviewStatus
        self.labels = labels
        self.people = people
        self.issueType = issueType
        self.parent = parent
        self.remoteUpdatedAt = remoteUpdatedAt
        self.createdAt = createdAt
        self.headerFingerprint = headerFingerprint
        self.activities = activities
        self.wasHydrated = wasHydrated
    }
}

// MARK: - Filters

enum WorkSourceFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case github
    case azureDevOps
    case local
    case external

    var title: String {
        switch self {
        case .all:
            return "All"
        case .github:
            return "GitHub"
        case .azureDevOps:
            return "ADO"
        case .local:
            return "Ideas"
        case .external:
            return "External"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .all:
            return "All sources"
        case .github:
            return "GitHub"
        case .azureDevOps:
            return "Azure DevOps"
        case .local:
            return "Personal ideas"
        case .external:
            return "External sources"
        }
    }

    func allows(_ source: WorkSource) -> Bool {
        switch self {
        case .all:
            return true
        case .github:
            return source == .github
        case .azureDevOps:
            return source == .azureDevOps
        case .local:
            return source == .local
        case .external:
            return source == .external
        }
    }
}

enum AssignedItemState: String, CaseIterable, Codable, Hashable, Sendable {
    case open
    case closed
    case all

    var title: String {
        switch self {
        case .open:
            return "Open"
        case .closed:
            return "Closed"
        case .all:
            return "All states"
        }
    }

    func allows(_ state: WorkItemState, lifecycle: AutodoLifecycleState) -> Bool {
        switch self {
        case .open:
            return (lifecycle == .idle || lifecycle == .acting) && state == .open
        case .closed:
            return lifecycle == .done || state == .closed || state == .merged
        case .all:
            return true
        }
    }

    func allows(_ state: WorkItemState) -> Bool {
        switch self {
        case .open:
            return state == .open
        case .closed:
            return state == .closed || state == .merged
        case .all:
            return true
        }
    }
}

enum AssignedItemKindFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case issues
    case pullRequests
    case ideas

    var title: String {
        switch self {
        case .all:
            return "All"
        case .issues:
            return "Issues"
        case .pullRequests:
            return "PRs"
        case .ideas:
            return "Ideas"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .all:
            return "All items"
        case .issues:
            return "Issues"
        case .pullRequests:
            return "Pull requests"
        case .ideas:
            return "Personal ideas"
        }
    }

    func allows(_ kind: WorkItemKind) -> Bool {
        switch self {
        case .all:
            return true
        case .issues:
            return kind == .issue
        case .pullRequests:
            return kind == .pullRequest
        case .ideas:
            return kind == .idea
        }
    }
}

enum ParticipationRoleFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case reviewer
    case authored
    case assigned

    var title: String {
        switch self {
        case .all:
            return "All"
        case .reviewer:
            return "Review"
        case .authored:
            return "Authored"
        case .assigned:
            return "Assigned"
        }
    }

    func allows(_ roles: [ParticipationRole]) -> Bool {
        switch self {
        case .all:
            return true
        case .reviewer:
            return roles.contains(.reviewer)
        case .authored:
            return roles.contains(.authored)
        case .assigned:
            return roles.contains(.assigned)
        }
    }
}

struct AssignedItemFilters: Codable, Equatable, Sendable {
    var source: WorkSourceFilter
    var organization: String?
    var repository: String?
    var labels: [String]
    var state: AssignedItemState
    var issueType: String?
    var kind: AssignedItemKindFilter
    var role: ParticipationRoleFilter

    static let initial = AssignedItemFilters(
        source: .all,
        organization: nil,
        repository: nil,
        labels: [],
        state: .open,
        issueType: nil,
        kind: .all,
        role: .all
    )

    init(
        source: WorkSourceFilter = .all,
        organization: String? = nil,
        repository: String? = nil,
        labels: [String] = [],
        state: AssignedItemState = .open,
        issueType: String? = nil,
        kind: AssignedItemKindFilter = .all,
        role: ParticipationRoleFilter = .all
    ) {
        self.source = source
        self.organization = organization
        self.repository = repository
        self.labels = labels
        self.state = state
        self.issueType = issueType
        self.kind = kind
        self.role = role
    }

    enum CodingKeys: String, CodingKey {
        case source
        case organization
        case repository
        case labels
        case state
        case issueType
        case kind
        case role
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(WorkSourceFilter.self, forKey: .source) ?? .all
        organization = try container.decodeIfPresent(String.self, forKey: .organization)
        repository = try container.decodeIfPresent(String.self, forKey: .repository)
        labels = try container.decodeIfPresent([String].self, forKey: .labels) ?? []
        state = try container.decodeIfPresent(AssignedItemState.self, forKey: .state) ?? .open
        issueType = try container.decodeIfPresent(String.self, forKey: .issueType)
        kind = try container.decodeIfPresent(AssignedItemKindFilter.self, forKey: .kind) ?? .all
        role = try container.decodeIfPresent(ParticipationRoleFilter.self, forKey: .role) ?? .all
    }

    var activeCount: Int {
        (source == .all ? 0 : 1)
            + (kind == .all ? 0 : 1)
            + (role == .all ? 0 : 1)
            + (organization == nil ? 0 : 1)
            + (repository == nil ? 0 : 1)
            + labels.count
            + (state == .open ? 0 : 1)
            + (issueType == nil ? 0 : 1)
    }

    var summary: String {
        let subject: String
        switch kind {
        case .all:
            subject = state == .all ? "All work" : "\(state.title) work"
        case .issues:
            subject = state == .all ? "Issues" : "\(state.title) issues"
        case .pullRequests:
            subject = state == .all ? "Pull requests" : "\(state.title) pull requests"
        case .ideas:
            subject = state == .all ? "Ideas" : "\(state.title) ideas"
        }

        var parts: [String] = [subject]
        if source != .all {
            parts.append(source.accessibilityTitle)
        }
        if role != .all {
            parts.append(role.title)
        }
        if let organization {
            parts.append("in \(organization)")
        }
        if let repository {
            parts.append(repository)
        }
        if let issueType {
            parts.append(issueType)
        }
        if !labels.isEmpty {
            parts.append(labels.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    func allows(_ task: WorkTask) -> Bool {
        guard source.allows(task.source),
              state.allows(task.remoteState, lifecycle: task.lifecycle),
              kind.allows(task.kind),
              role.allows(task.roles)
        else {
            return false
        }
        if let organization {
            guard let taskOrg = task.organization,
                  normalize(organization) == normalize(taskOrg)
            else {
                return false
            }
        }
        if let repository {
            guard let taskRepo = task.repository,
                  normalize(repository) == normalize(taskRepo)
            else {
                return false
            }
        }
        if let issueType {
            guard task.kind == .issue,
                  normalize(issueType) == normalize(task.issueType ?? "")
            else {
                return false
            }
        }
        if !labels.allSatisfy({ label in
            task.labels.contains {
                normalize(label) == normalize($0)
            }
        }) {
            return false
        }
        return true
    }

    static func matchesSearch(_ task: WorkTask, query: String) -> Bool {
        func normalize(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        func parsedTokens(
            in value: String
        ) -> [(text: String, negated: Bool, qualifierAware: Bool)] {
            let characters = Array(value)
            var result: [(text: String, negated: Bool, qualifierAware: Bool)] = []
            var index = 0

            while index < characters.count {
                while index < characters.count, characters[index].isWhitespace {
                    index += 1
                }
                guard index < characters.count else { break }

                var negated = false
                if characters[index] == "-",
                   index + 1 < characters.count,
                   !characters[index + 1].isWhitespace {
                    negated = true
                    index += 1
                }

                let qualifierAware = index < characters.count && characters[index] != "\""
                var text = ""
                var inQuotes = false

                while index < characters.count {
                    let character = characters[index]
                    if character == "\\",
                       inQuotes,
                       index + 1 < characters.count,
                       characters[index + 1] == "\"" || characters[index + 1] == "\\" {
                        text.append(characters[index + 1])
                        index += 2
                        continue
                    }
                    if character == "\"" {
                        inQuotes.toggle()
                        index += 1
                        continue
                    }
                    if character.isWhitespace && !inQuotes {
                        break
                    }
                    text.append(character)
                    index += 1
                }

                if !text.isEmpty {
                    result.append((text: text, negated: negated, qualifierAware: qualifierAware))
                }
            }
            return result
        }

        let tokens = parsedTokens(in: query)
        guard !tokens.isEmpty else {
            return true
        }

        let numberText = task.number.map(String.init) ?? ""
        let haystack = [
            task.title,
            task.source.title,
            task.source.shortBadge,
            task.organization ?? "",
            task.project ?? "",
            task.repository ?? "",
            numberText.isEmpty ? "" : "#\(numberText)",
            numberText,
            task.parent?.title ?? "",
            task.parent.map { "#\(String($0.number))" } ?? "",
            task.issueType ?? "",
            task.labels.joined(separator: " "),
            task.people.joined(separator: " "),
            task.roles.map(\.title).joined(separator: " "),
            task.attention?.actorLogin ?? "",
            task.attention?.preview ?? "",
            task.latestActivity?.actorLogin ?? ""
        ]
        .joined(separator: " ")
        .lowercased()

        func isIdentifierCharacter(_ character: Character?) -> Bool {
            guard let character else { return false }
            return character.isLetter
                || character.isNumber
                || character == "_"
                || character == "-"
        }

        func containsIdentifier(_ value: String, in text: String) -> Bool {
            let value = value.lowercased()
            guard !value.isEmpty else { return false }
            var searchStart = text.startIndex

            while let range = text.range(
                of: value,
                range: searchStart..<text.endIndex
            ) {
                let previous = range.lowerBound == text.startIndex
                    ? nil
                    : text[text.index(before: range.lowerBound)]
                let next = range.upperBound == text.endIndex
                    ? nil
                    : text[range.upperBound]
                if !isIdentifierCharacter(previous), !isIdentifierCharacter(next) {
                    return true
                }
                searchStart = range.upperBound
            }
            return false
        }

        func exact(_ actual: String?, _ expected: String) -> Bool {
            guard let actual else { return false }
            return normalize(actual) == normalize(expected)
        }

        func matchesPerson(_ value: String) -> Bool {
            var person = normalize(value)
            if person.hasPrefix("@") {
                person.removeFirst()
            }
            guard !person.isEmpty else { return false }

            let people = task.people
                + [task.attention?.actorLogin, task.latestActivity?.actorLogin, task.lastOtherActorLogin]
                    .compactMap { $0 }
            return people.contains { normalize($0) == person }
        }

        func matchesText(_ value: String) -> Bool {
            let term = value.lowercased()
            if term.hasPrefix("#"), term.count > 1 {
                let identifier = String(term.dropFirst())
                if let issueNumber = Int(identifier) {
                    return task.number == issueNumber || task.parent?.number == issueNumber
                }
                return task.labels.contains { normalize($0) == identifier }
                    || containsIdentifier(term, in: haystack)
            }
            if term.hasPrefix("@"), term.count > 1 {
                return matchesPerson(term) || containsIdentifier(term, in: haystack)
            }
            return haystack.contains(term)
        }

        func matchesQualifier(_ text: String) -> Bool? {
            guard let colon = text.firstIndex(of: ":") else { return nil }

            let key = normalize(String(text[..<colon]))
            let value = String(text[text.index(after: colon)...])
            switch key {
            case "source":
                let candidate = normalize(value)
                let matchesAlias: Bool
                switch candidate {
                case "github", "gh":
                    matchesAlias = task.source == .github
                case "azuredevops", "azure devops", "azure-devops", "ado":
                    matchesAlias = task.source == .azureDevOps
                case "local", "idea", "ideas":
                    matchesAlias = task.source == .local
                case "external", "api":
                    matchesAlias = task.source == .external
                default:
                    matchesAlias = false
                }
                return matchesAlias || exact(task.sourceID, value)
            case "org":
                return exact(task.organization, value)
            case "repo":
                return exact(task.repository, value)
            case "label":
                return task.labels.contains { exact($0, value) }
            case "type":
                if exact(task.issueType, value) {
                    return true
                }
                switch normalize(value) {
                case "issue":
                    return task.kind == .issue
                case "pr", "pullrequest", "pull-request", "pull request":
                    return task.kind == .pullRequest
                case "idea":
                    return task.kind == .idea
                default:
                    return false
                }
            case "is":
                switch normalize(value) {
                case "open", "closed", "merged":
                    return normalize(task.remoteState.rawValue) == normalize(value)
                case "issue":
                    return task.kind == .issue
                case "pr", "pullrequest", "pull-request", "pull request":
                    return task.kind == .pullRequest
                case "idea":
                    return task.kind == .idea
                case "draft":
                    return task.reviewStatus?.isDraft == true
                default:
                    return false
                }
            case "role":
                switch normalize(value) {
                case "assigned", "assignee":
                    return task.roles.contains(.assigned)
                case "authored", "author":
                    return task.roles.contains(.authored)
                case "reviewer", "review", "review-requested":
                    return task.roles.contains(.reviewer)
                case "local", "idea":
                    return task.roles.contains(.local)
                default:
                    return false
                }
            case "involves":
                return matchesPerson(value)
            default:
                return nil
            }
        }

        return tokens.allSatisfy { token in
            let matches = token.qualifierAware
                ? matchesQualifier(token.text) ?? matchesText(token.text)
                : matchesText(token.text)
            return token.negated ? !matches : matches
        }
    }

    private func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - App Preferences & Manifest (v3 with v1/v2 Migration)

enum RefreshInterval: Int, CaseIterable, Codable, Hashable, Sendable {
    case off = 0
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case sixtyMinutes = 60

    var title: String {
        if self == .off {
            return "Off"
        }
        return "\(String(rawValue)) minutes"
    }
}

enum AppAppearance: String, CaseIterable, Codable, Hashable, Sendable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }
}

enum TextSizePreference: String, CaseIterable, Codable, Hashable, Sendable {
    case standard
    case comfortable
    case large

    var title: String {
        switch self {
        case .standard:
            return "Standard"
        case .comfortable:
            return "Comfortable"
        case .large:
            return "Large"
        }
    }

    var delta: CGFloat {
        switch self {
        case .standard:
            return 0
        case .comfortable:
            return 1.5
        case .large:
            return 3
        }
    }
}

struct AppPreferences: Codable, Equatable, Sendable {
    var refreshInterval: RefreshInterval
    var appearance: AppAppearance
    var textSize: TextSizePreference
    var deferMinHours: Int
    var deferMaxHours: Int
    var localAPIEnabled: Bool
    var localAPIPort: Int

    static let initial = AppPreferences(
        refreshInterval: .off,
        appearance: .system,
        textSize: .standard
    )

    init(
        refreshInterval: RefreshInterval = .off,
        appearance: AppAppearance = .system,
        textSize: TextSizePreference = .standard,
        deferMinHours: Int = 18,
        deferMaxHours: Int = 48,
        localAPIEnabled: Bool = true,
        localAPIPort: Int = 48120
    ) {
        self.refreshInterval = refreshInterval
        self.appearance = appearance
        self.textSize = textSize
        self.deferMinHours = deferMinHours
        self.deferMaxHours = deferMaxHours
        self.localAPIEnabled = localAPIEnabled
        self.localAPIPort = localAPIPort
    }

    enum CodingKeys: String, CodingKey {
        case refreshInterval
        case appearance
        case textSize
        case deferMinHours
        case deferMaxHours
        case localAPIEnabled
        case localAPIPort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refreshInterval = try container.decodeIfPresent(RefreshInterval.self, forKey: .refreshInterval) ?? .off
        appearance = try container.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        textSize = try container.decodeIfPresent(TextSizePreference.self, forKey: .textSize) ?? .standard
        deferMinHours = try container.decodeIfPresent(Int.self, forKey: .deferMinHours) ?? 18
        deferMaxHours = try container.decodeIfPresent(Int.self, forKey: .deferMaxHours) ?? 48
        localAPIEnabled = try container.decodeIfPresent(Bool.self, forKey: .localAPIEnabled) ?? true
        localAPIPort = try container.decodeIfPresent(Int.self, forKey: .localAPIPort) ?? 48120
    }
}

struct AppManifest: Codable, Equatable, Sendable {
    static let maxPinnedItems = 3
    static let currentVersion = 3

    var version: Int
    var githubAccount: GitHubAccount?
    var adoOrganizations: [AzureDevOpsOrgConfig]
    var filters: AssignedItemFilters
    var preferences: AppPreferences
    var pinnedItemIDs: [String]
    var githubLastSyncAt: Date?
    var adoOrgLastSyncAt: [String: Date]
    /// Dedicated DP5 tracking which source scopes (`github:<id>`, `ado:<orgID>`) have completed initial baseline seeding.
    var baselineSeededScopes: Set<String>
    var agents: [AgentGrant]
    var dismissedMergeSuggestions: [String]

    static let initial = AppManifest(
        version: currentVersion,
        githubAccount: nil,
        adoOrganizations: [],
        filters: .initial,
        preferences: .initial,
        pinnedItemIDs: [],
        githubLastSyncAt: nil,
        adoOrgLastSyncAt: [:],
        baselineSeededScopes: [],
        agents: [],
        dismissedMergeSuggestions: []
    )

    static func githubBaselineScope(accountID: String) -> String {
        "github:\(accountID)"
    }

    static func adoBaselineScope(organizationID: String) -> String {
        "ado:\(organizationID.lowercased())"
    }

    enum CodingKeys: String, CodingKey {
        case version
        case githubAccount
        case adoOrganizations
        case filters
        case preferences
        case pinnedItemIDs
        case githubLastSyncAt
        case adoOrgLastSyncAt
        case baselineSeededScopes
        case agents
        case dismissedMergeSuggestions
        // Legacy keys
        case adoLastSyncAt
        case account
        case snapshot
        case accounts
        case activeProfileID
        case profiles
        case snapshots
    }

    init(
        version: Int = AppManifest.currentVersion,
        githubAccount: GitHubAccount? = nil,
        adoOrganizations: [AzureDevOpsOrgConfig] = [],
        filters: AssignedItemFilters = .initial,
        preferences: AppPreferences = .initial,
        pinnedItemIDs: [String] = [],
        githubLastSyncAt: Date? = nil,
        adoOrgLastSyncAt: [String: Date] = [:],
        baselineSeededScopes: Set<String> = [],
        agents: [AgentGrant] = [],
        dismissedMergeSuggestions: [String] = []
    ) {
        self.version = version
        self.githubAccount = githubAccount
        self.adoOrganizations = adoOrganizations
        self.filters = filters
        self.preferences = preferences
        self.pinnedItemIDs = Array(pinnedItemIDs.prefix(Self.maxPinnedItems))
        self.githubLastSyncAt = githubLastSyncAt
        self.adoOrgLastSyncAt = adoOrgLastSyncAt
        self.baselineSeededScopes = baselineSeededScopes
        self.agents = agents
        self.dismissedMergeSuggestions = Array(Set(dismissedMergeSuggestions)).sorted()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1

        if decodedVersion >= 3 {
            version = Self.currentVersion
            githubAccount = try container.decodeIfPresent(GitHubAccount.self, forKey: .githubAccount)
            adoOrganizations = try container.decodeIfPresent([AzureDevOpsOrgConfig].self, forKey: .adoOrganizations) ?? []
            filters = try container.decodeIfPresent(AssignedItemFilters.self, forKey: .filters) ?? .initial
            preferences = try container.decodeIfPresent(AppPreferences.self, forKey: .preferences) ?? .initial
            let decodedPins = try container.decodeIfPresent([String].self, forKey: .pinnedItemIDs) ?? []
            pinnedItemIDs = Array(decodedPins.prefix(Self.maxPinnedItems))
            githubLastSyncAt = try container.decodeIfPresent(Date.self, forKey: .githubLastSyncAt)
            if let perOrg = try container.decodeIfPresent([String: Date].self, forKey: .adoOrgLastSyncAt) {
                adoOrgLastSyncAt = perOrg
            } else if let legacyADO = try container.decodeIfPresent(Date.self, forKey: .adoLastSyncAt) {
                adoOrgLastSyncAt = Dictionary(uniqueKeysWithValues: adoOrganizations.map { ($0.id, legacyADO) })
            } else {
                adoOrgLastSyncAt = [:]
            }
            baselineSeededScopes = try container.decodeIfPresent(Set<String>.self, forKey: .baselineSeededScopes) ?? []
            agents = try container.decodeIfPresent([AgentGrant].self, forKey: .agents) ?? []
            dismissedMergeSuggestions = Array(
                Set(
                    try container.decodeIfPresent([String].self, forKey: .dismissedMergeSuggestions) ?? []
                )
            ).sorted()
            return
        }

        if decodedVersion == 2 {
            version = Self.currentVersion
            githubAccount = try container.decodeIfPresent(GitHubAccount.self, forKey: .account)
            adoOrganizations = []
            filters = try container.decodeIfPresent(AssignedItemFilters.self, forKey: .filters) ?? .initial
            preferences = try container.decodeIfPresent(AppPreferences.self, forKey: .preferences) ?? .initial
            let decodedPins = try container.decodeIfPresent([String].self, forKey: .pinnedItemIDs) ?? []
            pinnedItemIDs = Array(decodedPins.prefix(Self.maxPinnedItems))
            githubLastSyncAt = nil
            adoOrgLastSyncAt = [:]
            // Leave empty so migrating from v2 JSON cache into fresh graph.sqlite seeds quietly without surge flood
            baselineSeededScopes = []
            agents = []
            dismissedMergeSuggestions = []
            return
        }

        // Legacy v1 migration (profiles -> global account)
        let legacyAccounts = try container.decodeIfPresent([GitHubAccount].self, forKey: .accounts) ?? []
        let legacyProfiles = try container.decodeIfPresent([LegacyProfile].self, forKey: .profiles) ?? []
        let activeProfileID = try container.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        let activeLegacyAccountID = legacyProfiles.first { $0.id == activeProfileID }?.accountID
        let migratedAccount = legacyAccounts.first { $0.id == activeLegacyAccountID } ?? legacyAccounts.first

        version = Self.currentVersion
        githubAccount = migratedAccount
        adoOrganizations = []
        filters = .initial
        preferences = try container.decodeIfPresent(AppPreferences.self, forKey: .preferences) ?? .initial
        pinnedItemIDs = []
        githubLastSyncAt = nil
        adoOrgLastSyncAt = [:]
        baselineSeededScopes = []
        agents = []
        dismissedMergeSuggestions = []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encodeIfPresent(githubAccount, forKey: .githubAccount)
        try container.encode(adoOrganizations, forKey: .adoOrganizations)
        try container.encode(filters, forKey: .filters)
        try container.encode(preferences, forKey: .preferences)
        try container.encode(pinnedItemIDs, forKey: .pinnedItemIDs)
        try container.encodeIfPresent(githubLastSyncAt, forKey: .githubLastSyncAt)
        try container.encode(adoOrgLastSyncAt, forKey: .adoOrgLastSyncAt)
        try container.encode(baselineSeededScopes, forKey: .baselineSeededScopes)
        try container.encode(agents, forKey: .agents)
        try container.encode(Array(Set(dismissedMergeSuggestions)).sorted(), forKey: .dismissedMergeSuggestions)
    }
}

// MARK: - ACT Workspace Context

enum WorkspaceBindingScope: Codable, Hashable, Sendable {
    case item(taskID: String)
    /// A canonical repository key such as `github:owner/repo` or `ado:org/project/repo`.
    case repository(canonicalKey: String)

    var storageKind: String {
        switch self {
        case .item:
            return "item"
        case .repository:
            return "repository"
        }
    }

    /// Primary key in `workspace_bindings`; equal scopes always give equal keys.
    var storageKey: String {
        switch self {
        case .item(let taskID):
            return "\(storageKind):\(taskID)"
        case .repository(let canonicalKey):
            return "\(storageKind):\(canonicalKey)"
        }
    }
}

struct WorkspaceBinding: Codable, Hashable, Sendable {
    let scope: WorkspaceBindingScope
    var webpageURL: URL?
    var workspaceFolderURL: URL?
    var folderBookmarkData: Data?
    var terminalCommand: String?
    var confirmedAt: Date
}

// MARK: - Launch Configuration

struct LaunchConfiguration: Equatable, Sendable {
    var databasePath: String?
    var manifestPath: String?
    var apiPortOverride: UInt16?
    var disableRemoteSync = false
    var connectGitHubCLI = false

    /// Reads launch settings. A command-line argument wins over its environment variable.
    static func parse(arguments: [String], environment: [String: String]) -> LaunchConfiguration {
        func argumentValue(after flag: String) -> String? {
            guard let index = arguments.lastIndex(of: flag),
                  arguments.indices.contains(index + 1)
            else {
                return nil
            }
            let value = arguments[index + 1]
            return value.hasPrefix("--") ? nil : value
        }

        func isBlank(_ value: String) -> Bool {
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        func text(flag: String, environmentKey: String) -> String? {
            [argumentValue(after: flag), environment[environmentKey]]
                .compactMap { $0 }
                .first { !isBlank($0) }
        }

        func port(_ value: String?) -> UInt16? {
            value.flatMap { UInt16($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }

        let apiPort = [port(argumentValue(after: "--api-port")), port(environment["GADHD_API_PORT"])]
            .compactMap { $0 }
            .first

        return LaunchConfiguration(
            databasePath: text(flag: "--db-path", environmentKey: "GADHD_DB_PATH"),
            manifestPath: text(flag: "--manifest-path", environmentKey: "GADHD_MANIFEST_PATH"),
            apiPortOverride: apiPort,
            disableRemoteSync: arguments.contains("--disable-remote-sync")
                || environment["GADHD_DISABLE_REMOTE_SYNC"] == "1",
            connectGitHubCLI: arguments.contains("--connect-github-cli")
        )
    }
}

// MARK: - Credentials & Connection States

enum GitHubCredentialSource: String, Codable, Sendable {
    case githubCLI
}

struct GitHubCredential: Codable, Equatable, Sendable {
    let accessToken: String
    let source: GitHubCredentialSource
    let importedAt: Date
}

struct AuthenticatedAccount: Equatable, Sendable {
    let account: GitHubAccount
    let credential: GitHubCredential
}

struct AzureCLIToken: Equatable, Sendable {
    let accessToken: String
    let expiresAt: Date
    let tenantID: String
}

enum ConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case failed(String)
}

enum RefreshState: Equatable, Sendable {
    case idle
    case loading
    case loaded(Date)
    case failed(String)
}

// MARK: - Legacy Decoders

private struct LegacyProfile: Decodable {
    let id: UUID
    let accountID: String?
}

private struct LegacyV1Snapshot: Decodable {
    let profileID: UUID
    let updatedAt: Date?
}

private struct LegacyV2Snapshot: Decodable {
    let updatedAt: Date?
}

extension GitHubAccount {
    private enum CodingKeys: String, CodingKey {
        case id
        case login
        case organizations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        login = try container.decode(String.self, forKey: .login)
        organizations = try container.decodeIfPresent([String].self, forKey: .organizations) ?? []
    }
}
