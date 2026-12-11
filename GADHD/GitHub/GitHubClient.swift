import Foundation

private let githubSearchResultLimit = 1_000
private let githubHydrationAttemptLimit = 60

struct RemoteSyncBatch: Equatable, Sendable {
    let items: [RemoteWorkItem]
    let isCompleteSnapshot: Bool

    init(items: [RemoteWorkItem], isCompleteSnapshot: Bool = true) {
        self.items = items
        self.isCompleteSnapshot = isCompleteSnapshot
    }
}

protocol GitHubClientProtocol: Sendable {
    func viewer(accessToken: String) async throws -> GitHubAccount
    func syncWorkItems(
        accessToken: String,
        state: AssignedItemState,
        knownHydratedAtByID: [String: Date]
    ) async throws -> RemoteSyncBatch
}

struct GitHubClient: GitHubClientProtocol {
    private let transport: any HTTPTransporting
    private let endpoint: URL
    private let decoder = JSONDecoder()
    private let hydrationRotation = HydrationAttemptRotation()

    init(
        transport: any HTTPTransporting = URLSessionHTTPTransport(),
        endpoint: URL = URL(string: "https://api.github.com/graphql")!
    ) {
        self.transport = transport
        self.endpoint = endpoint
    }

    func viewer(accessToken: String) async throws -> GitHubAccount {
        let response: ViewerData = try await send(
            query: Self.viewerQuery,
            variables: EmptyVariables(),
            accessToken: accessToken
        )
        return GitHubAccount(
            id: response.viewer.id,
            login: response.viewer.login,
            organizations: response.viewer.organizations.nodes.map(\.login)
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        )
    }

    /// Two-phase GraphQL sync:
    /// - Phase 1 (cost: 1): 3 aliased lightweight searches (assigned, authored PRs, review-requested PRs).
    /// - Phase 2 (`nodes(ids:)` in chunks of 20): hydrate comments & reviews only for items whose
    ///   `remoteUpdatedAt` exceeds their dedicated `knownHydratedAtByID` watermark.
    func syncWorkItems(
        accessToken: String,
        state: AssignedItemState,
        knownHydratedAtByID: [String: Date] = [:]
    ) async throws -> RemoteSyncBatch {
        let stateClause: String
        switch state {
        case .open:
            stateClause = "is:open "
        case .closed:
            stateClause = "is:closed "
        case .all:
            stateClause = ""
        }

        let assignedQuery = "\(stateClause)assignee:@me sort:updated-desc"
        let authoredPRQuery = "\(stateClause)is:pr author:@me sort:updated-desc"
        let reviewPRQuery = "\(stateClause)is:pr review-requested:@me sort:updated-desc"

        var mergedByID: [String: DiscoveredGitHubNode] = [:]
        var isCompleteSnapshot = true
        func ingest(_ nodes: [DiscoveryNode?], role: ParticipationRole) throws {
            if nodes.contains(where: { $0 == nil }) {
                isCompleteSnapshot = false
            }
            for case let node? in nodes {
                guard let parsed = try makeDiscoveredNode(from: node, role: role) else {
                    isCompleteSnapshot = false
                    continue
                }
                if var existing = mergedByID[parsed.graphQLID] {
                    if !existing.roles.contains(role) {
                        existing.roles.append(role)
                        existing.roles = ParticipationRole.allCases.filter { existing.roles.contains($0) }
                    }
                    if parsed.reviewStatus?.isRequired == true {
                        existing.reviewStatus = parsed.reviewStatus
                    }
                    mergedByID[parsed.graphQLID] = existing
                } else {
                    mergedByID[parsed.graphQLID] = parsed
                }
            }
        }

        var paginationByRole = Dictionary(
            uniqueKeysWithValues: DiscoveryRole.allCases.map { ($0, DiscoveryPaginationState()) }
        )
        var activeRoles = Set(DiscoveryRole.allCases)

        while !activeRoles.isEmpty {
            let assigned = paginationByRole[.assigned]!
            let authored = paginationByRole[.authoredPRs]!
            let reviewer = paginationByRole[.reviewRequested]!
            let phase1: Phase1DiscoveryData = try await send(
                query: Self.phase1DiscoveryQuery,
                variables: Phase1Variables(
                    assignedQuery: assignedQuery,
                    authoredPRQuery: authoredPRQuery,
                    reviewPRQuery: reviewPRQuery,
                    assignedCursor: assigned.cursor,
                    authoredCursor: authored.cursor,
                    reviewCursor: reviewer.cursor,
                    includeAssigned: activeRoles.contains(.assigned),
                    includeAuthored: activeRoles.contains(.authoredPRs),
                    includeReview: activeRoles.contains(.reviewRequested)
                ),
                accessToken: accessToken
            )

            for role in DiscoveryRole.allCases where activeRoles.contains(role) {
                guard let connection = phase1.connection(for: role) else {
                    isCompleteSnapshot = false
                    activeRoles.remove(role)
                    continue
                }

                try ingest(connection.nodes, role: role.participationRole)
                var pagination = paginationByRole[role]!
                let progress = pagination.consume(connection)
                paginationByRole[role] = pagination
                if !progress.isComplete {
                    isCompleteSnapshot = false
                }
                if !progress.hasMorePages {
                    activeRoles.remove(role)
                }
            }
        }

        // Determine which items need Phase 2 comment/review hydration using the dedicated hydration watermark (DP3)
        let changedIDs: [String] = mergedByID.values
            .filter { item in
                guard item.remoteState == .open else { return false }
                let canonical = item.canonicalID
                guard let previousHydratedAt = knownHydratedAtByID[canonical] else {
                    return true
                }
                return item.remoteUpdatedAt > previousHydratedAt
            }
            .sorted {
                if $0.remoteUpdatedAt == $1.remoteUpdatedAt {
                    return $0.canonicalID < $1.canonicalID
                }
                return $0.remoteUpdatedAt > $1.remoteUpdatedAt
            }
            .map(\.graphQLID)
        let selectedChangedIDs = hydrationRotation.select(
            from: changedIDs,
            state: state,
            limit: githubHydrationAttemptLimit
        )

        var hydratedGraphQLIDs = Set<String>()
        var activitiesByGraphQLID: [String: [RemoteActivity]] = [:]
        if !selectedChangedIDs.isEmpty {
            let chunks = stride(from: 0, to: selectedChangedIDs.count, by: 20).map {
                Array(selectedChangedIDs[$0..<min($0 + 20, selectedChangedIDs.count)])
            }
            for chunk in chunks {
                let hydrated: Phase2HydrationData = try await send(
                    query: Self.phase2HydrationQuery,
                    variables: Phase2Variables(ids: chunk),
                    accessToken: accessToken
                )
                for case let node? in hydrated.nodes {
                    guard let id = node.id else { continue }
                    activitiesByGraphQLID[id] = extractActivities(from: node)
                    if node.hasCompleteHistory {
                        hydratedGraphQLIDs.insert(id)
                    }
                }
            }
        }

        let items = mergedByID.values.map { item -> RemoteWorkItem in
            let activities = activitiesByGraphQLID[item.graphQLID] ?? []
            var people = Set(item.people)
            for activity in activities where !activity.actorLogin.isEmpty {
                people.insert(activity.actorLogin)
            }
            let wasHydrated = item.remoteState != .open
                || hydratedGraphQLIDs.contains(item.graphQLID)
                || (knownHydratedAtByID[item.canonicalID].map { item.remoteUpdatedAt <= $0 } ?? false)
            return RemoteWorkItem(
                canonicalID: item.canonicalID,
                source: .github,
                kind: item.kind,
                remoteState: item.remoteState,
                number: item.number,
                title: item.title,
                url: item.url,
                repository: item.repository,
                organization: item.organization,
                project: nil,
                repositoryOwnerKind: item.ownerKind,
                roles: item.roles,
                reviewStatus: item.reviewStatus,
                labels: item.labels,
                people: Array(people).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
                issueType: item.issueType,
                parent: item.parent,
                remoteUpdatedAt: item.remoteUpdatedAt,
                createdAt: item.createdAt,
                headerFingerprint: nil,
                activities: activities,
                wasHydrated: wasHydrated
            )
        }
        .sorted { $0.remoteUpdatedAt > $1.remoteUpdatedAt }

        return RemoteSyncBatch(items: items, isCompleteSnapshot: isCompleteSnapshot)
    }

    // MARK: - Activity Extraction (Direct Comment & Review Deep Links)

    private func extractActivities(from node: HydratedNode) -> [RemoteActivity] {
        var activities: [RemoteActivity] = []

        if let comments = node.comments?.nodes {
            for case let comment? in comments {
                guard comment.isMinimized != true,
                      let url = URL(string: comment.url),
                      let createdAt = parseDate(comment.createdAt)
                else {
                    continue
                }
                let (login, actorKind) = classifyActor(
                    comment.author,
                    viewerDidAuthor: comment.viewerDidAuthor ?? false
                )
                let preview = cleanPreview(comment.bodyText)
                activities.append(RemoteActivity(
                    externalEventID: comment.id,
                    kind: .comment,
                    actorLogin: login,
                    actorKind: actorKind,
                    occurredAt: createdAt,
                    deepLinkURL: url,
                    preview: preview.isEmpty ? "Commented" : preview
                ))
            }
        }

        if let reviews = node.reviews?.nodes {
            for case let review? in reviews {
                guard review.isMinimized != true else { continue }
                let reviewComments = review.comments?.nodes.compactMap { $0 } ?? []
                let trimmedReviewBody = cleanPreview(review.bodyText ?? "")
                let reviewState = review.state ?? "COMMENTED"

                // When a review is a bare COMMENTED wrapper around an inline code comment,
                // link directly to the inline `#discussion_r...` comment!
                if reviewState == "COMMENTED", trimmedReviewBody.isEmpty, let latestInline = reviewComments.last {
                    guard latestInline.isMinimized != true,
                          let url = URL(string: latestInline.url),
                          let createdAt = parseDate(latestInline.createdAt)
                    else {
                        continue
                    }
                    let (login, actorKind) = classifyActor(
                        latestInline.author,
                        viewerDidAuthor: latestInline.viewerDidAuthor ?? false
                    )
                    let preview = cleanPreview(latestInline.bodyText)
                    activities.append(RemoteActivity(
                        externalEventID: latestInline.id,
                        kind: .reviewComment,
                        actorLogin: login,
                        actorKind: actorKind,
                        occurredAt: createdAt,
                        deepLinkURL: url,
                        preview: preview.isEmpty ? "Commented on diff" : preview
                    ))
                    continue
                }

                // Otherwise record the review submission itself (`#pullrequestreview-...`)
                if let url = URL(string: review.url),
                   let dateString = review.submittedAt ?? review.createdAt,
                   let submittedAt = parseDate(dateString) {
                    let (login, actorKind) = classifyActor(
                        review.author,
                        viewerDidAuthor: review.viewerDidAuthor ?? false
                    )
                    let stateSummary: String
                    switch reviewState {
                    case "APPROVED":
                        stateSummary = trimmedReviewBody.isEmpty ? "Approved pull request" : "Approved: \(trimmedReviewBody)"
                    case "CHANGES_REQUESTED":
                        stateSummary = trimmedReviewBody.isEmpty ? "Changes requested" : "Changes requested: \(trimmedReviewBody)"
                    case "DISMISSED":
                        stateSummary = trimmedReviewBody.isEmpty ? "Review dismissed" : trimmedReviewBody
                    default:
                        stateSummary = trimmedReviewBody.isEmpty ? "Reviewed pull request" : trimmedReviewBody
                    }
                    activities.append(RemoteActivity(
                        externalEventID: review.id,
                        kind: .review,
                        actorLogin: login,
                        actorKind: actorKind,
                        occurredAt: submittedAt,
                        deepLinkURL: url,
                        preview: stateSummary
                    ))
                }

                // Capture all non-minimized inline comments in this review
                for inlineComment in reviewComments {
                    guard inlineComment.isMinimized != true,
                          let url = URL(string: inlineComment.url),
                          let createdAt = parseDate(inlineComment.createdAt)
                    else {
                        continue
                    }
                    let (login, actorKind) = classifyActor(
                        inlineComment.author,
                        viewerDidAuthor: inlineComment.viewerDidAuthor ?? false
                    )
                    let preview = cleanPreview(inlineComment.bodyText)
                    activities.append(RemoteActivity(
                        externalEventID: inlineComment.id,
                        kind: .reviewComment,
                        actorLogin: login,
                        actorKind: actorKind,
                        occurredAt: createdAt,
                        deepLinkURL: url,
                        preview: preview.isEmpty ? "Commented on diff" : preview
                    ))
                }
            }
        }

        return activities.sorted { $0.occurredAt < $1.occurredAt }
    }

    private func classifyActor(
        _ actor: ActorNode?,
        viewerDidAuthor: Bool
    ) -> (login: String, kind: ActorKind) {
        let login = actor?.login ?? "ghost"
        if viewerDidAuthor {
            return (login, .viewer)
        }
        guard let actor else {
            return ("ghost", .unknown)
        }
        if actor.typename == "Bot" || login.hasSuffix("[bot]") {
            return (login, .bot)
        }
        return (login, .human)
    }

    private func cleanPreview(_ raw: String) -> String {
        let compact = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if compact.count <= 110 {
            return compact
        }
        return String(compact.prefix(107)) + "…"
    }

    // MARK: - HTTP & Decoding

    private func send<RequestVariables: Encodable, ResponseData: Decodable>(
        query: String,
        variables: RequestVariables,
        accessToken: String
    ) async throws -> ResponseData {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(
            GraphQLRequest(query: query, variables: variables)
        )

        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch is HTTPTransportError {
            throw GitHubServiceError.invalidResponse
        }
        try validateHTTP(response)

        let envelope: GraphQLEnvelope<ResponseData>
        do {
            envelope = try decoder.decode(GraphQLEnvelope.self, from: response.data)
        } catch {
            throw GitHubServiceError.invalidResponse
        }

        if let firstError = envelope.errors?.first(where: { !isTolerablePartialError($0) }) {
            if firstError.type == "RATE_LIMITED"
                || firstError.message.localizedCaseInsensitiveContains("rate limit") {
                throw GitHubServiceError.rateLimited(nil)
            }
            if firstError.message.localizedCaseInsensitiveContains("SAML")
                || firstError.message.localizedCaseInsensitiveContains("single sign-on") {
                throw GitHubServiceError.ssoRequired(nil)
            }
            throw GitHubServiceError.graphQL(firstError.message)
        }

        guard let data = envelope.data else {
            throw GitHubServiceError.invalidResponse
        }
        return data
    }

    private func validateHTTP(_ response: HTTPResponse) throws {
        switch response.statusCode {
        case 200..<300:
            if requiresSSO(response) {
                throw GitHubServiceError.ssoRequired(ssoURL(from: response))
            }
            return
        case 401:
            throw GitHubServiceError.authenticationRequired
        case 403, 429:
            if requiresSSO(response) {
                throw GitHubServiceError.ssoRequired(ssoURL(from: response))
            }
            if response.statusCode == 429
                || response.header("x-ratelimit-remaining") == "0"
                || response.header("retry-after") != nil {
                let reset: Date?
                if let retryAfter = response.header("retry-after").flatMap(TimeInterval.init) {
                    reset = Date().addingTimeInterval(retryAfter)
                } else {
                    reset = response.header("x-ratelimit-reset")
                        .flatMap(TimeInterval.init)
                        .map(Date.init(timeIntervalSince1970:))
                }
                throw GitHubServiceError.rateLimited(reset)
            }
            throw GitHubServiceError.httpStatus(response.statusCode, nil)
        default:
            throw GitHubServiceError.httpStatus(response.statusCode, nil)
        }
    }

    private func makeDiscoveredNode(
        from node: DiscoveryNode,
        role: ParticipationRole
    ) throws -> DiscoveredGitHubNode? {
        let kind: WorkItemKind
        switch node.typename {
        case "Issue":
            kind = .issue
        case "PullRequest":
            kind = .pullRequest
        default:
            return nil
        }

        guard let id = node.id,
              let rawState = node.state,
              let state = WorkItemState(rawValue: rawState.lowercased()),
              let number = node.number,
              let title = node.title,
              let urlString = node.url,
              let updatedAtString = node.updatedAt,
              let repository = node.repository,
              let url = URL(string: urlString),
              let updatedAt = parseDate(updatedAtString)
        else {
            throw GitHubServiceError.invalidResponse
        }

        let createdAt = node.createdAt.flatMap(parseDate) ?? updatedAt
        let parent = try node.parent.map { parent -> ParentIssueReference in
            guard let parentURL = URL(string: parent.url) else {
                throw GitHubServiceError.invalidResponse
            }
            return ParentIssueReference(
                id: parent.id,
                canonicalID: "gh:issue:\(parent.repository.nameWithOwner.lowercased())#\(parent.number)",
                number: parent.number,
                title: parent.title,
                url: parentURL,
                repository: parent.repository.nameWithOwner
            )
        }

        let reviewStatus: ReviewerStatus? = kind == .pullRequest
            ? ReviewerStatus(
                userVote: nil,
                isRequired: role == .reviewer,
                hasDeclined: false,
                isDraft: node.isDraft ?? false,
                teamReview: false
            )
            : nil

        let canonicalPrefix = kind == .issue ? "gh:issue" : "gh:pr"
        let canonicalID = "\(canonicalPrefix):\(repository.nameWithOwner.lowercased())#\(number)"
        let people = node.author.map { [$0.login] } ?? []

        return DiscoveredGitHubNode(
            graphQLID: id,
            canonicalID: canonicalID,
            kind: kind,
            remoteState: state,
            number: number,
            title: title,
            url: url,
            repository: repository.nameWithOwner,
            organization: repository.owner.login,
            ownerKind: ownerKind(from: repository.owner.typename),
            roles: [role],
            reviewStatus: reviewStatus,
            labels: node.labels?.nodes.map(\.name) ?? [],
            people: people,
            issueType: node.issueType?.name,
            parent: kind == .issue ? parent : nil,
            remoteUpdatedAt: updatedAt,
            createdAt: createdAt
        )
    }

    private func ownerKind(from typename: String) -> RepositoryOwnerKind {
        switch typename {
        case "Organization":
            return .organization
        case "User":
            return .user
        default:
            return .unknown
        }
    }

    private func isTolerablePartialError(_ error: GraphQLError) -> Bool {
        let message = error.message.lowercased()
        let isAccessOrMissing = error.type == "FORBIDDEN"
            || error.type == "NOT_FOUND"
            || message.contains("not found")
            || message.contains("could not resolve")
            || message.contains("access")
        guard isAccessOrMissing else { return false }

        if error.path?.contains(where: { $0.stringValue == "parent" }) == true {
            return true
        }
        if error.path?.first?.stringValue == "nodes" {
            return true
        }
        return false
    }

    private func ssoURL(from response: HTTPResponse) -> URL? {
        guard let header = response.header("x-github-sso"),
              requiresSSO(response)
        else {
            return nil
        }
        for component in header.split(separator: ";") {
            let pair = component.trimmingCharacters(in: .whitespacesAndNewlines)
            guard pair.lowercased().hasPrefix("url=") else {
                continue
            }
            return URL(string: String(pair.dropFirst(4)))
        }
        return nil
    }

    private func requiresSSO(_ response: HTTPResponse) -> Bool {
        guard let header = response.header("x-github-sso")?.lowercased() else {
            return false
        }
        return header.contains("required") || header.contains("partial-results")
    }

    private func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    // MARK: - GraphQL Documents

    private static let viewerQuery = """
    query Viewer {
      viewer {
        id
        login
        organizations(first: 100) {
          nodes {
            login
          }
        }
      }
    }
    """

    private static let phase1DiscoveryQuery = """
    query Phase1Discovery(
      $assignedQuery: String!,
      $authoredPRQuery: String!,
      $reviewPRQuery: String!,
      $assignedCursor: String,
      $authoredCursor: String,
      $reviewCursor: String,
      $includeAssigned: Boolean!,
      $includeAuthored: Boolean!,
      $includeReview: Boolean!
    ) {
      assigned: search(query: $assignedQuery, type: ISSUE, first: 100, after: $assignedCursor)
        @include(if: $includeAssigned) {
        issueCount
        pageInfo { hasNextPage endCursor }
        nodes { ...WorkNodeFields }
      }
      authoredPRs: search(query: $authoredPRQuery, type: ISSUE, first: 50, after: $authoredCursor)
        @include(if: $includeAuthored) {
        issueCount
        pageInfo { hasNextPage endCursor }
        nodes { ...WorkNodeFields }
      }
      reviewRequested: search(query: $reviewPRQuery, type: ISSUE, first: 50, after: $reviewCursor)
        @include(if: $includeReview) {
        issueCount
        pageInfo { hasNextPage endCursor }
        nodes { ...WorkNodeFields }
      }
    }

    fragment WorkNodeFields on SearchResultItem {
      __typename
      ... on Issue {
        id
        state
        number
        title
        url
        createdAt
        updatedAt
        author { __typename login }
        repository {
          nameWithOwner
          owner { __typename login }
        }
        labels(first: 25) { nodes { name } }
        issueType { name }
        parent {
          id
          number
          title
          url
          repository { nameWithOwner }
        }
      }
      ... on PullRequest {
        id
        state
        isDraft
        number
        title
        url
        createdAt
        updatedAt
        author { __typename login }
        repository {
          nameWithOwner
          owner { __typename login }
        }
        labels(first: 25) { nodes { name } }
      }
    }
    """

    private static let phase2HydrationQuery = """
    query Phase2Activity($ids: [ID!]!) {
      nodes(ids: $ids) {
        __typename
        ... on Issue {
          id
          comments(last: 10) {
            pageInfo { hasPreviousPage }
            nodes {
              id
              url
              createdAt
              bodyText
              isMinimized
              viewerDidAuthor
              author { __typename login }
            }
          }
        }
        ... on PullRequest {
          id
          comments(last: 10) {
            pageInfo { hasPreviousPage }
            nodes {
              id
              url
              createdAt
              bodyText
              isMinimized
              viewerDidAuthor
              author { __typename login }
            }
          }
          reviews(last: 8, states: [COMMENTED, APPROVED, CHANGES_REQUESTED, DISMISSED]) {
            pageInfo { hasPreviousPage }
            nodes {
              id
              url
              state
              createdAt
              submittedAt
              bodyText
              isMinimized
              viewerDidAuthor
              author { __typename login }
              comments(last: 10) {
                pageInfo { hasPreviousPage }
                nodes {
                  id
                  url
                  createdAt
                  bodyText
                  isMinimized
                  viewerDidAuthor
                  author { __typename login }
                }
              }
            }
          }
        }
      }
    }
    """
}

// MARK: - Wire DTOs

private struct DiscoveredGitHubNode {
    let graphQLID: String
    let canonicalID: String
    let kind: WorkItemKind
    let remoteState: WorkItemState
    let number: Int
    let title: String
    let url: URL
    let repository: String
    let organization: String
    let ownerKind: RepositoryOwnerKind
    var roles: [ParticipationRole]
    var reviewStatus: ReviewerStatus?
    let labels: [String]
    let people: [String]
    let issueType: String?
    let parent: ParentIssueReference?
    let remoteUpdatedAt: Date
    let createdAt: Date
}

private final class HydrationAttemptRotation: @unchecked Sendable {
    private let lock = NSLock()
    private var queueByState: [AssignedItemState: [String]] = [:]

    func select(
        from orderedIDs: [String],
        state: AssignedItemState,
        limit: Int
    ) -> [String] {
        lock.lock()
        defer { lock.unlock() }

        guard !orderedIDs.isEmpty else {
            return []
        }
        let currentIDs = Set(orderedIDs)
        var queue = (queueByState[state] ?? []).filter { currentIDs.contains($0) }
        let queuedIDs = Set(queue)
        queue.append(contentsOf: orderedIDs.filter { !queuedIDs.contains($0) })
        let selected = Array(queue.prefix(limit))
        queueByState[state] = Array(queue.dropFirst(selected.count)) + selected
        return selected
    }
}

private struct GraphQLRequest<RequestVariables: Encodable>: Encodable {
    let query: String
    let variables: RequestVariables
}

private struct EmptyVariables: Encodable {}

private struct Phase1Variables: Encodable {
    let assignedQuery: String
    let authoredPRQuery: String
    let reviewPRQuery: String
    let assignedCursor: String?
    let authoredCursor: String?
    let reviewCursor: String?
    let includeAssigned: Bool
    let includeAuthored: Bool
    let includeReview: Bool
}

private struct Phase2Variables: Encodable {
    let ids: [String]
}

private struct GraphQLEnvelope<ResponseData: Decodable>: Decodable {
    let data: ResponseData?
    let errors: [GraphQLError]?
}

private struct GraphQLError: Decodable {
    let message: String
    let type: String?
    let path: [GraphQLPath]?
}

private enum GraphQLPath: Decodable {
    case key(String)
    case index(Int)

    var stringValue: String? {
        if case .key(let value) = self {
            return value
        }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let key = try? container.decode(String.self) {
            self = .key(key)
        } else {
            self = .index(try container.decode(Int.self))
        }
    }
}

private struct ViewerData: Decodable {
    let viewer: ViewerNode
}

private struct ViewerNode: Decodable {
    let id: String
    let login: String
    let organizations: OrganizationConnection
}

private struct OrganizationConnection: Decodable {
    let nodes: [OrganizationNode]
}

private struct OrganizationNode: Decodable {
    let login: String
}

private struct Phase1DiscoveryData: Decodable {
    let assigned: DiscoveryConnection?
    let authoredPRs: DiscoveryConnection?
    let reviewRequested: DiscoveryConnection?

    func connection(for role: DiscoveryRole) -> DiscoveryConnection? {
        switch role {
        case .assigned:
            assigned
        case .authoredPRs:
            authoredPRs
        case .reviewRequested:
            reviewRequested
        }
    }
}

private enum DiscoveryRole: CaseIterable, Hashable {
    case assigned
    case authoredPRs
    case reviewRequested

    var participationRole: ParticipationRole {
        switch self {
        case .assigned: .assigned
        case .authoredPRs: .authored
        case .reviewRequested: .reviewer
        }
    }
}

private struct DiscoveryPaginationState {
    var cursor: String?
    private var resultCount = 0
    private var seenCursors: Set<String> = []

    mutating func consume(
        _ connection: DiscoveryConnection
    ) -> (hasMorePages: Bool, isComplete: Bool) {
        resultCount += connection.nodes.count
        let reportsCappedSearch = (connection.issueCount ?? 0) >= githubSearchResultLimit
        guard resultCount < githubSearchResultLimit else {
            return (false, false)
        }
        guard let pageInfo = connection.pageInfo else {
            return (false, false)
        }
        guard pageInfo.hasNextPage else {
            return (false, !reportsCappedSearch)
        }
        guard let nextCursor = pageInfo.endCursor,
              !nextCursor.isEmpty,
              seenCursors.insert(nextCursor).inserted
        else {
            return (false, false)
        }
        cursor = nextCursor
        return (true, !reportsCappedSearch)
    }
}

private struct DiscoveryPageInfo: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
}

private struct DiscoveryConnection: Decodable {
    let issueCount: Int?
    let pageInfo: DiscoveryPageInfo?
    let nodes: [DiscoveryNode?]
}

private struct DiscoveryNode: Decodable {
    let typename: String
    let id: String?
    let state: String?
    let isDraft: Bool?
    let number: Int?
    let title: String?
    let url: String?
    let createdAt: String?
    let updatedAt: String?
    let author: ActorNode?
    let repository: RepositoryNode?
    let labels: LabelConnection?
    let issueType: IssueTypeNode?
    let parent: ParentNode?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case id, state, isDraft, number, title, url, createdAt, updatedAt
        case author, repository, labels, issueType, parent
    }
}

private struct ActorNode: Decodable {
    let typename: String?
    let login: String

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case login
    }
}

private struct RepositoryNode: Decodable {
    let nameWithOwner: String
    let owner: RepositoryOwnerNode
}

private struct RepositoryOwnerNode: Decodable {
    let typename: String
    let login: String

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case login
    }
}

private struct LabelConnection: Decodable {
    let nodes: [LabelNode]
}

private struct LabelNode: Decodable {
    let name: String
}

private struct IssueTypeNode: Decodable {
    let name: String
}

private struct ParentNode: Decodable {
    let id: String
    let number: Int
    let title: String
    let url: String
    let repository: ParentRepositoryNode
}

private struct ParentRepositoryNode: Decodable {
    let nameWithOwner: String
}

private struct Phase2HydrationData: Decodable {
    let nodes: [HydratedNode?]
}

private struct HydratedNode: Decodable {
    let typename: String?
    let id: String?
    let comments: CommentConnection?
    let reviews: ReviewConnection?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case id, comments, reviews
    }

    var hasCompleteHistory: Bool {
        guard typename == "Issue" || typename == "PullRequest",
              comments?.hasCompleteHistory == true
        else {
            return false
        }
        if typename == "PullRequest" {
            return reviews?.hasCompleteHistory == true
        }
        return true
    }
}

private struct CommentConnection: Decodable {
    let pageInfo: HydrationPageInfo?
    let nodes: [CommentNode?]

    var hasCompleteHistory: Bool {
        pageInfo?.hasPreviousPage == false
            && nodes.allSatisfy { $0 != nil }
    }
}

private struct CommentNode: Decodable {
    let id: String
    let url: String
    let createdAt: String
    let bodyText: String
    let isMinimized: Bool?
    let viewerDidAuthor: Bool?
    let author: ActorNode?
}

private struct ReviewConnection: Decodable {
    let pageInfo: HydrationPageInfo?
    let nodes: [ReviewNode?]

    var hasCompleteHistory: Bool {
        guard pageInfo?.hasPreviousPage == false else {
            return false
        }
        for review in nodes {
            guard let review,
                  review.comments?.hasCompleteHistory == true
            else {
                return false
            }
        }
        return true
    }
}

private struct ReviewNode: Decodable {
    let id: String
    let url: String
    let state: String?
    let createdAt: String?
    let submittedAt: String?
    let bodyText: String?
    let isMinimized: Bool?
    let viewerDidAuthor: Bool?
    let author: ActorNode?
    let comments: CommentConnection?
}

private struct HydrationPageInfo: Decodable {
    let hasPreviousPage: Bool?
}
