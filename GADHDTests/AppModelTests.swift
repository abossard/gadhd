import Foundation
import Testing
@testable import GADHD

actor StubWorkspaceLauncher: WorkspaceLaunching {
    struct LaunchCall: Sendable {
        let taskID: String
        let preferCommentURL: Bool
        let bindingFolderPath: String?
    }

    private let warningToReturn: String?
    private(set) var calls: [LaunchCall] = []

    init(warningToReturn: String? = nil) {
        self.warningToReturn = warningToReturn
    }

    func launch(task: WorkTask, preferCommentURL: Bool, binding: WorkspaceBinding?) async -> String? {
        calls.append(LaunchCall(
            taskID: task.id,
            preferCommentURL: preferCommentURL,
            bindingFolderPath: binding?.workspaceFolderURL?.path
        ))
        return warningToReturn
    }

    func recordedCalls() -> [LaunchCall] {
        calls
    }
}

@Suite("Global multi-source & Autodo v2 app model")
@MainActor
struct AppModelTests {
    @Test
    func connectsGitHubADOAndMixesPersonalIdeasWithImplicitUnActAndWorkspaceLauncher() async throws {
        let account = testAccount()
        let ghItem = testRemoteItem(id: "gh:issue-1", source: .github, kind: .issue, owner: "Acme", number: 1, title: "Fix GitHub issue")
        let adoItem = testRemoteItem(
            id: "ado:example-org/OneService/pr/42",
            source: .azureDevOps,
            kind: .pullRequest,
            owner: "example-org",
            repoName: "OneService",
            number: 42,
            title: "Review telemetry PR",
            roles: [.reviewer],
            latestActivity: RemoteActivity(
                externalEventID: "ado:thread:10:comment:2",
                kind: .comment,
                actorLogin: "Peer",
                actorKind: .human,
                occurredAt: Date(timeIntervalSince1970: 1_780_000_500),
                deepLinkURL: URL(string: "https://dev.azure.com/example-org/Proj/_git/OneService/pullrequest/42?_a=overview&discussionId=10&commentId=2")!,
                preview: "Ready for review"
            )
        )

        let launcher = StubWorkspaceLauncher()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(account: account),
            githubClient: DelayedGitHubClient(items: [ghItem]),
            adoSession: StubAzureDevOpsSession(itemsByOrg: ["example-org": [adoItem]]),
            deferDelayProvider: FixedDeferDelayProvider(seconds: 3600),
            workspaceLauncher: launcher
        )

        model.connectFromGitHubCLI()
        model.connectAzureDevOpsOrganization("example-org")
        let idea = try #require(model.addLocalIdea("Write design note #arch with @sam"))
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(model.githubAccount == account)
        #expect(model.adoOrganizations.map(\.organization) == ["example-org"])
        #expect(model.visibleTasks.count == 3)

        // Save a WorkspaceBinding on the ADO PR and verify ACT launches it + implicitly UN-ACTs the idea
        model.saveWorkspaceBinding(
            WorkspaceBinding(
                scope: .item(taskID: adoItem.canonicalID),
                webpageURL: nil,
                workspaceFolderURL: URL(fileURLWithPath: "/tmp/OneService"),
                folderBookmarkData: nil,
                terminalCommand: nil,
                confirmedAt: Date()
            )
        )
        await model.flushPendingWrites()

        let t1 = Date(timeIntervalSince1970: 1_780_001_000)
        let t2 = t1.addingTimeInterval(600)
        model.act(taskID: idea.id, launchContext: true, at: t1)
        #expect(model.actingTask?.id == idea.id)

        model.act(taskID: adoItem.canonicalID, launchContext: true, at: t2)
        await model.flushPendingWrites()
        #expect(model.actingTask?.id == adoItem.canonicalID)

        let unActedIdea = try #require(model.tasks.first { $0.id == idea.id })
        #expect(unActedIdea.lifecycle == .idle)
        #expect(unActedIdea.deferUntil == nil)
        #expect(unActedIdea.sessionCount == 1)
        #expect(unActedIdea.totalWorkSeconds == 600)

        let launchCalls = await launcher.recordedCalls()
        #expect(launchCalls.last?.taskID == adoItem.canonicalID)
        #expect(launchCalls.last?.bindingFolderPath == "/tmp/OneService")
    }

    @Test
    func reportsMissingBoundFolderWarningWithoutRollingBackActingState() async throws {
        let launcher = StubWorkspaceLauncher(warningToReturn: "Bound folder not found: /nonexistent.")
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: launcher
        )

        let idea = try #require(model.addLocalIdea("Test missing path"))
        model.act(taskID: idea.id, launchContext: true)
        await model.flushPendingWrites()

        #expect(model.actingTask?.id == idea.id)
        #expect(model.actionError == "Bound folder not found: /nonexistent.")
    }

    @Test
    func defersForgetsUnforgetsAndTracksEqualDignityTouches() async throws {
        let graphStore = try makeMemoryGraphStore()
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: graphStore,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            deferDelayProvider: FixedDeferDelayProvider(seconds: 7200),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        let ideaA = try #require(model.addLocalIdea("Defer me", at: base))
        let ideaB = try #require(model.addLocalIdea("Forget me", at: base))
        model.togglePin(ideaB.id)

        // DEFER ideaA -> leaves open stream, appears in deferredTasks with exact fixed deferUntil
        model.deferTask(taskID: ideaA.id, at: base.addingTimeInterval(60))
        #expect(model.deferredTasks.map(\.id) == [ideaA.id])
        #expect(!model.visibleTasks.contains { $0.id == ideaA.id })

        // Sweep at base + 60 + 7200 wakes ideaA back to open stream
        model.sweepExpiredDefers(at: base.addingTimeInterval(7260))
        #expect(model.deferredTasks.isEmpty)
        #expect(model.visibleTasks.contains { $0.id == ideaA.id })

        // FORGET ideaB -> leaves open stream, prunes from pins, appears in forgottenTasks
        model.forgetTask(taskID: ideaB.id, at: base.addingTimeInterval(120))
        #expect(model.forgottenTasks.map(\.id) == [ideaB.id])
        #expect(!model.manifest.pinnedItemIDs.contains(ideaB.id))

        // UNFORGET restores ideaB cleanly
        model.unforgetTask(taskID: ideaB.id, at: base.addingTimeInterval(180))
        #expect(model.forgottenTasks.isEmpty)
        #expect(model.visibleTasks.contains { $0.id == ideaB.id })

        await model.flushPendingWrites()
        #expect(model.todaySummary.todayTouchCount == 3) // defer + forget + unforget
    }

    @Test
    func parsesLaunchConfigurationFlagsOverEnvironmentVariables() {
        let config = LaunchConfiguration.parse(
            arguments: [
                "GADHD",
                "--db-path", "/tmp/custom.sqlite",
                "--manifest-path", "/tmp/manifest.json",
                "--api-port", "0",
                "--disable-remote-sync",
                "--connect-github-cli"
            ],
            environment: [
                "GADHD_DB_PATH": "/tmp/env.sqlite",
                "GADHD_API_PORT": "49000"
            ]
        )

        #expect(config.databasePath == "/tmp/custom.sqlite")
        #expect(config.manifestPath == "/tmp/manifest.json")
        #expect(config.apiPortOverride == 0)
        #expect(config.disableRemoteSync == true)
        #expect(config.connectGitHubCLI == true)

        let envOnly = LaunchConfiguration.parse(
            arguments: ["GADHD"],
            environment: [
                "GADHD_DB_PATH": "/tmp/env.sqlite",
                "GADHD_API_PORT": "49123",
                "GADHD_DISABLE_REMOTE_SYNC": "1"
            ]
        )
        #expect(envOnly.databasePath == "/tmp/env.sqlite")
        #expect(envOnly.apiPortOverride == 49123)
        #expect(envOnly.disableRemoteSync == true)
    }

    @Test
    func dropsAStaleResponseAfterSignOut() async throws {
        let account = testAccount()
        let manifest = AppManifest(githubAccount: account)
        let session = StubAccountSession(account: account)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: manifest),
            graphStore: try makeMemoryGraphStore(),
            accountSession: session,
            githubClient: DelayedGitHubClient(
                items: [testRemoteItem()],
                delayNanoseconds: 80_000_000
            ),
            adoSession: StubAzureDevOpsSession()
        )

        model.refresh()
        model.signOutGitHub()
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(model.githubAccount == nil)
        #expect(model.tasks.isEmpty)
        #expect(session.deletedAccountIDs == [account.id])
    }

    @Test
    func reimportsGitHubCLIOnceAfterA401() async throws {
        let account = testAccount()
        let session = StubAccountSession(account: account)
        let client = AuthenticationRetryGitHubClient(items: [testRemoteItem()])
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: AppManifest(githubAccount: account)),
            graphStore: try makeMemoryGraphStore(),
            accountSession: session,
            githubClient: client,
            adoSession: StubAzureDevOpsSession()
        )

        model.refresh()
        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(model.visibleTasks.count == 1)
        #expect(session.reconnectCount == 1)
        #expect(await client.numberOfReads() == 2)
    }

    @Test
    func doesNotOverwriteUnreadableSavedState() async throws {
        let store = UnreadableManifestStore()
        let model = GADHDAppModel(
            manifestStore: store,
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession()
        )

        model.setOrganization("Acme")
        model.clearFilters()

        #expect(store.saveCount == 0)
        #expect(model.requiresStateReset)

        _ = await model.resetSavedState()

        #expect(store.resetCount == 1)
        #expect(!model.requiresStateReset)
        #expect(model.manifest.filters == .initial)
    }

    @Test
    func isolatesPerOrgADOFailuresAndSuppressesSecondOrgBaselineSurgeFlood() async throws {
        let org1PR = testRemoteItem(
            id: "ado:example-org/One/pr/10",
            source: .azureDevOps,
            kind: .pullRequest,
            owner: "example-org",
            number: 10,
            title: "Org 1 PR",
            roles: [.reviewer]
        )
        let org2PR = testRemoteItem(
            id: "ado:northwind/App/pr/20",
            source: .azureDevOps,
            kind: .pullRequest,
            owner: "northwind",
            number: 20,
            title: "Org 2 PR",
            roles: [.reviewer]
        )

        let manifest = AppManifest(
            adoOrganizations: [
                AzureDevOpsOrgConfig(organization: "example-org"),
                AzureDevOpsOrgConfig(organization: "broken-org")
            ]
        )
        let adoStub = StubAzureDevOpsSession(
            itemsByOrg: ["example-org": [org1PR], "northwind": [org2PR]],
            errorByOrg: ["broken-org": AzureDevOpsError.authenticationRequired(tenantID: nil)]
        )
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: manifest),
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: adoStub
        )

        model.refresh(userInitiated: true)
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(model.tasks.map(\.id) == [org1PR.canonicalID])
        #expect(model.adoOrgErrors["example-org"] == nil)
        #expect(model.adoOrgErrors["broken-org"] != nil)
        #expect(model.manifest.baselineSeededScopes.contains(AppManifest.adoBaselineScope(organizationID: "example-org")))

        model.connectAzureDevOpsOrganization("northwind")
        try await Task.sleep(nanoseconds: 120_000_000)
        let northwindTask = try #require(model.tasks.first { $0.id == org2PR.canonicalID })
        #expect(northwindTask.attention == nil)
    }

    @Test
    func keepsFocusOnlyModeEscapableAndUpdatesPresentationImmediatelyOnLocalActions() async throws {
        let graphStore = try makeMemoryGraphStore()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: graphStore,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        let idea1 = try #require(model.addLocalIdea("Task one"))
        _ = model.addLocalIdea("Task two")

        model.togglePin(idea1.id)
        model.toggleFocusOnlyMode()
        #expect(model.focusOnlyMode == true)
        model.act(taskID: idea1.id, launchContext: false)
        #expect(model.canEnterFocusOnly == true)
        model.toggleFocusOnlyMode()
        #expect(model.focusOnlyMode == false)

        model.finishWork(taskID: idea1.id)
        #expect(!model.presentation.hasPendingUpdates)
        #expect(!model.presentation.displayedItems.contains { $0.id == idea1.id })

        _ = await model.resetSavedState()
        await model.flushPendingWrites()
        #expect(try await graphStore.loadTasks().isEmpty)
    }
}

@Suite("Assigned item filters")
struct AssignedItemFilterTests {
    @Test(arguments: FilterCase.allCases)
    func appliesEveryRequestedFilterDimension(_ testCase: FilterCase) {
        let allowed = testCase.filters.allows(testWorkTask(
            id: testCase.name,
            source: .github,
            kind: .issue,
            owner: "Acme",
            roles: [.assigned],
            labels: ["urgent", "triage"],
            issueType: "Bug"
        ))

        #expect(allowed == testCase.expected)
    }
}

@Suite("Assigned item search")
@MainActor
struct AssignedItemSearchTests {
    @Test(arguments: SearchQueryCase.allCases)
    func appliesSearchToStoredTasksWithoutNetworkOrAccountChanges(_ testCase: SearchQueryCase) async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let store = try makeMemoryGraphStore()

        func storedRemote(_ item: RemoteWorkItem, people: [String]) -> AutodoTransitionOutput {
            let seeded = AutodoStateMachine.seedRemoteTask(
                from: item,
                isInitialBaseline: true,
                at: item.remoteUpdatedAt
            )
            var task = seeded.task
            task.people = people
            return AutodoTransitionOutput(
                task: task,
                sealedLines: seeded.sealedLines,
                createdLines: seeded.createdLines,
                supersededEdges: seeded.supersededEdges,
                graphEvents: seeded.graphEvents
            )
        }

        let issue = storedRemote(
            testRemoteItem(
                id: "gh:issue:acme/widgets#42",
                owner: "Acme",
                repoName: "Widgets",
                number: 42,
                title: SearchQueryCase.issueTitle,
                labels: ["urgent", "Needs Triage"],
                issueType: "Bug",
                updatedAt: base
            ),
            people: ["octocat", "Maya"]
        )
        let pullRequest = storedRemote(
            testRemoteItem(
                id: "gh:pr:acme/api#84",
                kind: .pullRequest,
                owner: "Acme",
                repoName: "API",
                state: .merged,
                number: 84,
                title: SearchQueryCase.pullRequestTitle,
                roles: [.authored],
                labels: ["release"],
                issueType: nil,
                updatedAt: base.addingTimeInterval(1)
            ),
            people: ["octocat", "bob"]
        )
        let adoPullRequest = storedRemote(
            testRemoteItem(
                id: "ado:example-org/service/pr/17",
                source: .azureDevOps,
                kind: .pullRequest,
                owner: "example-org",
                repoName: "Service",
                state: .closed,
                number: 17,
                title: SearchQueryCase.adoTitle,
                roles: [.reviewer],
                labels: ["platform"],
                issueType: nil,
                updatedAt: base.addingTimeInterval(2)
            ),
            people: ["carol"]
        )
        let idea = AutodoStateMachine.createLocalIdea(
            title: SearchQueryCase.ideaTitle,
            at: base.addingTimeInterval(3)
        )

        try await store.saveTransitions([issue, pullRequest, adoPullRequest, idea])

        let accountSession = StubAccountSession()
        let githubClient = AuthenticationRetryGitHubClient(items: [])
        let adoSession = StubAzureDevOpsSession()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(
                manifest: AppManifest(filters: AssignedItemFilters(state: .all))
            ),
            graphStore: store,
            accountSession: accountSession,
            githubClient: githubClient,
            adoSession: adoSession
        )

        await model.loadGraphState()
        model.searchQuery = testCase.query

        #expect(Set(model.visibleTasks.map(\.title)) == testCase.expectedTitles)
        #expect(model.githubAccount == nil)
        #expect(model.adoOrganizations.isEmpty)
        #expect(accountSession.connectCount == 0)
        #expect(accountSession.reconnectCount == 0)
        #expect(adoSession.syncCalls.isEmpty)
        #expect(await githubClient.numberOfReads() == 0)
    }
}

@Suite("Manifest migration")
struct ManifestMigrationTests {
    @Test
    func migratesLegacyV1AndV2ManifestsToV3() throws {
        let legacyV1JSON = """
        {
          "version": 1,
          "activeProfileID": "11111111-1111-1111-1111-111111111111",
          "profiles": [{
            "id": "11111111-1111-1111-1111-111111111111",
            "name": "Work",
            "accountID": "account-1"
          }],
          "accounts": [{ "id": "account-1", "login": "dev" }],
          "preferences": { "refreshInterval": 5 }
        }
        """

        let legacyV2JSON = """
        {
          "version": 2,
          "account": { "id": "account-2", "login": "dev2", "organizations": ["Acme"] },
          "pinnedItemIDs": ["gh:issue-1"],
          "filters": { "organization": "Acme", "state": "open", "labels": [] },
          "preferences": { "refreshInterval": 15, "appearance": "dark", "textSize": "large" }
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let v1 = try decoder.decode(AppManifest.self, from: Data(legacyV1JSON.utf8))
        #expect(v1.version == AppManifest.currentVersion)
        #expect(v1.githubAccount?.login == "dev")
        #expect(v1.adoOrganizations.isEmpty)

        let v2 = try decoder.decode(AppManifest.self, from: Data(legacyV2JSON.utf8))
        #expect(v2.version == AppManifest.currentVersion)
        #expect(v2.githubAccount?.login == "dev2")
        #expect(v2.pinnedItemIDs == ["gh:issue-1"])
        #expect(v2.filters.organization == "Acme")
        #expect(v2.preferences.appearance == .dark)
        #expect(v2.preferences.textSize == .large)
    }
}

@Suite("Queue presentation & formatting")
struct QueuePresentationTests {
    @Test(arguments: TextFormattingCase.allCases)
    func formatsStringsWithoutLocaleOrShortcodeNoise(_ testCase: TextFormattingCase) {
        switch testCase {
        case .issueNumberHasNoGroupingSeparator:
            #expect(GitHubTextFormatting.issueNumber(3830) == "#3830")
        case .labelStripsEmojiShortcodes:
            #expect(GitHubTextFormatting.displayLabel("Needs: Attention :wave:") == "Needs: Attention")
        case .titleStripsMatchedBackticks:
            #expect(
                GitHubTextFormatting.plainTitle("[Module Proposal]: `pkg/core/sync-engine`")
                    == "[Module Proposal]: pkg/core/sync-engine"
            )
        case .shortRepositoryDropsScopedOrg:
            #expect(
                GitHubTextFormatting.shortRepository("acme/roadmap", scopedOrganization: "acme")
                    == "roadmap"
            )
        case .durationFormatting:
            #expect(GitHubTextFormatting.formatDuration(45) == "45s")
            #expect(GitHubTextFormatting.formatDuration(840) == "14m")
            #expect(GitHubTextFormatting.formatDuration(4800) == "1h 20m")
        case .todayProgressFormatting:
            let both = WorkTimeSummary(todaySeconds: 1800, todaySessionCount: 2, topTags: [], topPeople: [], todayTouchCount: 5, touchBreakdown: [:])
            let touchesOnly = WorkTimeSummary(todaySeconds: 0, todaySessionCount: 0, topTags: [], topPeople: [], todayTouchCount: 3, touchBreakdown: [:])
            #expect(GitHubTextFormatting.todayProgressText(summary: both) == "Today 30m · 5 touched")
            #expect(GitHubTextFormatting.todayProgressText(summary: touchesOnly) == "Today 3 touched")
        case .coarseActivityAgeFormatting:
            let now = Date(timeIntervalSince1970: 1_780_000_000)
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-30), relativeTo: now) == "just now")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-15 * 60), relativeTo: now) == "15m ago")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-3 * 3600), relativeTo: now) == "3h ago")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-2 * 86_400), relativeTo: now) == "2d ago")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-9 * 86_400), relativeTo: now) == "1 week")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-16 * 86_400), relativeTo: now) == "2 weeks")
            #expect(GitHubTextFormatting.coarseActivityAge(for: now.addingTimeInterval(-45 * 86_400), relativeTo: now) == "1 month")
            #expect(!GitHubTextFormatting.exactDateTime(for: now).isEmpty)
        }
    }

    @Test
    func buildsClearableTokensForEveryActiveFilter() {
        let filters = AssignedItemFilters(
            source: .azureDevOps,
            organization: "example-org",
            repository: "example-org/OneService",
            labels: ["urgent"],
            state: .closed,
            issueType: nil,
            kind: .pullRequests,
            role: .reviewer
        )

        let tokens = ActiveFilterToken.tokens(for: filters)
        #expect(tokens.map(\.dimension) == [
            .source,
            .kind,
            .role,
            .state,
            .organization,
            .repository,
            .label("urgent")
        ])
        #expect(ActiveFilterToken.tokens(for: .initial).isEmpty)
    }
}

enum FilterCase: CaseIterable, Sendable {
    case allAssigned
    case sourceMatch
    case sourceMismatch
    case roleMatch
    case roleMismatch
    case organization
    case labels
    case closedState

    var name: String { String(describing: self) }

    var filters: AssignedItemFilters {
        switch self {
        case .allAssigned: return .initial
        case .sourceMatch: return AssignedItemFilters(source: .github)
        case .sourceMismatch: return AssignedItemFilters(source: .azureDevOps)
        case .roleMatch: return AssignedItemFilters(role: .assigned)
        case .roleMismatch: return AssignedItemFilters(role: .reviewer)
        case .organization: return AssignedItemFilters(organization: "acme")
        case .labels: return AssignedItemFilters(labels: ["urgent", "triage"])
        case .closedState: return AssignedItemFilters(state: .closed)
        }
    }

    var expected: Bool {
        switch self {
        case .allAssigned, .sourceMatch, .roleMatch, .organization, .labels: return true
        case .sourceMismatch, .roleMismatch, .closedState: return false
        }
    }
}

enum SearchQueryCase: CaseIterable, Sendable {
    case ordinaryText
    case quotedPhrase
    case negatedText
    case negatedPhrase
    case negatedQualifier
    case sourceQualifier
    case organizationQualifier
    case repositoryQualifier
    case labelQualifier
    case typeQualifier
    case stateQualifier
    case kindQualifier
    case roleQualifier
    case involvesQualifier
    case numberToken
    case tagToken
    case personToken
    case unknownQualifier
    case exactQualifierValue
    case roleDoesNotInferAuthor

    static let issueTitle = "Fix cache invalidation author:octocat"
    static let pullRequestTitle = "Merge cache worker"
    static let adoTitle = "Review service deployment"
    static let ideaTitle = "Plan cache roadmap #planning with @Maya"

    var query: String {
        switch self {
        case .ordinaryText: return "cache"
        case .quotedPhrase: return "\"cache invalidation\""
        case .negatedText: return "cache -worker"
        case .negatedPhrase: return "-\"cache worker\""
        case .negatedQualifier: return "cache -label:urgent"
        case .sourceQualifier: return "source:github"
        case .organizationQualifier: return "org:acme"
        case .repositoryQualifier: return "repo:acme/widgets"
        case .labelQualifier: return "label:\"Needs Triage\""
        case .typeQualifier: return "type:bug"
        case .stateQualifier: return "is:merged"
        case .kindQualifier: return "is:pr"
        case .roleQualifier: return "role:authored"
        case .involvesQualifier: return "involves:maya"
        case .numberToken: return "#42"
        case .tagToken: return "#planning"
        case .personToken: return "@maya"
        case .unknownQualifier: return "author:octocat"
        case .exactQualifierValue: return "repo:widgets"
        case .roleDoesNotInferAuthor: return "role:authored involves:maya"
        }
    }

    var expectedTitles: Set<String> {
        switch self {
        case .ordinaryText:
            return [Self.issueTitle, Self.pullRequestTitle, Self.ideaTitle]
        case .quotedPhrase, .repositoryQualifier, .labelQualifier, .typeQualifier,
             .numberToken, .unknownQualifier:
            return [Self.issueTitle]
        case .negatedText:
            return [Self.issueTitle, Self.ideaTitle]
        case .negatedQualifier:
            return [Self.pullRequestTitle, Self.ideaTitle]
        case .negatedPhrase:
            return [Self.issueTitle, Self.adoTitle, Self.ideaTitle]
        case .sourceQualifier, .organizationQualifier:
            return [Self.issueTitle, Self.pullRequestTitle]
        case .stateQualifier, .roleQualifier:
            return [Self.pullRequestTitle]
        case .kindQualifier:
            return [Self.pullRequestTitle, Self.adoTitle]
        case .involvesQualifier, .personToken:
            return [Self.issueTitle, Self.ideaTitle]
        case .tagToken:
            return [Self.ideaTitle]
        case .exactQualifierValue, .roleDoesNotInferAuthor:
            return []
        }
    }
}

enum TextFormattingCase: CaseIterable, Sendable {
    case issueNumberHasNoGroupingSeparator
    case labelStripsEmojiShortcodes
    case titleStripsMatchedBackticks
    case shortRepositoryDropsScopedOrg
    case durationFormatting
    case todayProgressFormatting
    case coarseActivityAgeFormatting
}
