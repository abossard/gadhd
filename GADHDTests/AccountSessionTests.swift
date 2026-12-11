import Foundation
import Testing
@testable import GADHD

@Suite("GitHub CLI account session")
@MainActor
struct AccountSessionTests {
    @Test
    func importsTheActiveCLIAccountAndStoresItsToken() async throws {
        let credentialStore = MemoryCredentialStore()
        let cliAccount = StubGitHubCLI(token: "active-cli-token")
        let account = testAccount()
        let session = AccountSession(
            credentialStore: credentialStore,
            githubClient: DelayedGitHubClient(account: account, items: []),
            cliAccount: cliAccount
        )

        let connected = try await session.connectFromGitHubCLI()

        #expect(connected.account == account)
        #expect(try credentialStore.load(accountID: account.id)?.accessToken == "active-cli-token")
        #expect(await cliAccount.numberOfCalls() == 1)
        #expect(credentialStore.numberOfSaves() == 1)
    }

    @Test
    func rejectsReconnectWhenGitHubCLISwitchesAccount() async throws {
        let credentialStore = MemoryCredentialStore()
        let actualAccount = GitHubAccount(
            id: "account-2",
            login: "other",
            organizations: []
        )
        let session = AccountSession(
            credentialStore: credentialStore,
            githubClient: DelayedGitHubClient(account: actualAccount, items: []),
            cliAccount: StubGitHubCLI()
        )

        do {
            _ = try await session.reconnectFromGitHubCLI(
                expectedAccountID: "account-1",
                expectedLogin: "dev"
            )
            Issue.record("Expected reconnect to reject a different GitHub CLI account.")
        } catch let error as GitHubServiceError {
            #expect(error == .accountChanged("dev", "other"))
        }

        #expect(try credentialStore.load(accountID: actualAccount.id) == nil)
        // Must verify account identity BEFORE touching Keychain (zero save-then-delete leak!)
        #expect(credentialStore.numberOfSaves() == 0)
        #expect(credentialStore.numberOfDeletes() == 0)
    }
}

