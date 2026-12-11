import Foundation
import Testing
@testable import GADHD

@Suite("Azure DevOps client & CLI helpers")
struct AzureDevOpsTests {
    @Test
    func parsesAzReposOrgTenantsFromGitConfig() {
        let sample = """
        [credential "azrepos:org/example-org"]
            azureAuthority = https://login.microsoftonline.com/22222222-3333-4444-5555-666666666666
            username = dev@example.com
        [credential "azrepos:org/northwind-eng"]
            azureAuthority = https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555
        [user]
            name = Dev
        """

        let map = AzureCLIAccount.parseGitConfigOrgTenants(sample)
        #expect(map["example-org"] == "22222222-3333-4444-5555-666666666666")
        #expect(map["northwind-eng"] == "11111111-2222-3333-4444-555555555555")
        #expect(map.count == 2)
    }

    @Test(arguments: [
        #"{"accessToken":"tok","expires_on":1890000000,"tenant":"t1"}"#,
        #"{"accessToken":"tok","expires_on":"1890000000","tenant":"t1"}"#
    ])
    func decodesBothNumericAndStringExpiresOnFromAzureCLI(_ rawJSON: String) throws {
        let token = try AzureCLIAccount.decodeRawTokenOutput(Data(rawJSON.utf8), fallbackTenantID: nil)
        #expect(token.accessToken == "tok")
        #expect(Int(token.expiresAt.timeIntervalSince1970) == 1_890_000_000)
        #expect(token.tenantID == "t1")
    }

    @Test(arguments: ADODateCase.allCases)
    func parsesSevenDigitAndStandardISO8601Dates(_ testCase: ADODateCase) {
        let parsed = AzureDevOpsClient.parseADODate(testCase.raw)
        #expect(parsed != nil)
    }

    @Test(arguments: ADOOrgNormalizeCase.allCases)
    func normalizesOrganizationNamesAndURLs(_ testCase: ADOOrgNormalizeCase) {
        #expect(AzureDevOpsOrgConfig.normalizeOrganization(testCase.input) == testCase.expected)
    }

    @Test(arguments: ADOErrorStatusCase.allCases)
    func rejectsHTTP203HTMLAndAnonymousIdentityResponses(_ testCase: ADOErrorStatusCase) async {
        let transport = StubHTTPTransport(responses: [testCase.response])
        let client = AzureDevOpsClient(transport: transport)

        do {
            _ = try await client.connectionIdentity(organization: "example-org", accessToken: "token")
            Issue.record("Expected authentication failure for \(testCase).")
        } catch let error as AzureDevOpsError {
            #expect(error == testCase.expectedError)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func mergesCreatorAndReviewerPRsIgnoresIsFlaggedAndBuildsDirectCommentDeepLinks() async throws {
        let myID = "aaaa1111-bbbb-2222-cccc-333333333333"
        let peerID = "dddd4444-eeee-5555-ffff-666666666666"
        let identity = AzureDevOpsIdentity(id: myID, displayName: "Me", uniqueName: "me@example.com")
        let orgConfig = AzureDevOpsOrgConfig(
            organization: "example-org",
            tenantID: "22222222-3333-4444-5555-666666666666",
            includeTeamReviews: false,
            userID: myID,
            displayName: "Me",
            uniqueName: "me@example.com"
        )

        let transport = StubHTTPTransport { request in
            let url = request.url!.absoluteString
            if url.contains("searchCriteria.creatorId=") {
                return httpResponse(json: """
                {
                  "value": [{
                    "pullRequestId": 1001,
                    "title": "Fix health model sync",
                    "status": "active",
                    "isDraft": false,
                    "creationDate": "2026-12-08T10:15:30.1234567Z",
                    "createdBy": {"id": "\(myID)", "displayName": "Me"},
                    "repository": {
                      "id": "repo-guid-1",
                      "name": "OneService",
                      "project": {"id": "proj-1", "name": "One"}
                    },
                    "reviewers": [
                      {"id": "\(myID)", "displayName": "Me", "vote": 0, "isRequired": false}
                    ]
                  }]
                }
                """)
            }
            if url.contains("searchCriteria.reviewerId=") {
                // Note: isFlagged omitted on PR 1002 (normal ADO behavior!); PR 1003 has hasDeclined=true and MUST be excluded!
                return httpResponse(json: """
                {
                  "value": [
                    {
                      "pullRequestId": 1001,
                      "title": "Fix health model sync",
                      "status": "active",
                      "isDraft": false,
                      "creationDate": "2026-12-08T10:15:30.1234567Z",
                      "createdBy": {"id": "\(myID)", "displayName": "Me"},
                      "repository": {
                        "id": "repo-guid-1",
                        "name": "OneService",
                        "project": {"id": "proj-1", "name": "One"}
                      },
                      "reviewers": [
                        {"id": "\(myID)", "displayName": "Me", "vote": 0, "isRequired": false}
                      ]
                    },
                    {
                      "pullRequestId": 1002,
                      "title": "Add telemetry exporter",
                      "status": "active",
                      "isDraft": false,
                      "creationDate": "2026-12-09T08:00:00.7654321Z",
                      "createdBy": {"id": "\(peerID)", "displayName": "Peer"},
                      "repository": {
                        "id": "repo-guid-2",
                        "name": "Core Platform",
                        "project": {"id": "proj-1", "name": "One"}
                      },
                      "reviewers": [
                        {"id": "\(myID)", "displayName": "Me", "vote": 0, "isRequired": true, "hasDeclined": false}
                      ]
                    },
                    {
                      "pullRequestId": 1003,
                      "title": "Declined PR",
                      "status": "active",
                      "isDraft": false,
                      "creationDate": "2026-12-09T08:00:00Z",
                      "createdBy": {"id": "\(peerID)", "displayName": "Peer"},
                      "repository": {
                        "id": "repo-guid-2",
                        "name": "Core Platform",
                        "project": {"id": "proj-1", "name": "One"}
                      },
                      "reviewers": [
                        {"id": "\(myID)", "displayName": "Me", "vote": 0, "hasDeclined": true}
                      ]
                    }
                  ]
                }
                """)
            }
            if url.contains("/pullRequests/1001/threads") {
                return httpResponse(json: """
                {
                  "value": [
                    {
                      "id": 50,
                      "publishedDate": "2026-12-09T11:00:00Z",
                      "lastUpdatedDate": "2026-12-09T11:00:00Z",
                      "isDeleted": false,
                      "threadContext": {"filePath": "/src/Sync.cs"},
                      "comments": [
                        {
                          "id": 1,
                          "content": "System vote changed",
                          "commentType": "system",
                          "publishedDate": "2026-12-09T11:05:00Z",
                          "isDeleted": false,
                          "author": {"id": "\(peerID)", "displayName": "PR Assistant"}
                        },
                        {
                          "id": 2,
                          "content": "Can we handle 429 retry-after here?",
                          "commentType": "text",
                          "publishedDate": "2026-12-09T11:02:00.5000000Z",
                          "isDeleted": false,
                          "author": {"id": "\(peerID)", "displayName": "Peer Dev"}
                        }
                      ]
                    }
                  ]
                }
                """)
            }
            if url.contains("/pullRequests/1002/threads") {
                return httpResponse(json: """
                {
                  "value": [
                    {
                      "id": 77,
                      "publishedDate": "2026-12-09T12:00:00Z",
                      "lastUpdatedDate": "2026-12-09T12:00:00Z",
                      "isDeleted": false,
                      "comments": [
                        {
                          "id": 3,
                          "content": "Ready for your review!",
                          "commentType": "text",
                          "publishedDate": "2026-12-09T12:01:00Z",
                          "isDeleted": false,
                          "author": {"id": "\(peerID)", "displayName": "Peer Dev"}
                        }
                      ]
                    }
                  ]
                }
                """)
            }
            return httpResponse(json: #"{"value":[]}"#)
        }

        let client = AzureDevOpsClient(transport: transport)
        let batch = try await client.syncPullRequests(
            orgConfig: orgConfig,
            userIdentity: identity,
            accessToken: "ado-token",
            state: .open
        )
        let items = batch.items
        #expect(batch.isCompleteSnapshot == true)

        // PR 1003 excluded because hasDeclined == true; PR 1001 merged both roles; PR 1002 included without isFlagged
        #expect(items.count == 2)

        let pr1001 = try #require(items.first { $0.number == 1001 })
        #expect(pr1001.roles.contains(.authored))
        #expect(pr1001.roles.contains(.reviewer))
        #expect(pr1001.activities.last?.actorLogin == "Peer Dev")
        // File comment deep link!
        let url1001 = try #require(pr1001.activities.last?.deepLinkURL.absoluteString)
        #expect(url1001.contains("_a=files"))
        #expect(url1001.contains("discussionId=50"))
        #expect(url1001.contains("path=%2Fsrc%2FSync.cs"))

        let pr1002 = try #require(items.first { $0.number == 1002 })
        #expect(pr1002.roles == [.reviewer])
        #expect(pr1002.reviewStatus?.isRequired == true)
        // Overview comment deep link (with space-encoded repo name)!
        let url1002 = try #require(pr1002.activities.last?.deepLinkURL.absoluteString)
        #expect(url1002.contains("Core%20Platform"))
        #expect(url1002.contains("_a=overview"))
        #expect(url1002.contains("discussionId=77"))
        #expect(url1002.contains("commentId=3"))
    }
}

enum ADODateCase: CaseIterable, Sendable {
    case sevenDigits
    case threeDigits
    case noFraction

    var raw: String {
        switch self {
        case .sevenDigits: return "2026-12-09T14:22:11.1234567Z"
        case .threeDigits: return "2026-12-09T14:22:11.123Z"
        case .noFraction: return "2026-12-09T14:22:11Z"
        }
    }
}

enum ADOOrgNormalizeCase: CaseIterable, Sendable {
    case plain
    case devAzureURL
    case visualStudioURL

    var input: String {
        switch self {
        case .plain: return "  example-org  "
        case .devAzureURL: return "https://dev.azure.com/example-org/One"
        case .visualStudioURL: return "https://example-org.visualstudio.com/One"
        }
    }

    var expected: String { "example-org" }
}

enum ADOErrorStatusCase: CaseIterable, Sendable {
    case http203HTML
    case anonymousIdentity
    case http401WithTenantHint

    var response: HTTPResponse {
        switch self {
        case .http203HTML:
            return HTTPResponse(
                statusCode: 203,
                headers: ["Content-Type": "text/html", "X-VSS-ResourceTenant": "22222222-3333-4444-5555-666666666666"],
                data: Data("<html>Sign in</html>".utf8)
            )
        case .anonymousIdentity:
            return httpResponse(
                json: #"{"authenticatedUser":{"id":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","providerDisplayName":"Anonymous"}}"#
            )
        case .http401WithTenantHint:
            return HTTPResponse(
                statusCode: 401,
                headers: ["X-VSS-ResourceTenant": "22222222-3333-4444-5555-666666666666"],
                data: Data()
            )
        }
    }

    var expectedError: AzureDevOpsError {
        switch self {
        case .http203HTML:
            return .authenticationRequired(tenantID: "22222222-3333-4444-5555-666666666666")
        case .anonymousIdentity:
            return .authenticationRequired(tenantID: nil)
        case .http401WithTenantHint:
            return .authenticationRequired(tenantID: "22222222-3333-4444-5555-666666666666")
        }
    }
}
