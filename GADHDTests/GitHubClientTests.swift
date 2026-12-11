import Foundation
import Testing
@testable import GADHD

@Suite("GitHub two-phase work sync")
struct GitHubClientTests {
    @Test
    func decodesPhase1DiscoveryAndPhase2CommentDeepLinks() async throws {
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(json: phase1Response),
                httpResponse(json: phase2HydrationResponse)
            ]
        )
        let client = GitHubClient(transport: transport)

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: [:]
        )
        let items = batch.items

        #expect(items.count == 2)
        let issue = try #require(items.first { $0.canonicalID == "gh:issue:acme/app#101" })
        #expect(issue.parent?.title == "GitHub menu-bar access")
        #expect(issue.labels == ["urgent", "triage"])
        #expect(issue.issueType == "Bug")
        let botComment = try #require(issue.activities.first { $0.actorKind == .bot })
        #expect(botComment.actorLogin == "github-actions")
        let humanComment = try #require(issue.activities.last { $0.actorKind == .human })
        #expect(humanComment.deepLinkURL.absoluteString == "https://github.com/acme/app/issues/101#issuecomment-501")
        #expect(humanComment.actorLogin == "bob")

        let pr = try #require(items.first { $0.canonicalID == "gh:pr:acme/app#202" })
        #expect(pr.kind == .pullRequest)
        #expect(pr.roles.contains(.authored))
        #expect(pr.roles.contains(.reviewer))
        // Empty review body should fall through to inline PullRequestReviewComment #discussion_r URL!
        #expect(pr.activities.last?.deepLinkURL.absoluteString == "https://github.com/acme/app/pull/202#discussion_r9901")
        #expect(pr.activities.last?.actorLogin == "alice")

        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].headers["Authorization"] == "Bearer token")
        #expect(requests[0].body.contains("assignee:@me"))
        #expect(requests[0].body.contains("review-requested:@me"))
        #expect(requests[1].body.contains("nodes(ids:"))
    }

    @Test(arguments: StateQueryCase.allCases)
    func buildsTheRequestedStateQueriesAcrossAllThreeAliases(_ testCase: StateQueryCase) async throws {
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(
                    json: """
                    {
                      "data": {
                        "assigned": {
                          "pageInfo": {"hasNextPage": false, "endCursor": null},
                          "nodes": []
                        },
                        "authoredPRs": {
                          "pageInfo": {"hasNextPage": false, "endCursor": null},
                          "nodes": []
                        },
                        "reviewRequested": {
                          "pageInfo": {"hasNextPage": false, "endCursor": null},
                          "nodes": []
                        }
                      }
                    }
                    """
                )
            ]
        )
        let client = GitHubClient(transport: transport)

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: testCase.state,
            knownHydratedAtByID: [:]
        )
        #expect(batch.items.isEmpty)

        let body = try #require(await transport.recordedRequests().first?.body)
        #expect(body.contains("assignee:@me"))
        #expect(body.contains("author:@me"))
        #expect(body.contains("review-requested:@me"))
        #expect(body.contains(testCase.expectedText) == testCase.shouldContain)
    }

    @Test
    func skipsPhase2HydrationForUnchangedItems() async throws {
        let unchangedUpdatedAt = ISO8601DateFormatter().date(from: "2026-12-07T12:00:00Z")!
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(json: singleIssuePhase1Response)
            ]
        )
        let client = GitHubClient(transport: transport)

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: ["gh:issue:acme/app#101": unchangedUpdatedAt]
        )

        #expect(batch.items.count == 1)
        #expect(batch.isCompleteSnapshot == true)
        let requests = await transport.recordedRequests()
        // Only Phase 1 ran — zero Phase 2 hydration calls when updatedAt didn't change!
        #expect(requests.count == 1)
    }

    @Test(arguments: DiscoveryCapRoleCase.allCases)
    func followsEveryRoleCursorAndMarksTheSearchCapIncomplete(
        _ testCase: DiscoveryCapRoleCase
    ) async throws {
        let transport = StubHTTPTransport { request in
            let variables = graphQLVariables(from: graphQLBody(from: request))
            let page = discoveryPageNumber(for: testCase, variables: variables)
            return httpResponse(
                json: paginatedDiscoveryResponse(for: testCase, page: page)
            )
        }
        let client = GitHubClient(transport: transport)

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: .closed,
            knownHydratedAtByID: [:]
        )

        #expect(batch.items.count == 1_000)
        #expect(batch.isCompleteSnapshot == false)
        let requests = await transport.recordedRequests()
        #expect(requests.count == testCase.pageCount)
        for request in requests.dropFirst() {
            let variables = graphQLVariables(from: request.body)
            #expect(variables[testCase.includeVariable] as? Bool == true)
            for otherCase in DiscoveryCapRoleCase.allCases where otherCase != testCase {
                #expect(variables[otherCase.includeVariable] as? Bool == false)
            }
        }
    }

    @Test(arguments: IncompleteDiscoveryCase.allCases)
    func marksBrokenDiscoveryPagesIncomplete(
        _ testCase: IncompleteDiscoveryCase
    ) async throws {
        let assignedConnections: [String]
        switch testCase {
        case .missingPageInfo:
            assignedConnections = [#"{"nodes":[]}"#]
        case .nullNode:
            assignedConnections = [discoveryConnectionJSON(nodes: ["null"])]
        case .unsupportedNode:
            assignedConnections = [discoveryConnectionJSON(nodes: [#"{"__typename":"Unknown"}"#])]
        case .missingCursor:
            assignedConnections = [
                discoveryConnectionJSON(
                    nodes: [],
                    issueCount: 0,
                    hasNextPage: true,
                    endCursor: nil
                )
            ]
        case .repeatedCursor:
            assignedConnections = Array(
                repeating: discoveryConnectionJSON(
                    nodes: [],
                    issueCount: 0,
                    hasNextPage: true,
                    endCursor: "assigned-repeat"
                ),
                count: 2
            )
        }
        let transport = StubHTTPTransport(
            responses: assignedConnections.map { assigned in
                httpResponse(
                    json: discoveryEnvelopeJSON(
                        assigned: assigned,
                        authoredPRs: emptyDiscoveryConnectionJSON,
                        reviewRequested: emptyDiscoveryConnectionJSON
                    )
                )
            }
        )
        let client = GitHubClient(transport: transport)

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: [:]
        )

        #expect(batch.items.isEmpty)
        #expect(batch.isCompleteSnapshot == false)
        let requests = await transport.recordedRequests()
        #expect(requests.count == testCase.expectedRequestCount)
        if testCase == .repeatedCursor,
           let body = requests.last?.body {
            #expect(
                graphQLVariables(from: body)["assignedCursor"] as? String
                    == "assigned-repeat"
            )
        }
    }

    @Test(arguments: RoleOverlapCase.allCases)
    func mergesEveryOverlappingRole(_ testCase: RoleOverlapCase) async throws {
        let node = discoveryNodeJSON(
            id: "shared-pr",
            number: 202,
            kind: .pullRequest,
            state: "OPEN",
            updatedAt: "2026-12-07T11:00:00Z"
        )
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(
                    json: discoveryEnvelopeJSON(
                        assigned: discoveryConnectionJSON(
                            nodes: testCase.includes(.assigned) ? [node] : []
                        ),
                        authoredPRs: discoveryConnectionJSON(
                            nodes: testCase.includes(.authored) ? [node] : []
                        ),
                        reviewRequested: discoveryConnectionJSON(
                            nodes: testCase.includes(.reviewer) ? [node] : []
                        )
                    )
                )
            ]
        )
        let client = GitHubClient(transport: transport)
        let updatedAt = try #require(
            ISO8601DateFormatter().date(from: "2026-12-07T11:00:00Z")
        )

        let batch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: [
                "gh:pr:acme/app#202": updatedAt
            ]
        )

        let item = try #require(batch.items.first)
        #expect(batch.items.count == 1)
        #expect(Set(item.roles) == testCase.expectedRoles)
        #expect(item.reviewStatus?.isRequired == testCase.includes(.reviewer))
        #expect(batch.isCompleteSnapshot == true)
    }

    @Test(arguments: HydrationFailureCase.allCases)
    func rotatesPastFailedHydrationAttemptsWithinTheBudget(
        _ testCase: HydrationFailureCase
    ) async throws {
        let nodes = (0...60).map { index in
            discoveryNodeJSON(
                id: "issue-\(index)",
                number: 1_000 + index,
                kind: .issue,
                state: "OPEN",
                updatedAt: String(
                    format: "2026-12-07T12:%02d:%02dZ",
                    index / 60,
                    index % 60
                )
            )
        }
        let discoveryResponse = discoveryEnvelopeJSON(
            assigned: discoveryConnectionJSON(nodes: nodes),
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
        let transport = StubHTTPTransport { request in
            let body = graphQLBody(from: request)
            guard body.contains("nodes(ids:") else {
                return httpResponse(json: discoveryResponse)
            }
            let ids = graphQLIDs(from: body)
            return httpResponse(
                json: failedHydrationResponse(
                    count: ids.count,
                    failureCase: testCase
                )
            )
        }
        let client = GitHubClient(transport: transport)

        let firstBatch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: [:]
        )
        let secondBatch = try await client.syncWorkItems(
            accessToken: "token",
            state: .open,
            knownHydratedAtByID: [:]
        )

        #expect(firstBatch.items.allSatisfy { !$0.wasHydrated })
        #expect(secondBatch.items.allSatisfy { !$0.wasHydrated })
        let hydrationRequests = await transport.recordedRequests().filter {
            $0.body.contains("nodes(ids:")
        }
        #expect(hydrationRequests.count == 6)
        let firstIDs = Set(
            hydrationRequests.prefix(3).flatMap { graphQLIDs(from: $0.body) }
        )
        let secondIDs = Set(
            hydrationRequests.dropFirst(3).flatMap { graphQLIDs(from: $0.body) }
        )
        #expect(firstIDs.count == 60)
        #expect(secondIDs.count == 60)
        #expect(firstIDs.subtracting(secondIDs) == ["issue-1"])
        #expect(secondIDs.subtracting(firstIDs) == ["issue-0"])
    }

    @Test
    func keepsUnattemptedItemsAheadOfFailedItemsAfterSuccessfulHydration() async throws {
        let timestamp = "2026-12-07T12:00:00Z"
        let nodes = (0..<120).map {
            discoveryNodeJSON(id: "issue-\($0)", number: 1_000 + $0, kind: .issue, state: "OPEN", updatedAt: timestamp)
        }
        let firstDiscoveryResponse = discoveryEnvelopeJSON(
            assigned: discoveryConnectionJSON(
                nodes: Array(nodes.prefix(100)), issueCount: 120, hasNextPage: true, endCursor: "next"
            ),
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
        let finalDiscoveryResponse = discoveryEnvelopeJSON(
            assigned: discoveryConnectionJSON(nodes: Array(nodes.suffix(20)), issueCount: 120),
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
        let failedIDs = Set((0..<59).map { "issue-\($0)" })
        let transport = StubHTTPTransport { request in
            let body = graphQLBody(from: request)
            guard body.contains("nodes(ids:") else {
                let firstPage = graphQLVariables(from: body)["assignedCursor"] as? String == nil
                return httpResponse(json: firstPage ? firstDiscoveryResponse : finalDiscoveryResponse)
            }
            let hydrated = graphQLIDs(from: body).map { id in
                failedIDs.contains(id) ? "null" : """
                {"__typename":"Issue","id":"\(id)","comments":\(hydrationConnectionJSON(nodes: []))}
                """
            }
            return httpResponse(json: #"{"data":{"nodes":["# + hydrated.joined(separator: ",") + "]}}")
        }
        let client = GitHubClient(transport: transport)
        let first = try await client.syncWorkItems(accessToken: "token", state: .open, knownHydratedAtByID: [:])
        let watermarks = Dictionary(uniqueKeysWithValues: first.items.filter(\.wasHydrated).map {
            ($0.canonicalID, $0.remoteUpdatedAt)
        })
        #expect(watermarks.count == 1)
        _ = try await client.syncWorkItems(accessToken: "token", state: .open, knownHydratedAtByID: watermarks)
        let hydrationRequests = await transport.recordedRequests().filter { $0.body.contains("nodes(ids:") }
        let firstIDs = Set(hydrationRequests.prefix(3).flatMap { graphQLIDs(from: $0.body) })
        let secondIDs = Set(hydrationRequests.dropFirst(3).flatMap { graphQLIDs(from: $0.body) })
        #expect(firstIDs.count == 60)
        #expect(secondIDs.count == 60)
        #expect(firstIDs.isDisjoint(with: secondIDs))
    }

    @Test(arguments: IncompleteHydrationCase.allCases)
    func retainsUnreadActivityHistoryForAnotherAttempt(
        _ testCase: IncompleteHydrationCase
    ) async throws {
        let updatedAt = "2026-12-07T12:00:00Z"
        let discoveryResponse = discoveryEnvelopeJSON(
            assigned: discoveryConnectionJSON(
                nodes: [
                    discoveryNodeJSON(
                        id: "partial-pr",
                        number: 202,
                        kind: .pullRequest,
                        state: "OPEN",
                        updatedAt: updatedAt
                    )
                ]
            ),
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
        let transport = StubHTTPTransport { request in
            let body = graphQLBody(from: request)
            if body.contains("nodes(ids:") {
                return httpResponse(
                    json: incompleteHydrationResponse(for: testCase)
                )
            }
            return httpResponse(json: discoveryResponse)
        }
        let client = GitHubClient(transport: transport)
        let knownHydratedAt = try #require(
            ISO8601DateFormatter().date(from: "2026-12-07T11:00:00Z")
        )
        var batches: [RemoteSyncBatch] = []
        for _ in 0..<2 {
            batches.append(
                try await client.syncWorkItems(
                    accessToken: "token",
                    state: .open,
                    knownHydratedAtByID: [
                        "gh:pr:acme/app#202": knownHydratedAt
                    ]
                )
            )
        }

        #expect(
            batches.allSatisfy { $0.items.first?.wasHydrated == false }
        )
        let hydrationRequests = await transport.recordedRequests().filter {
            $0.body.contains("nodes(ids:")
        }
        #expect(hydrationRequests.count == 2)
    }

    @Test
    func toleratesPartialNodeErrorsInPhase2AndSurfaces403RetryAfterAsRateLimited() async throws {
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(json: singleIssuePhase1Response),
                httpResponse(
                    json: """
                    {
                      "data": { "nodes": [null] },
                      "errors": [{
                        "type": "NOT_FOUND",
                        "path": ["nodes", 0],
                        "message": "Could not resolve to a node with the global id."
                      }]
                    }
                    """
                ),
                HTTPResponse(
                    statusCode: 403,
                    headers: ["Retry-After": "120", "x-ratelimit-remaining": "4900"],
                    data: Data()
                )
            ]
        )
        let client = GitHubClient(transport: transport)

        // Phase 2 partial NOT_FOUND error must NOT abort the sync
        let batch = try await client.syncWorkItems(accessToken: "token", state: .open, knownHydratedAtByID: [:])
        #expect(batch.items.count == 1)
        #expect(batch.items[0].wasHydrated == false)

        // HTTP 403 with Retry-After must classify as .rateLimited, not generic .httpStatus(403)
        do {
            _ = try await client.viewer(accessToken: "token")
            Issue.record("Expected 403 Retry-After to throw rateLimited.")
        } catch let error as GitHubServiceError {
            guard case .rateLimited(let resetAt) = error, resetAt != nil else {
                Issue.record("Expected rateLimited with reset date, got \(error).")
                return
            }
        }
    }

    @Test
    func surfacesSAMLAuthorizationFromA200Response() async throws {
        let authorizationURL = URL(
            string: "https://github.com/orgs/acme/sso?authorization_request=1"
        )!
        let transport = StubHTTPTransport(
            responses: [
                HTTPResponse(
                    statusCode: 200,
                    headers: [
                        "x-github-sso": "required; url=\(authorizationURL.absoluteString)"
                    ],
                    data: Data(#"{"data":{"viewer":{"id":"1","login":"dev","organizations":{"nodes":[]}}}}"#.utf8)
                )
            ]
        )
        let client = GitHubClient(transport: transport)

        do {
            _ = try await client.viewer(accessToken: "token")
            Issue.record("Expected GitHub SSO authorization to be surfaced.")
        } catch let error as GitHubServiceError {
            #expect(error == .ssoRequired(authorizationURL))
        }
    }

    @Test
    func readsTheOrganizationsCoveredByTheToken() async throws {
        let transport = StubHTTPTransport(
            responses: [
                httpResponse(
                    json: """
                    {
                      "data": {
                        "viewer": {
                          "id": "account-1",
                          "login": "dev",
                          "organizations": {
                            "nodes": [
                              {"login": "beta-org"},
                              {"login": "Acme"}
                            ]
                          }
                        }
                      }
                    }
                    """
                )
            ]
        )
        let client = GitHubClient(transport: transport)

        let account = try await client.viewer(accessToken: "token")

        #expect(account.login == "dev")
        #expect(account.organizations == ["Acme", "beta-org"])
    }
}

enum DiscoveryCapRoleCase: CaseIterable, Sendable, Hashable {
    case assigned
    case authored
    case reviewRequested

    var pageSize: Int {
        switch self {
        case .assigned: 100
        case .authored, .reviewRequested: 50
        }
    }

    var pageCount: Int {
        1_000 / pageSize
    }

    var cursorVariable: String {
        switch self {
        case .assigned: "assignedCursor"
        case .authored: "authoredCursor"
        case .reviewRequested: "reviewCursor"
        }
    }

    var includeVariable: String {
        switch self {
        case .assigned: "includeAssigned"
        case .authored: "includeAuthored"
        case .reviewRequested: "includeReview"
        }
    }

    var itemKind: WorkItemKind {
        switch self {
        case .assigned: .issue
        case .authored, .reviewRequested: .pullRequest
        }
    }

    var idPrefix: String {
        switch self {
        case .assigned: "assigned"
        case .authored: "authored"
        case .reviewRequested: "review"
        }
    }
}

enum IncompleteDiscoveryCase: CaseIterable, Sendable, Hashable {
    case missingPageInfo
    case nullNode
    case unsupportedNode
    case missingCursor
    case repeatedCursor

    var expectedRequestCount: Int {
        self == .repeatedCursor ? 2 : 1
    }
}

enum RoleOverlapCase: CaseIterable, Sendable {
    case assignedAndAuthored
    case authoredAndReviewer
    case allRoles

    var expectedRoles: Set<ParticipationRole> {
        switch self {
        case .assignedAndAuthored: [.assigned, .authored]
        case .authoredAndReviewer: [.authored, .reviewer]
        case .allRoles: [.assigned, .authored, .reviewer]
        }
    }

    func includes(_ role: ParticipationRole) -> Bool {
        expectedRoles.contains(role)
    }
}

enum HydrationFailureCase: CaseIterable, Sendable {
    case missingNodes
    case partialNotFound
}

enum IncompleteHydrationCase: CaseIterable, Sendable {
    case olderComments
    case olderReviews
    case olderInlineComments
    case missingPageInfo
}

enum StateQueryCase: CaseIterable, Sendable {
    case open
    case closed
    case all

    var state: AssignedItemState {
        switch self {
        case .open: return .open
        case .closed: return .closed
        case .all: return .all
        }
    }

    var expectedText: String {
        switch self {
        case .open: return "is:open"
        case .closed: return "is:closed"
        case .all: return "is:open"
        }
    }

    var shouldContain: Bool {
        self != .all
    }
}

private func graphQLVariables(from body: String) -> [String: Any] {
    guard let data = body.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let variables = object["variables"] as? [String: Any]
    else {
        return [:]
    }
    return variables
}

private func graphQLBody(from request: URLRequest) -> String {
    String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
}

private func graphQLIDs(from body: String) -> [String] {
    graphQLVariables(from: body)["ids"] as? [String] ?? []
}

private func discoveryPageNumber(
    for testCase: DiscoveryCapRoleCase,
    variables: [String: Any]
) -> Int {
    guard let cursor = variables[testCase.cursorVariable] as? String,
          let rawPage = cursor.split(separator: "-").last,
          let page = Int(rawPage)
    else {
        return 0
    }
    return page + 1
}

private func paginatedDiscoveryResponse(
    for testCase: DiscoveryCapRoleCase,
    page: Int
) -> String {
    let start = page * testCase.pageSize
    let end = min(start + testCase.pageSize, 1_000)
    let nodes = (start..<end).map { index in
        discoveryNodeJSON(
            id: "\(testCase.idPrefix)-\(index)",
            number: index + 1,
            kind: testCase.itemKind,
            state: "CLOSED",
            updatedAt: "2026-12-07T11:00:00Z"
        )
    }
    let hasNextPage = page + 1 < testCase.pageCount
    let connection = discoveryConnectionJSON(
        nodes: nodes,
        issueCount: 1_000,
        hasNextPage: hasNextPage,
        endCursor: hasNextPage ? "cap-page-\(page)" : nil
    )

    switch testCase {
    case .assigned:
        return discoveryEnvelopeJSON(
            assigned: connection,
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
    case .authored:
        return discoveryEnvelopeJSON(
            assigned: emptyDiscoveryConnectionJSON,
            authoredPRs: connection,
            reviewRequested: emptyDiscoveryConnectionJSON
        )
    case .reviewRequested:
        return discoveryEnvelopeJSON(
            assigned: emptyDiscoveryConnectionJSON,
            authoredPRs: emptyDiscoveryConnectionJSON,
            reviewRequested: connection
        )
    }
}

private let emptyDiscoveryConnectionJSON = discoveryConnectionJSON(nodes: [])

private func discoveryEnvelopeJSON(
    assigned: String,
    authoredPRs: String,
    reviewRequested: String
) -> String {
    """
    {
      "data": {
        "assigned": \(assigned),
        "authoredPRs": \(authoredPRs),
        "reviewRequested": \(reviewRequested)
      }
    }
    """
}

private func discoveryConnectionJSON(
    nodes: [String],
    issueCount: Int? = nil,
    hasNextPage: Bool = false,
    endCursor: String? = nil
) -> String {
    let cursorJSON = endCursor.map { "\"\($0)\"" } ?? "null"
    return """
    {
      "issueCount": \(issueCount ?? nodes.count),
      "pageInfo": {
        "hasNextPage": \(hasNextPage),
        "endCursor": \(cursorJSON)
      },
      "nodes": [\(nodes.joined(separator: ","))]
    }
    """
}

private func discoveryNodeJSON(
    id: String,
    number: Int,
    kind: WorkItemKind,
    state: String,
    updatedAt: String
) -> String {
    let typename: String
    let path: String
    switch kind {
    case .issue:
        typename = "Issue"
        path = "issues"
    case .pullRequest:
        typename = "PullRequest"
        path = "pull"
    case .idea:
        typename = "Issue"
        path = "issues"
    }
    return """
    {
      "__typename": "\(typename)",
      "id": "\(id)",
      "state": "\(state)",
      "number": \(number),
      "title": "Item \(number)",
      "url": "https://github.com/acme/app/\(path)/\(number)",
      "createdAt": "2026-12-06T12:00:00Z",
      "updatedAt": "\(updatedAt)",
      "repository": {
        "nameWithOwner": "acme/app",
        "owner": {"__typename": "Organization", "login": "acme"}
      }
    }
    """
}

private func failedHydrationResponse(
    count: Int,
    failureCase: HydrationFailureCase
) -> String {
    let nodes = Array(repeating: "null", count: count).joined(separator: ",")
    switch failureCase {
    case .missingNodes:
        return #"{"data":{"nodes":[\#(nodes)]}}"#
    case .partialNotFound:
        return """
        {
          "data": {"nodes": [\(nodes)]},
          "errors": [{
            "type": "NOT_FOUND",
            "path": ["nodes", 0],
            "message": "Could not resolve to a node with the global id."
          }]
        }
        """
    }
}

private func incompleteHydrationResponse(
    for testCase: IncompleteHydrationCase
) -> String {
    let commentNodes = (0..<10).map(hydrationBotCommentJSON)
    let comments: String
    let reviews: String
    switch testCase {
    case .olderComments:
        comments = hydrationConnectionJSON(
            nodes: commentNodes,
            hasPreviousPage: true
        )
        reviews = hydrationConnectionJSON(nodes: [])
    case .olderReviews:
        comments = hydrationConnectionJSON(nodes: [])
        reviews = hydrationConnectionJSON(
            nodes: [],
            hasPreviousPage: true
        )
    case .olderInlineComments:
        comments = hydrationConnectionJSON(nodes: [])
        reviews = hydrationConnectionJSON(
            nodes: [
                hydrationReviewJSON(
                    comments: hydrationConnectionJSON(
                        nodes: [],
                        hasPreviousPage: true
                    )
                )
            ]
        )
    case .missingPageInfo:
        comments = """
        {"nodes": []}
        """
        reviews = hydrationConnectionJSON(nodes: [])
    }
    return """
    {
      "data": {
        "nodes": [{
          "__typename": "PullRequest",
          "id": "partial-pr",
          "comments": \(comments),
          "reviews": \(reviews)
        }]
      }
    }
    """
}

private func hydrationConnectionJSON(
    nodes: [String],
    hasPreviousPage: Bool = false
) -> String {
    """
    {
      "pageInfo": {"hasPreviousPage": \(hasPreviousPage)},
      "nodes": [\(nodes.joined(separator: ","))]
    }
    """
}

private func hydrationBotCommentJSON(_ index: Int) -> String {
    """
    {
      "id": "bot-comment-\(index)",
      "url": "https://github.com/acme/app/pull/202#issuecomment-\(index)",
      "createdAt": "2026-12-07T11:\(String(format: "%02d", index)):00Z",
      "bodyText": "Automated update \(index)",
      "isMinimized": false,
      "viewerDidAuthor": false,
      "author": {"__typename": "Bot", "login": "github-actions"}
    }
    """
}

private func hydrationReviewJSON(comments: String) -> String {
    """
    {
      "id": "review-1",
      "url": "https://github.com/acme/app/pull/202#pullrequestreview-1",
      "state": "COMMENTED",
      "createdAt": "2026-12-07T11:00:00Z",
      "submittedAt": "2026-12-07T11:00:00Z",
      "bodyText": "Automated review",
      "isMinimized": false,
      "viewerDidAuthor": false,
      "author": {"__typename": "User", "login": "alice"},
      "comments": \(comments)
    }
    """
}

private let singleIssuePhase1Response = """
{
  "data": {
    "assigned": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": [{
        "__typename": "Issue",
        "id": "issue-acme",
        "state": "OPEN",
        "number": 101,
        "title": "Keep menu-bar state isolated",
        "url": "https://github.com/acme/app/issues/101",
        "createdAt": "2026-12-06T12:00:00Z",
        "updatedAt": "2026-12-07T12:00:00Z",
        "repository": {
          "nameWithOwner": "acme/app",
          "owner": {"__typename": "Organization", "login": "acme"}
        },
        "labels": {"nodes": [{"name": "urgent"}]},
        "issueType": {"name": "Bug"},
        "parent": null
      }]
    },
    "authoredPRs": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": []
    },
    "reviewRequested": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": []
    }
  }
}
"""

private let phase1Response = """
{
  "data": {
    "assigned": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": [{
        "__typename": "Issue",
        "id": "issue-acme",
        "state": "OPEN",
        "number": 101,
        "title": "Keep menu-bar state isolated",
        "url": "https://github.com/acme/app/issues/101",
        "createdAt": "2026-12-06T12:00:00Z",
        "updatedAt": "2026-12-07T12:00:00.000Z",
        "repository": {
          "nameWithOwner": "acme/app",
          "owner": {"__typename": "Organization", "login": "acme"}
        },
        "labels": {"nodes": [{"name": "urgent"}, {"name": "triage"}]},
        "issueType": {"name": "Bug"},
        "parent": {
          "id": "feature-10",
          "number": 10,
          "title": "GitHub menu-bar access",
          "url": "https://github.com/acme/app/issues/10",
          "repository": {"nameWithOwner": "acme/app"}
        }
      }]
    },
    "authoredPRs": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": [{
        "__typename": "PullRequest",
        "id": "pr-acme",
        "state": "OPEN",
        "isDraft": false,
        "number": 202,
        "title": "Add global filter cache",
        "url": "https://github.com/acme/app/pull/202",
        "createdAt": "2026-12-06T10:00:00Z",
        "updatedAt": "2026-12-07T11:00:00Z",
        "repository": {
          "nameWithOwner": "acme/app",
          "owner": {"__typename": "Organization", "login": "acme"}
        },
        "labels": {"nodes": []}
      }]
    },
    "reviewRequested": {
      "pageInfo": {"hasNextPage": false, "endCursor": null},
      "nodes": [{
        "__typename": "PullRequest",
        "id": "pr-acme",
        "state": "OPEN",
        "isDraft": false,
        "number": 202,
        "title": "Add global filter cache",
        "url": "https://github.com/acme/app/pull/202",
        "createdAt": "2026-12-06T10:00:00Z",
        "updatedAt": "2026-12-07T11:00:00Z",
        "repository": {
          "nameWithOwner": "acme/app",
          "owner": {"__typename": "Organization", "login": "acme"}
        },
        "labels": {"nodes": []}
      }]
    }
  }
}
"""

private let phase2HydrationResponse = """
{
  "data": {
    "nodes": [
      {
        "__typename": "Issue",
        "id": "issue-acme",
        "comments": {
          "pageInfo": {"hasPreviousPage": false},
          "nodes": [
            {
              "id": "ic-bot",
              "url": "https://github.com/acme/app/issues/101#issuecomment-502",
              "bodyText": "Automated stale bot",
              "createdAt": "2026-12-07T12:10:00Z",
              "updatedAt": "2026-12-07T12:10:00Z",
              "isMinimized": false,
              "viewerDidAuthor": false,
              "author": {"__typename": "Bot", "login": "github-actions"}
            },
            {
              "id": "ic-human",
              "url": "https://github.com/acme/app/issues/101#issuecomment-501",
              "bodyText": "Can you verify macOS 26 dark mode?",
              "createdAt": "2026-12-07T12:05:00Z",
              "updatedAt": "2026-12-07T12:05:00Z",
              "isMinimized": false,
              "viewerDidAuthor": false,
              "author": {"__typename": "User", "login": "bob"}
            }
          ]
        }
      },
      {
        "__typename": "PullRequest",
        "id": "pr-acme",
        "comments": {
          "pageInfo": {"hasPreviousPage": false},
          "nodes": []
        },
        "reviews": {
          "pageInfo": {"hasPreviousPage": false},
          "nodes": [
            {
              "id": "rev-1",
              "url": "https://github.com/acme/app/pull/202#pullrequestreview-10",
              "bodyText": "",
              "state": "COMMENTED",
              "submittedAt": "2026-12-07T11:30:00Z",
              "viewerDidAuthor": false,
              "author": {"__typename": "User", "login": "alice"},
              "comments": {
                "pageInfo": {"hasPreviousPage": false},
                "nodes": [
                  {
                    "id": "rc-9901",
                    "url": "https://github.com/acme/app/pull/202#discussion_r9901",
                    "bodyText": "Consider using SQLITE_OPEN_FULLMUTEX here.",
                    "createdAt": "2026-12-07T11:30:00Z",
                    "updatedAt": "2026-12-07T11:30:00Z",
                    "isMinimized": false,
                    "viewerDidAuthor": false,
                    "author": {"__typename": "User", "login": "alice"}
                  }
                ]
              }
            }
          ]
        }
      }
    ]
  }
}
"""
