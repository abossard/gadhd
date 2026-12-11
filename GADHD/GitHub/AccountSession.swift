import Foundation

@MainActor
protocol AccountSessionManaging: AnyObject {
    func connectFromGitHubCLI() async throws -> AuthenticatedAccount
    func reconnectFromGitHubCLI(
        expectedAccountID: String,
        expectedLogin: String
    ) async throws -> AuthenticatedAccount
    func credential(accountID: String) throws -> GitHubCredential
    func deleteCredential(accountID: String) throws
}

@MainActor
final class AccountSession: AccountSessionManaging {
    private let credentialStore: any CredentialStoring
    private let githubClient: any GitHubClientProtocol
    private let cliAccount: any GitHubCLIProviding

    init(
        credentialStore: any CredentialStoring,
        githubClient: any GitHubClientProtocol,
        cliAccount: any GitHubCLIProviding
    ) {
        self.credentialStore = credentialStore
        self.githubClient = githubClient
        self.cliAccount = cliAccount
    }

    func connectFromGitHubCLI() async throws -> AuthenticatedAccount {
        let connected = try await authenticateFromCLI()
        try credentialStore.save(connected.credential, accountID: connected.account.id)
        return connected
    }

    func reconnectFromGitHubCLI(
        expectedAccountID: String,
        expectedLogin: String
    ) async throws -> AuthenticatedAccount {
        let connected = try await authenticateFromCLI()
        guard connected.account.id == expectedAccountID else {
            throw GitHubServiceError.accountChanged(
                expectedLogin,
                connected.account.login
            )
        }
        try credentialStore.save(connected.credential, accountID: connected.account.id)
        return connected
    }

    private func authenticateFromCLI() async throws -> AuthenticatedAccount {
        let token = try await cliAccount.activeToken()
        let account = try await githubClient.viewer(accessToken: token)
        let credential = GitHubCredential(
            accessToken: token,
            source: .githubCLI,
            importedAt: Date()
        )
        return AuthenticatedAccount(account: account, credential: credential)
    }

    func credential(accountID: String) throws -> GitHubCredential {
        guard let credential = try credentialStore.load(accountID: accountID) else {
            throw GitHubServiceError.authenticationRequired
        }
        return credential
    }

    func deleteCredential(accountID: String) throws {
        try credentialStore.delete(accountID: accountID)
    }
}

