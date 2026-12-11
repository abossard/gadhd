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
                        "assigned": { "nodes": [] },
                        "authoredPRs": { "nodes": [] },
                        "reviewRequested": { "nodes": [] }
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

private let singleIssuePhase1Response = """
{
  "data": {
    "assigned": {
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
    "authoredPRs": {"nodes": []},
    "reviewRequested": {"nodes": []}
  }
}
"""

private let phase1Response = """
{
  "data": {
    "assigned": {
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
        "comments": {"nodes": []},
        "reviews": {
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
