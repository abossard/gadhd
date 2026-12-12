import Foundation
@testable import GADHD

actor StubHTTPTransport: HTTPTransporting {
    struct RequestSnapshot: Sendable {
        let url: URL
        let method: String?
        let headers: [String: String]
        let body: String
    }

    private var responses: [HTTPResponse]
    private var router: (@Sendable (URLRequest) -> HTTPResponse)?
    private(set) var requests: [RequestSnapshot] = []

    init(responses: [HTTPResponse]) {
        self.responses = responses
    }

    init(router: @escaping @Sendable (URLRequest) -> HTTPResponse) {
        self.responses = []
        self.router = router
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(
            RequestSnapshot(
                url: request.url!,
                method: request.httpMethod,
                headers: request.allHTTPHeaderFields ?? [:],
                body: String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            )
        )

        if let router {
            return router(request)
        }
        guard !responses.isEmpty else {
            throw HTTPTransportError.invalidResponse
        }
        return responses.removeFirst()
    }

    func recordedRequests() -> [RequestSnapshot] {
        requests
    }
}

actor StubGitHubCLI: GitHubCLIProviding {
    private let token: String
    private(set) var callCount = 0

    init(token: String = "cli-token") {
        self.token = token
    }

    func activeToken() async throws -> String {
        callCount += 1
        return token
    }

    func numberOfCalls() -> Int {
        callCount
    }
}

actor DelayedGitHubClient: GitHubClientProtocol {
    private let account: GitHubAccount
    private let items: [RemoteWorkItem]
    private let delayNanoseconds: UInt64

    init(
        account: GitHubAccount = GitHubAccount(
            id: "account-1",
            login: "dev",
            organizations: ["Acme"]
        ),
        items: [RemoteWorkItem],
        delayNanoseconds: UInt64 = 20_000_000
    ) {
        self.account = account
        self.items = items
        self.delayNanoseconds = delayNanoseconds
    }

    func viewer(accessToken: String) async throws -> GitHubAccount {
        account
    }

    func syncWorkItems(
        accessToken: String,
        state: AssignedItemState,
        knownHydratedAtByID: [String: Date]
    ) async throws -> RemoteSyncBatch {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return RemoteSyncBatch(items: items.filter { state.allows($0.remoteState) })
    }
}

actor AuthenticationRetryGitHubClient: GitHubClientProtocol {
    private let account = GitHubAccount(
        id: "account-1",
        login: "dev",
        organizations: ["Acme"]
    )
    private let items: [RemoteWorkItem]
    private(set) var readCount = 0

    init(items: [RemoteWorkItem]) {
        self.items = items
    }

    func viewer(accessToken: String) async throws -> GitHubAccount {
        account
    }

    func syncWorkItems(
        accessToken: String,
        state: AssignedItemState,
        knownHydratedAtByID: [String: Date]
    ) async throws -> RemoteSyncBatch {
        readCount += 1
        if readCount == 1 {
            throw GitHubServiceError.authenticationRequired
        }
        return RemoteSyncBatch(items: items.filter { state.allows($0.remoteState) })
    }

    func numberOfReads() -> Int {
        readCount
    }
}

@MainActor
final class StubAzureDevOpsSession: AzureDevOpsSessionManaging {
    private var localOrgs: [String: String]
    private var itemsByOrg: [String: [RemoteWorkItem]]
    private var errorByOrg: [String: Error]
    private var connectError: Error?
    private(set) var syncCalls: [String] = []

    init(
        localOrgs: [String: String] = [:],
        itemsByOrg: [String: [RemoteWorkItem]] = [:],
        errorByOrg: [String: Error] = [:],
        connectError: Error? = nil
    ) {
        self.localOrgs = localOrgs
        self.itemsByOrg = itemsByOrg
        self.errorByOrg = errorByOrg
        self.connectError = connectError
    }

    func discoverLocalOrgTenants() async -> [String: String] {
        localOrgs
    }

    func connectOrganization(
        _ organization: String,
        explicitTenantID: String?,
        includeTeamReviews: Bool
    ) async throws -> AzureDevOpsOrgConfig {
        if let connectError { throw connectError }
        let normalized = AzureDevOpsOrgConfig.normalizeOrganization(organization)
        return AzureDevOpsOrgConfig(
            organization: normalized,
            tenantID: explicitTenantID ?? "22222222-3333-4444-5555-666666666666",
            includeTeamReviews: includeTeamReviews,
            userID: "ado-user-1",
            displayName: "Dev User",
            uniqueName: "dev@example.com"
        )
    }

    func syncPullRequests(
        orgConfig: AzureDevOpsOrgConfig,
        state: AssignedItemState
    ) async throws -> (updatedConfig: AzureDevOpsOrgConfig, batch: RemoteSyncBatch) {
        syncCalls.append(orgConfig.organization)
        if let err = errorByOrg[orgConfig.organization.lowercased()] {
            throw err
        }
        let items = (itemsByOrg[orgConfig.organization.lowercased()] ?? [])
            .filter { state.allows($0.remoteState) }
        return (orgConfig, RemoteSyncBatch(items: items, isCompleteSnapshot: true))
    }
}

final class MemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var credential: GitHubCredential?
    private var saves = 0
    private var deletes = 0

    init(credential: GitHubCredential? = nil) {
        self.credential = credential
    }

    func load(accountID: String) throws -> GitHubCredential? {
        lock.withLock { credential }
    }

    func save(_ credential: GitHubCredential, accountID: String) throws {
        lock.withLock {
            self.credential = credential
            saves += 1
        }
    }

    func delete(accountID: String) throws {
        lock.withLock {
            credential = nil
            deletes += 1
        }
    }

    func numberOfSaves() -> Int {
        lock.withLock { saves }
    }

    func numberOfDeletes() -> Int {
        lock.withLock { deletes }
    }
}

@MainActor
final class MemoryManifestStore: AppManifestStoring {
    private var storedManifest: AppManifest?
    private(set) var saveCount = 0

    init(manifest: AppManifest) {
        self.storedManifest = manifest
    }

    func load() throws -> AppManifest? {
        storedManifest
    }

    func save(_ manifest: AppManifest) throws {
        saveCount += 1
        storedManifest = manifest
    }

    func reset(_ manifest: AppManifest) throws {
        storedManifest = manifest
    }

    func currentManifest() -> AppManifest? {
        storedManifest
    }
}

@MainActor
final class UnreadableManifestStore: AppManifestStoring {
    private(set) var saveCount = 0
    private(set) var resetCount = 0

    func load() throws -> AppManifest? {
        throw AppStateError.stateReadFailed("Broken JSON.")
    }

    func save(_ manifest: AppManifest) throws {
        saveCount += 1
    }

    func reset(_ manifest: AppManifest) throws {
        resetCount += 1
    }
}

@MainActor
final class StubAccountSession: AccountSessionManaging {
    private let account: GitHubAccount
    private let credential: GitHubCredential
    private(set) var deletedAccountIDs: [String] = []
    private(set) var connectCount = 0
    private(set) var reconnectCount = 0

    init(
        account: GitHubAccount = GitHubAccount(
            id: "account-1",
            login: "dev",
            organizations: ["Acme"]
        ),
        credential: GitHubCredential = GitHubCredential(
            accessToken: "cli-token",
            source: .githubCLI,
            importedAt: Date()
        )
    ) {
        self.account = account
        self.credential = credential
    }

    func connectFromGitHubCLI() async throws -> AuthenticatedAccount {
        connectCount += 1
        return AuthenticatedAccount(account: account, credential: credential)
    }

    func reconnectFromGitHubCLI(
        expectedAccountID: String,
        expectedLogin: String
    ) async throws -> AuthenticatedAccount {
        reconnectCount += 1
        guard account.id == expectedAccountID else {
            throw GitHubServiceError.accountChanged(
                expectedLogin,
                account.login
            )
        }
        return AuthenticatedAccount(account: account, credential: credential)
    }

    func credential(accountID: String) throws -> GitHubCredential {
        credential
    }

    func deleteCredential(accountID: String) throws {
        deletedAccountIDs.append(accountID)
    }
}

func makeMemoryGraphStore() throws -> SQLiteGraphStore {
    try SQLiteGraphStore(path: ":memory:")
}

func httpResponse(
    json: String,
    statusCode: Int = 200,
    headers: [String: String] = ["Content-Type": "application/json; charset=utf-8"]
) -> HTTPResponse {
    HTTPResponse(
        statusCode: statusCode,
        headers: headers,
        data: Data(json.utf8)
    )
}

func testAccount() -> GitHubAccount {
    GitHubAccount(
        id: "account-1",
        login: "dev",
        organizations: ["Acme", "beta-org"]
    )
}

func testRemoteItem(
    id: String = "gh:issue-1",
    source: WorkSource = .github,
    kind: WorkItemKind = .issue,
    owner: String = "acme",
    repoName: String = "repo",
    ownerKind: RepositoryOwnerKind = .organization,
    state: WorkItemState = .open,
    number: Int = 1,
    title: String = "Build the thin slice",
    roles: [ParticipationRole] = [.assigned],
    labels: [String] = ["bug"],
    issueType: String? = "Bug",
    updatedAt: Date = Date(timeIntervalSince1970: 1_780_000_000),
    latestActivity: RemoteActivity? = nil
) -> RemoteWorkItem {
    let url = source == .azureDevOps
        ? URL(string: "https://dev.azure.com/\(owner)/Proj/_git/\(repoName)/pullrequest/\(number)")!
        : URL(string: "https://github.com/\(owner)/\(repoName)/\(kind == .pullRequest ? "pull" : "issues")/\(number)")!

    return RemoteWorkItem(
        canonicalID: id,
        source: source,
        kind: kind,
        remoteState: state,
        number: number,
        title: title,
        url: url,
        repository: "\(owner)/\(repoName)",
        organization: owner,
        project: source == .azureDevOps ? "Proj" : nil,
        repositoryOwnerKind: ownerKind,
        roles: roles,
        reviewStatus: nil,
        labels: labels,
        people: [],
        issueType: issueType,
        parent: kind == .issue ? ParentIssueReference(
            id: "parent-\(id)",
            number: 10,
            title: "Menu-bar access",
            url: URL(string: "https://github.com/\(owner)/\(repoName)/issues/10")!,
            repository: "\(owner)/\(repoName)"
        ) : nil,
        remoteUpdatedAt: updatedAt,
        createdAt: updatedAt.addingTimeInterval(-3600),
        headerFingerprint: nil,
        activities: latestActivity.map { [$0] } ?? []
    )
}

func testWorkTask(
    id: String = "gh:issue-1",
    source: WorkSource = .github,
    kind: WorkItemKind = .issue,
    owner: String = "acme",
    repoName: String = "repo",
    ownerKind: RepositoryOwnerKind = .organization,
    state: WorkItemState = .open,
    number: Int = 1,
    title: String = "Build the thin slice",
    roles: [ParticipationRole] = [.assigned],
    labels: [String] = ["bug"],
    issueType: String? = "Bug",
    updatedAt: Date = Date(timeIntervalSince1970: 1_780_000_000),
    latestActivity: RemoteActivity? = nil
) -> WorkTask {
    AutodoStateMachine.seedRemoteTask(
        from: testRemoteItem(
            id: id,
            source: source,
            kind: kind,
            owner: owner,
            repoName: repoName,
            ownerKind: ownerKind,
            state: state,
            number: number,
            title: title,
            roles: roles,
            labels: labels,
            issueType: issueType,
            updatedAt: updatedAt,
            latestActivity: latestActivity
        ),
        isInitialBaseline: true,
        at: updatedAt
    ).task
}
