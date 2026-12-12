import AppKit
import Foundation
import Observation
import os

@Observable
@MainActor
final class GADHDAppModel {
    private static let logger = Logger(
        subsystem: "com.abossard.GADHD",
        category: "sync"
    )

    private let manifestStore: any AppManifestStoring
    private let graphStore: any GraphStoring
    private let githubSession: any AccountSessionManaging
    private let githubClient: any GitHubClientProtocol
    private let adoSession: any AzureDevOpsSessionManaging
    private let sourceAdapters: [any WorkSourceAdapter]
    private let deferDelayProvider: any DeferDelayProviding
    private let workspaceLauncher: any WorkspaceLaunching
    private let launchConfig: LaunchConfiguration
    private let agentRegistry: AgentRegistry
    private let agentClock: @MainActor () -> Date
    private let agentRateLimit: AgentRateLimit

    private var initialLoadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var githubConnectionTask: Task<Void, Never>?
    private var adoConnectionTask: Task<Void, Never>?
    private var periodicRefreshTask: Task<Void, Never>?
    private var activeTimerTask: Task<Void, Never>?
    private var deferSweepTask: Task<Void, Never>?
    private var launchTask: Task<Void, Never>?
    private var apiTask: Task<Void, Never>?
    private var writeChain: Task<Void, Never>?
    /// Orders the operations that read the stored event IDs and then save: sync, API ingestion, and reset.
    private var mutationGate: Task<Void, Never>?
    /// Counts every local command. A save compares the count before and after, to see whether a command ran meanwhile.
    private var localMutationRevision = 0
    /// The tasks that local commands changed while a save runs. `nil` when no save is tracked.
    private var locallyMutatedTaskIDsSinceSync: Set<String>?
    private var isRestoringSearchQuery = false

    private var apiServer: LocalEventAPIServer?
    private var apiRequestedPort: UInt16?
    private var apiGeneration = 0
    private var refreshGeneration = 0
    private var githubGeneration = 0
    private var adoOrgGenerations: [String: Int] = [:]
    private var allowsStateWrites = true
    private var hasCompletedInitialLoad = false
    private var closedArchiveLoadedForScope: Set<String> = []
    private var lastPersistedAgentUseByID: [String: Date] = [:]
    @ObservationIgnored private var agentOperations: AgentOperations!

    private(set) var manifest: AppManifest
    private(set) var tasks: [WorkTask] = []
    private(set) var workspaceBindings: [WorkspaceBinding] = []
    private(set) var activeDatabasePath = ""
    private(set) var apiListeningPort: UInt16?
    private(set) var apiError: String?
    private(set) var presentation = QueuePresentation()
    private(set) var todaySummary: WorkTimeSummary = .empty
    private(set) var refreshState: RefreshState = .idle
    private(set) var githubConnectionState: ConnectionState = .idle
    private(set) var adoConnectionState: ConnectionState = .idle

    // Distinct typed error slots (DP6: each writer owns and clears only its own slot)
    private(set) var manifestError: String?
    private(set) var graphStoreError: String?
    private(set) var actionError: String?
    private(set) var githubError: String?
    private(set) var adoOrgErrors: [String: String] = [:]
    private(set) var adapterErrors: [String: String] = [:]
    private(set) var adapterLastSyncAt: [String: Date] = [:]
    private(set) var requiresStateReset = false
    private(set) var clockNow = Date()
    private(set) var undoHistory = UndoHistoryEngine(capacity: 100)
    private(set) var itemCounts: [String: ItemCounts] = [:]
    private(set) var pendingAgentActions: [PendingAgentAction] = []
    private(set) var agentAuditLog: [AgentAuditEntry] = []
    private(set) var mergeUndoNotice: MergeUndoNotice?

    var selectedItemID: String?
    var searchQuery = "" {
        didSet {
            if searchQuery != oldValue, !isRestoringSearchQuery {
                reconcilePresentation(cause: .filterOrSourceChange)
            }
        }
    }
    var focusOnlyMode = false

    init(
        manifestStore: any AppManifestStoring,
        graphStore: any GraphStoring,
        accountSession: any AccountSessionManaging,
        githubClient: any GitHubClientProtocol,
        adoSession: any AzureDevOpsSessionManaging = AzureDevOpsSession(),
        deferDelayProvider: any DeferDelayProviding = BoundedRandomDeferDelayProvider(),
        workspaceLauncher: any WorkspaceLaunching = MacWorkspaceLauncher(),
        launchConfig: LaunchConfiguration = LaunchConfiguration(),
        initialGraphStoreWarning: String? = nil,
        sourceAdapters: [any WorkSourceAdapter] = [],
        agentRegistry: AgentRegistry = AgentRegistry(),
        agentClock: @escaping @MainActor () -> Date = Date.init,
        agentRateLimit: AgentRateLimit = .standard
    ) {
        self.manifestStore = manifestStore
        self.graphStore = graphStore
        self.githubSession = accountSession
        self.githubClient = githubClient
        self.adoSession = adoSession
        self.sourceAdapters = sourceAdapters
        self.deferDelayProvider = deferDelayProvider
        self.workspaceLauncher = workspaceLauncher
        self.launchConfig = launchConfig
        self.agentRegistry = agentRegistry
        self.agentClock = agentClock
        self.agentRateLimit = agentRateLimit
        self.graphStoreError = initialGraphStoreWarning

        do {
            self.manifest = try manifestStore.load() ?? .initial
        } catch {
            self.manifest = .initial
            self.allowsStateWrites = false
            self.requiresStateReset = true
            self.manifestError = "Saved settings cannot be read. Reset them after the app preserves a backup."
        }
        self.agentOperations = AgentOperations(
            port: self,
            clock: agentClock,
            rateLimit: agentRateLimit
        )
    }

    static func live() -> GADHDAppModel {
        let launchConfig = LaunchConfiguration.parse(
            arguments: CommandLine.arguments,
            environment: ProcessInfo.processInfo.environment
        )
        let githubClient = GitHubClient()
        let githubSession = AccountSession(
            credentialStore: KeychainCredentialStore(service: KeychainCredentialStore.githubService),
            githubClient: githubClient,
            cliAccount: GitHubCLIAccount()
        )
        let adoSession = AzureDevOpsSession(
            cliAccount: AzureCLIAccount(),
            client: AzureDevOpsClient()
        )

        var graphWarning: String?
        let graphStore: any GraphStoring
        do {
            if let databasePath = launchConfig.databasePath {
                graphStore = try SQLiteGraphStore(path: databasePath)
            } else {
                graphStore = try SQLiteGraphStore()
            }
        } catch {
            Self.logger.error("SQLite open failed, using temporary in-memory graph: \(error.localizedDescription, privacy: .public)")
            graphWarning = launchConfig.databasePath == nil
                ? "Local database could not open on disk. Work sessions and ideas will not persist across restarts."
                : "Local database could not open at the requested path. Work sessions and ideas will not persist across restarts."
            do {
                graphStore = try SQLiteGraphStore(path: ":memory:")
            } catch {
                graphStore = InMemoryFallbackGraphStore()
            }
        }

        let manifestStore = launchConfig.manifestPath.map {
            JSONManifestStore(fileURL: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath))
        } ?? JSONManifestStore()

        let model = GADHDAppModel(
            manifestStore: manifestStore,
            graphStore: graphStore,
            accountSession: githubSession,
            githubClient: githubClient,
            adoSession: adoSession,
            launchConfig: launchConfig,
            initialGraphStoreWarning: graphWarning
        )
        model.start()
        model.startLocalAPIIfEnabled()

        // An isolated run makes no remote call, so it skips the GitHub CLI import too.
        if launchConfig.connectGitHubCLI && !launchConfig.disableRemoteSync {
            if model.githubAccount == nil {
                model.connectFromGitHubCLI()
            } else {
                model.reconnectFromGitHubCLI()
            }
        }
        return model
    }

    // MARK: - Derived Properties

    var githubAccount: GitHubAccount? {
        manifest.githubAccount
    }

    var adoOrganizations: [AzureDevOpsOrgConfig] {
        manifest.adoOrganizations
    }

    var agents: [AgentGrant] {
        manifest.agents
    }

    var rolledUpItemCounts: [String: ItemCounts] {
        QueuePresentation.rolledUpCounts(
            itemCounts,
            in: MergeForest(tasks: tasks)
        )
    }

    var mergeSuggestions: [MergeSuggestion] {
        MergeSuggestions.calculate(
            visibleRoots: presentation.displayedItems,
            allTasks: tasks,
            dismissedPairKeys: manifest.dismissedMergeSuggestions
        )
    }

    func recentAgentEvents(
        forTaskID taskID: String,
        limit: Int = 10
    ) async throws -> [AgentRecentEvent] {
        try await graphStore.recentAgentEvents(taskID: taskID, limit: limit)
    }

    func dismissMergeSuggestion(pairKey: String) {
        guard !manifest.dismissedMergeSuggestions.contains(pairKey) else { return }
        manifest.dismissedMergeSuggestions.append(pairKey)
        manifest.dismissedMergeSuggestions.sort()
        persistManifest()
    }

    func dismissMergeUndoNotice() {
        mergeUndoNotice = nil
    }

    func undoFromMergeNotice() {
        guard let notice = mergeUndoNotice,
              notice.cursorBefore + 1 == undoHistory.cursor,
              canUndo
        else {
            return
        }
        undo()
    }

    func mergeTargets(for taskID: String) -> [WorkTask] {
        let forest = MergeForest(tasks: tasks)
        let rootID = forest.root(of: taskID)
        let excluded = Set([rootID] + forest.members(of: rootID))
        return presentation.displayedItems
            .filter {
                !excluded.contains($0.id)
                    && !forest.isHidden($0.id)
                    && $0.lifecycle != .acting
            }
            .sorted {
                GitHubTextFormatting.plainTitle($0.title)
                    .localizedCaseInsensitiveCompare(
                        GitHubTextFormatting.plainTitle($1.title)
                    ) == .orderedAscending
            }
    }

    var hasConnectedRemoteSource: Bool {
        manifest.githubAccount != nil || !manifest.adoOrganizations.isEmpty || !sourceAdapters.isEmpty
    }

    var hasAnyContentOrSource: Bool {
        hasConnectedRemoteSource || !tasks.isEmpty
    }

    /// Per-provider banner messages combining GitHub and per-org ADO failures cleanly.
    var activeProviderBanners: [(id: String, label: String, message: String)] {
        var banners: [(id: String, label: String, message: String)] = []
        if let githubError {
            banners.append((id: "github", label: "GitHub", message: githubError))
        }
        for org in manifest.adoOrganizations {
            if let message = adoOrgErrors[org.id] {
                banners.append((id: "ado:\(org.id)", label: "ADO (\(org.organization))", message: message))
            }
            for adapter in sourceAdapters {
                let descriptor = adapter.descriptor
                if let message = adapterErrors[descriptor.sourceID] {
                    banners.append((id: "adapter:\(descriptor.sourceID)", label: descriptor.displayName, message: message))
                }
            }
        }
        return banners
    }

    var primaryStorageOrActionError: String? {
        manifestError ?? graphStoreError ?? actionError
    }

    var lastUpdatedAt: Date? {
        var timestamps: [Date] = []
        if let gh = manifest.githubLastSyncAt { timestamps.append(gh) }
        timestamps.append(contentsOf: manifest.adoOrgLastSyncAt.values)
        timestamps.append(contentsOf: adapterLastSyncAt.values)
        return timestamps.max()
    }

    var pinnedSet: Set<String> {
        Set(manifest.pinnedItemIDs)
    }

    var visibleTasks: [WorkTask] {
        let visible = QueuePresentation.visibleItems(
            from: tasks,
            filters: manifest.filters,
            query: searchQuery
        )
        return AutodoStateMachine.sortTasks(visible, pinnedIDs: pinnedSet)
    }

    var searchMatches: [QueueSearchMatch] {
        QueuePresentation.searchMatches(in: tasks, query: searchQuery)
            .filter { manifest.filters.allows($0.task) }
    }

    var actingTask: WorkTask? {
        let forest = MergeForest(tasks: tasks)
        return tasks.first {
            $0.lifecycle == .acting && !forest.isHidden($0.id)
        }
    }

    /// Soonest wake-up first. A task without a stored wake-up time goes last.
    var deferredTasks: [WorkTask] {
        let forest = MergeForest(tasks: tasks)
        return tasks
            .filter { $0.lifecycle == .deferred && !forest.isHidden($0.id) }
            .sorted {
                let lhs = $0.deferUntil ?? .distantFuture
                let rhs = $1.deferUntil ?? .distantFuture
                return lhs == rhs ? $0.id < $1.id : lhs < rhs
            }
    }

    /// Most recently touched first.
    var forgottenTasks: [WorkTask] {
        let forest = MergeForest(tasks: tasks)
        return tasks
            .filter { $0.lifecycle == .forgotten && !forest.isHidden($0.id) }
            .sorted {
                $0.rankTimestamp == $1.rankTimestamp ? $0.id < $1.id : $0.rankTimestamp > $1.rankTimestamp
            }
    }

    var pinnedItemCount: Int {
        let forest = MergeForest(tasks: tasks)
        let existingIDs = Set(
            tasks.filter { !forest.isHidden($0.id) }.map(\.id)
        )
        return manifest.pinnedItemIDs.filter { existingIDs.contains($0) }.count
    }

    var canEnterFocusOnly: Bool {
        pinnedItemCount > 0 || actingTask != nil || tasks.contains { $0.attention != nil }
    }

    var hasActiveSearch: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasSearchOrFilters: Bool {
        hasActiveSearch || manifest.filters.activeCount > 0
    }

    var availableOrganizations: [String] {
        let ghOrgs = manifest.githubAccount?.organizations ?? []
        let adoOrgs = manifest.adoOrganizations.map(\.organization)
        let taskOrgs = tasks.compactMap { task -> String? in
            guard task.repositoryOwnerKind == .organization else { return nil }
            return task.organization
        }
        return Set(ghOrgs + adoOrgs + taskOrgs)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var availableRepositories: [String] {
        let repos = tasks
            .filter { task in
                guard let organization = manifest.filters.organization else { return true }
                return task.organization?.caseInsensitiveCompare(organization) == .orderedSame
            }
            .compactMap(\.repository)
        return Set(repos)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var availableIssueTypes: [String] {
        Set(tasks.compactMap(\.issueType))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var isRefreshing: Bool {
        refreshState == .loading
    }

    var isConnectingGitHub: Bool {
        githubConnectionState == .connecting
    }

    var isConnectingADO: Bool {
        adoConnectionState == .connecting
    }

    var menuBarSymbol: String {
        if actingTask != nil {
            return "play.circle.fill"
        }
        if case .failed = refreshState {
            return "exclamationmark.circle"
        }
        if !activeProviderBanners.isEmpty || manifestError != nil || graphStoreError != nil {
            return "exclamationmark.circle"
        }
        return "arrow.triangle.pull"
    }

    var menuBarAccessibilityLabel: String {
        if let active = actingTask {
            return "GADHD. Acting on \(active.title)."
        }
        if menuBarSymbol == "exclamationmark.circle" {
            return "GADHD. Action required."
        }
        return "GADHD"
    }

    // MARK: - Lifecycle

    func start() {
        restartPeriodicRefresh()
        initialLoadTask = Task { [weak self] in
            await self?.loadGraphState()
        }
        restartDeferSweep()
    }

    func loadGraphState() async {
        activeDatabasePath = await graphStore.databasePath()
        do {
            var loaded = try await graphStore.loadTasks()
            if CommandLine.arguments.contains("--ui-test-seed-b2"), loaded.isEmpty {
                try await seedB2UITestData()
                loaded = try await graphStore.loadTasks()
            }
            // Merge rather than clobber if local mutations ran before disk load completed
            if tasks.isEmpty {
                tasks = AutodoStateMachine.sortTasks(loaded, pinnedIDs: pinnedSet)
            } else {
                var byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
                for existing in tasks {
                    byID[existing.id] = existing
                }
                tasks = AutodoStateMachine.sortTasks(Array(byID.values), pinnedIDs: pinnedSet)
            }
            // Bindings saved before the disk load finished win over the stored ones.
            let storedBindings = try await graphStore.listWorkspaceBindings()
            var bindingsByScope = Dictionary(storedBindings.map { ($0.scope, $0) }, uniquingKeysWith: { first, _ in first })
            for local in workspaceBindings {
                bindingsByScope[local.scope] = local
            }
            workspaceBindings = Self.sortedBindings(Array(bindingsByScope.values))
            todaySummary = try await graphStore.todayWorkSummary(now: Date())
            itemCounts = try await graphStore.itemCounts()
            hasCompletedInitialLoad = true
            reconcilePresentation(cause: .localAction)
            seedPendingAgentActionForUITests()
            if CommandLine.arguments.contains("--ui-test-seed-b2") {
                selectedItemID = tasks.first { $0.number == 75 }?.id
            }
            syncActingTicker()
        } catch {
            hasCompletedInitialLoad = true
            graphStoreError = error.localizedDescription
        }
    }

    func discoveredLocalADOOrgs() async -> [String: String] {
        await adoSession.discoverLocalOrgTenants()
    }

    /// Drains all queued SQLite writes and the last workspace launch cleanly before app termination.
    func flushPendingWrites() async {
        await writeChain?.value
        await launchTask?.value
    }

    func applyPendingPresentationUpdates() {
        presentation.applyPendingUpdates()
    }

    private func awaitInitialLoad() async {
        if !hasCompletedInitialLoad {
            await initialLoadTask?.value
        }
    }

    // MARK: - Agent Grants and Operations

    func mintAgent(
        name: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope>
    ) throws -> MintedAgent {
        let minted = try agentRegistry.mint(
            name: name,
            scopes: scopes,
            confirmScopes: confirmScopes,
            now: agentClock()
        )
        manifest.agents.append(minted.grant)
        persistManifest()
        return minted
    }

    @discardableResult
    func revokeAgent(id: String, at now: Date? = nil) -> Bool {
        guard let index = manifest.agents.firstIndex(where: { $0.id == id }) else {
            return false
        }
        manifest.agents[index] = agentRegistry.revoke(
            manifest.agents[index],
            at: now ?? agentClock()
        )
        pendingAgentActions.removeAll { $0.agentID == id }
        persistManifest()
        return true
    }

    @discardableResult
    func updateAgent(
        id: String,
        scopes: Set<AgentScope>,
        confirmScopes: Set<AgentScope>
    ) -> Bool {
        guard let index = manifest.agents.firstIndex(where: { $0.id == id }) else {
            return false
        }
        manifest.agents[index] = agentRegistry.update(
            manifest.agents[index],
            scopes: scopes,
            confirmScopes: confirmScopes
        )
        pendingAgentActions.removeAll { pending in
            pending.agentID == id && !scopes.contains(pending.operation.scope)
        }
        persistManifest()
        return true
    }

    func performAgentOperation(
        _ operation: AgentOperation,
        token: String
    ) async throws -> AgentOutcome {
        await awaitInitialLoad()
        guard let grant = agentRegistry.grant(
            for: token,
            in: manifest.agents
        ) else {
            throw AgentOperationError.unavailable(
                "This agent token is not available."
            )
        }
        touchAgentUse(grant)
        do {
            let outcome = try await agentOperations.perform(
                operation,
                as: grant
            )
            appendAgentAudit(
                grant: grant,
                operation: operation,
                outcome: outcome.auditDescription
            )
            return outcome
        } catch {
            appendAgentAudit(
                grant: grant,
                operation: operation,
                outcome: error.localizedDescription
            )
            throw error
        }
    }

    func approvePendingAgentAction(id: String) async throws -> AgentOutcome {
        purgeExpiredPendingAgentActions(at: agentClock())
        guard let index = pendingAgentActions.firstIndex(where: { $0.id == id }) else {
            throw AgentOperationError.unavailable("This pending action expired or was removed.")
        }
        let pending = pendingAgentActions[index]
        guard let grant = agents.first(where: { $0.id == pending.agentID }) else {
            pendingAgentActions.remove(at: index)
            throw AgentOperationError.grantRevoked
        }
        pendingAgentActions.remove(at: index)
        touchAgentUse(grant)
        do {
            let outcome = try await agentOperations.perform(
                pending.operation,
                as: grant,
                skipConfirmation: true
            )
            appendAgentAudit(
                grant: grant,
                operation: pending.operation,
                outcome: outcome.auditDescription
            )
            return outcome
        } catch {
            appendAgentAudit(
                grant: grant,
                operation: pending.operation,
                outcome: error.localizedDescription
            )
            throw error
        }
    }

    @discardableResult
    func dismissPendingAgentAction(id: String) -> Bool {
        purgeExpiredPendingAgentActions(at: agentClock())
        guard let index = pendingAgentActions.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let pending = pendingAgentActions.remove(at: index)
        if let grant = agents.first(where: { $0.id == pending.agentID }) {
            appendAgentAudit(
                grant: grant,
                operation: pending.operation,
                outcome: "dismissed"
            )
        }
        return true
    }

    private func touchAgentUse(_ grant: AgentGrant) {
        let now = agentClock()
        guard let index = manifest.agents.firstIndex(where: { $0.id == grant.id }) else {
            return
        }
        manifest.agents[index] = agentRegistry.touch(
            manifest.agents[index],
            at: now
        )
        if let lastPersisted = lastPersistedAgentUseByID[grant.id],
           now.timeIntervalSince(lastPersisted) < 60
        {
            return
        }
        lastPersistedAgentUseByID[grant.id] = now
        persistManifest()
    }

    private func appendAgentAudit(
        grant: AgentGrant,
        operation: AgentOperation,
        outcome: String
    ) {
        agentAuditLog.append(
            AgentAuditEntry(
                time: agentClock(),
                agentID: grant.id,
                tool: operation.toolName,
                itemID: operation.itemID,
                outcome: outcome
            )
        )
        if agentAuditLog.count > 200 {
            agentAuditLog.removeFirst(agentAuditLog.count - 200)
        }
    }

    private func purgeExpiredPendingAgentActions(at now: Date) {
        pendingAgentActions.removeAll {
            now.timeIntervalSince($0.createdAt) >= AgentOperations.pendingLifetime
        }
    }

    // MARK: - Autodo Finite State Engine Actions

    @discardableResult
    func addLocalIdea(_ rawText: String, at now: Date = Date()) -> WorkTask? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let output = AutodoStateMachine.createLocalIdea(title: trimmed, at: now)
        recordUndo("Add idea: \(output.task.shortTitle)", transitions: [output], at: now) {
            applyLocalTransitions([output])
        }
        selectedItemID = output.task.id
        return output.task
    }

    /// Makes `taskID` the one acting task. The engine stops any other acting task in the same batch.
    /// The launch of the workspace runs after the state change. A launch failure never undoes `acting`.
    func act(
        taskID: String,
        launchContext: Bool = true,
        actor: CommandActor = .user,
        at now: Date = Date()
    ) {
        guard lifecycleAction(.act, isAllowedOn: taskID),
              let target = tasks.first(where: { $0.id == taskID }),
              case .success(let outputs) = AutodoStateMachine.act(
                on: taskID,
                allTasks: tasks,
                at: now,
                actor: actor
              )
        else {
            return
        }
        actionError = nil
        recordUndo("Act: \(target.shortTitle)", transitions: outputs, ownsAttentionChange: true, at: now) {
            applyLocalTransitions(outputs)
        }
        selectedItemID = taskID
        syncActingTicker()
        if launchContext {
            launchWorkspace(for: target)
        }
    }

    func unAct(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        perform(.unAct(at: now), on: taskID, actor: actor, undoLabel: "Un-act", at: now)
    }

    /// Draws the delay once. A task that is already deferred keeps its stored wake-up time.
    func deferTask(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        guard lifecycleAction(.defer, isAllowedOn: taskID),
              let target = tasks.first(where: { $0.id == taskID }),
              target.lifecycle == .idle || target.lifecycle == .acting
        else {
            return
        }
        let delay = deferDelayProvider.nextDelaySeconds(
            minHours: manifest.preferences.deferMinHours,
            maxHours: manifest.preferences.deferMaxHours
        )
        perform(
            .deferWork(until: now.addingTimeInterval(delay), at: now),
            on: taskID,
            actor: actor,
            undoLabel: "Defer",
            at: now
        )
    }

    func forgetTask(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        perform(
            .forget(at: now),
            on: taskID,
            actor: actor,
            undoLabel: "Forget",
            at: now,
            dropsPin: true
        )
    }

    func unforgetTask(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        perform(.unforget(at: now), on: taskID, actor: actor, undoLabel: "Unforget", at: now)
    }

    func finishWork(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        perform(
            .done(at: now),
            on: taskID,
            actor: actor,
            undoLabel: "Done",
            at: now,
            dropsPin: true
        )
    }

    func reopenTask(taskID: String, actor: CommandActor = .user, at now: Date = Date()) {
        perform(.reopen(at: now), on: taskID, actor: actor, undoLabel: "Reopen", at: now)
    }

    /// Wakes every deferred task whose wake-up time has passed.
    func sweepExpiredDefers(at now: Date = Date()) {
        let outputs = AutodoStateMachine.sweepExpiredDefers(tasks: tasks, at: now)
        guard !outputs.isEmpty else { return }
        noteLocalMutation(taskIDs: Set(outputs.map(\.task.id)))
        applyLocalTransitions(outputs)
    }

    /// Runs one engine event on one task, saves the result, and records one undo step. A no-op cell saves nothing.
    private func perform(
        _ event: AutodoEvent,
        on taskID: String,
        actor: CommandActor = .user,
        undoLabel: String,
        at now: Date,
        dropsPin: Bool = false
    ) {
        let action = lifecycleAction(for: event)
        if let action, !lifecycleAction(action, isAllowedOn: taskID) {
            return
        }
        guard let target = tasks.first(where: { $0.id == taskID }),
              case .success(let output) = AutodoStateMachine.transition(target, on: event, actor: actor),
              output.changes(target)
        else {
            return
        }
        actionError = nil
        recordUndo("\(undoLabel): \(target.shortTitle)", transitions: [output], at: now) {
            let wasPinned = dropsPin && manifest.pinnedItemIDs.contains(taskID)
            if wasPinned {
                manifest.pinnedItemIDs.removeAll { $0 == taskID }
            }
            applyLocalTransitions([output])
            if wasPinned {
                if !canEnterFocusOnly { focusOnlyMode = false }
                persistManifest()
            }
        }
        syncActingTicker()
    }

    func merge(
        taskID lowerTaskID: String,
        into leadTaskID: String,
        actor: CommandActor = .user,
        at now: Date = Date()
    ) {
        guard var lower = tasks.first(where: { $0.id == lowerTaskID }),
              tasks.contains(where: { $0.id == leadTaskID })
        else {
            actionError = "The item is no longer in the queue."
            return
        }
        do {
            try MergeForest.validateMerge(of: lower)
            let forest = try MergeForest(tasks: tasks).merge(lower: lowerTaskID, lead: leadTaskID)
            let lowerLabel = itemReference(lower)
            let leadLabel = itemReference(tasks.first { $0.id == leadTaskID }!)
            lower.mergedInto = forest.mergedInto[lowerTaskID]
            let output = mergeOutput(
                task: lower,
                eventType: AgentEventType.merge.rawValue,
                summary: "Merged item into lead",
                actor: actor,
                at: now
            )
            actionError = nil
            recordUndo("Merge: \(lower.shortTitle)", transitions: [output], at: now) {
                applyLocalTransitions([output])
            }
            setMergeUndoNotice("Merged \(lowerLabel) into \(leadLabel).")
            selectedItemID = forest.root(of: leadTaskID)
        } catch {
            actionError = error.localizedDescription
        }
    }

    func release(
        taskID lowerTaskID: String,
        actor: CommandActor = .user,
        at now: Date = Date()
    ) {
        guard var lower = tasks.first(where: { $0.id == lowerTaskID }) else {
            actionError = "The item is no longer in the queue."
            return
        }
        do {
            let previousLeadID = lower.mergedInto
            let previousLeadLabel = previousLeadID
                .flatMap { leadID in tasks.first { task in task.id == leadID } }
                .map(itemReference) ?? "the lead"
            let lowerLabel = itemReference(lower)
            let forest = try MergeForest(tasks: tasks).release(lower: lowerTaskID)
            lower.mergedInto = forest.mergedInto[lowerTaskID]
            let output = mergeOutput(
                task: lower,
                eventType: AgentEventType.release.rawValue,
                summary: "Released item from lead",
                actor: actor,
                at: now
            )
            actionError = nil
            recordUndo("Release: \(lower.shortTitle)", transitions: [output], at: now) {
                applyLocalTransitions([output])
            }
            setMergeUndoNotice("Released \(lowerLabel) from \(previousLeadLabel).")
            selectedItemID = lowerTaskID
        } catch {
            actionError = error.localizedDescription
        }
    }

    func promote(
        memberTaskID: String,
        leadTaskID: String,
        actor: CommandActor = .user,
        at now: Date = Date()
    ) {
        guard var member = tasks.first(where: { $0.id == memberTaskID }),
              var lead = tasks.first(where: { $0.id == leadTaskID })
        else {
            actionError = "The item is no longer in the queue."
            return
        }
        do {
            try MergeForest.validateMerge(of: lead)
            let forest = try MergeForest(tasks: tasks).promote(
                member: memberTaskID,
                lead: leadTaskID
            )
            member.mergedInto = forest.mergedInto[memberTaskID]
            lead.mergedInto = forest.mergedInto[leadTaskID]
            let memberOutput = mergeOutput(
                task: member,
                eventType: AgentEventType.promote.rawValue,
                summary: "Made item the lead",
                actor: actor,
                at: now
            )
            let leadOutput = AutodoTransitionOutput(
                task: lead,
                sealedLines: [],
                createdLines: [],
                supersededEdges: [],
                graphEvents: []
            )
            actionError = nil
            recordUndo(
                "Make lead: \(member.shortTitle)",
                transitions: [memberOutput, leadOutput],
                at: now
            ) {
                applyLocalTransitions([memberOutput, leadOutput])
            }
            setMergeUndoNotice("Made \(itemReference(member)) the lead.")
            selectedItemID = memberTaskID
        } catch {
            actionError = error.localizedDescription
        }
    }

    func makeLead(
        memberTaskID: String,
        leadTaskID: String,
        actor: CommandActor = .user,
        at now: Date = Date()
    ) {
        promote(
            memberTaskID: memberTaskID,
            leadTaskID: leadTaskID,
            actor: actor,
            at: now
        )
    }

    private func mergeOutput(
        task: WorkTask,
        eventType: String,
        summary: String,
        actor: CommandActor,
        at now: Date
    ) -> AutodoTransitionOutput {
        AutodoTransitionOutput(
            task: task,
            sealedLines: [],
            createdLines: [],
            supersededEdges: [],
            graphEvents: [
                AutodoGraphEventRecord(
                    taskID: task.id,
                    provider: actor.agentID == nil ? task.source : .local,
                    externalEventID: nil,
                    eventType: eventType,
                    actorLogin: nil,
                    actorKind: actor.agentID == nil ? .viewer : .system,
                    deepLinkURL: nil,
                    summary: summary,
                    occurredAt: now,
                    agentID: actor.agentID
                )
            ]
        )
    }

    private func lifecycleAction(
        for event: AutodoEvent
    ) -> MergeLifecycleAction? {
        switch event {
        case .act:
            return .act
        case .unAct:
            return .unAct
        case .deferWork:
            return .defer
        case .forget:
            return .forget
        case .done:
            return .done
        case .unforget, .reopen, .acknowledgeAttention, .remoteHumanActivity,
             .remoteSelfActivity, .remoteStatusChange, .remoteClosed,
             .remoteOutOfScope, .deferTimerExpired:
            return nil
        }
    }

    private func lifecycleAction(
        _ action: MergeLifecycleAction,
        isAllowedOn taskID: String
    ) -> Bool {
        do {
            try MergeForest(tasks: tasks).validate(action, on: taskID)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    private func restartDeferSweep() {
        deferSweepTask?.cancel()
        deferSweepTask = Task { [weak self] in
            await self?.awaitInitialLoad()
            while !Task.isCancelled {
                self?.sweepExpiredDefers()
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
            }
        }
    }

    private func launchWorkspace(for task: WorkTask) {
        // `ACT` clears the attention of the task. The caller passes the task as it was before.
        let preferCommentURL = task.attention != nil
        launchTask = Task { [weak self] in
            guard let self else { return }
            await awaitInitialLoad()
            let warning = await workspaceLauncher.launch(
                task: task,
                preferCommentURL: preferCommentURL,
                binding: bindingForTask(task)
            )
            actionError = warning
        }
    }

    /// Applies external signals through the engine and returns how many it saved and which tasks changed.
    /// The store saves the signals first. Memory changes only after the save, so a failed save leaves memory as it was.
    /// Throws when the store cannot read the event IDs or cannot save.
    func ingestExternalSignals(_ signals: [SourceSignal], at now: Date = Date()) async throws -> LocalAPIIngestResult {
        try await ingestSignals(signals, snapshot: nil, at: now)
    }

    private struct AdapterSnapshot {
        let descriptor: SourceDescriptor
        let batch: SourceSyncBatch
        let refreshGeneration: Int
    }

    private func ingestSignals(
        _ signals: [SourceSignal],
        snapshot: AdapterSnapshot?,
        at now: Date
    ) async throws -> LocalAPIIngestResult {
        await awaitInitialLoad()
        guard !signals.isEmpty || snapshot != nil else {
            return LocalAPIIngestResult(ingestedCount: 0, taskIDs: [])
        }

        return try await runSerializedMutation { () async throws -> LocalAPIIngestResult in
            // Earlier writes land first, so the stored event IDs are complete.
            await writeChain?.value
            if let snapshot {
                guard refreshGeneration == snapshot.refreshGeneration, !Task.isCancelled else {
                    throw CancellationError()
                }
                try validateAdapterSnapshot(snapshot)
            }
            let scopeKey = snapshot.map { "adapter:\($0.descriptor.sourceID.lowercased())" }
            let isInitialBaseline = scopeKey.map { !manifest.baselineSeededScopes.contains($0) } ?? false

            // The unique event key is per provider, so each provider keeps its own known set.
            let providers = Set(
                signals.compactMap { signal in tasks.first { $0.id == signal.targetTaskID }?.source } + [.external])
            var knownEventIDs: [WorkSource: Set<String>] = [:]
            do {
                for provider in providers {
                    knownEventIDs[provider] = try await graphStore.knownExternalEventIDs(provider: provider)
                }
            } catch {
                graphStoreError = error.localizedDescription
                throw error
            }
            if let snapshot, refreshGeneration != snapshot.refreshGeneration {
                throw CancellationError()
            }

            // No await below until the save starts, so the outputs come from the live tasks.
            let originals = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var currentByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var outputs: [AutodoTransitionOutput] = []
            var affectedIDs: [String] = []
            let orderedSignals =
                snapshot == nil
                ? signals
                : signals.filter {
                    if case .upsertItem = $0 { return true }
                    return false
                }
                    + signals.filter {
                        if case .upsertItem = $0 { return false }
                        return true
                    }
            for signal in orderedSignals {
                let existing = currentByID[signal.targetTaskID]
                guard
                    let output = AutodoStateMachine.ingestSignal(
                        signal,
                        existing: existing,
                        knownExternalEventIDs: knownEventIDs[existing?.source ?? .external] ?? [],
                        isInitialBaseline: isInitialBaseline,
                        at: now
                    )
                else {
                    continue
                }
                outputs.append(output)
                currentByID[output.task.id] = output.task
                knownEventIDs[output.task.source, default: []].formUnion(
                    output.graphEvents.compactMap(\.externalEventID))
                if !affectedIDs.contains(output.task.id) {
                    affectedIDs.append(output.task.id)
                }
            }
            if let snapshot, snapshot.batch.isCompleteOpenSnapshot {
                for existing in currentByID.values
                where existing.source == .external
                    && existing.sourceID.caseInsensitiveCompare(snapshot.descriptor.sourceID) == .orderedSame
                    && existing.remoteState == .open && existing.lifecycle != .done
                    && !snapshot.batch.openCanonicalIDs.contains(existing.id)
                {
                    if case .success(let output) = AutodoStateMachine.transition(
                        existing, on: .remoteOutOfScope(at: now))
                    {
                        outputs.append(output)
                        affectedIDs.append(existing.id)
                    }
                }
            }

            let outputsToSave = outputs
            let (_, locallyMutatedTaskIDs) = try await trackingLocalMutations {
                try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.saveTransitions(outputsToSave)
                }
            }

            // The store holds the signals now. A task that a local command changed during the save keeps its live state.
            let closedIDs = Set(outputs.filter { $0.task.lifecycle == .done }.map(\.task.id))
                .subtracting(locallyMutatedTaskIDs)
            if !closedIDs.isDisjoint(with: manifest.pinnedItemIDs) {
                manifest.pinnedItemIDs.removeAll { closedIDs.contains($0) }
                persistManifest()
            }
            mergeSavedTransitions(outputs, locallyMutatedTaskIDs: locallyMutatedTaskIDs, originals: originals)
            if let snapshot, let scopeKey, snapshot.batch.isCompleteOpenSnapshot,
                refreshGeneration == snapshot.refreshGeneration
            {
                manifest.baselineSeededScopes.insert(scopeKey)
                persistManifest()
            }
            if !canEnterFocusOnly { focusOnlyMode = false }
            reconcilePresentation(cause: snapshot == nil ? .localAction : .backgroundSync)
            syncActingTicker()
            if let summary = try? await graphStore.todayWorkSummary(now: Date()) {
                todaySummary = summary
            }
            if let counts = try? await graphStore.itemCounts() {
                itemCounts = counts
            }
            return LocalAPIIngestResult(ingestedCount: outputs.count, taskIDs: affectedIDs)
        }
    }

    private func validateAdapterSnapshot(_ snapshot: AdapterSnapshot) throws {
        let sourceID = snapshot.descriptor.sourceID
        guard !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !sourceID.contains("::")
        else {
            throw SourceAdapterError.invalidBatch(sourceID)
        }
        let existingByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var ownedIDs = Set(
            tasks.filter {
                $0.source == .external && $0.sourceID.caseInsensitiveCompare(sourceID) == .orderedSame
            }.map(\.id))
        for signal in snapshot.batch.signals {
            if case .upsertItem(let item) = signal {
                guard item.sourceID.caseInsensitiveCompare(sourceID) == .orderedSame,
                    existingByID[item.canonicalID] == nil || ownedIDs.contains(item.canonicalID)
                else {
                    throw SourceAdapterError.invalidBatch(sourceID)
                }
                ownedIDs.insert(item.canonicalID)
            }
        }
        guard snapshot.batch.openCanonicalIDs.isSubset(of: ownedIDs) else {
            throw SourceAdapterError.invalidBatch(sourceID)
        }
        for signal in snapshot.batch.signals {
            guard ownedIDs.contains(signal.targetTaskID) else {
                throw SourceAdapterError.invalidBatch(sourceID)
            }
            if case .humanActivity(_, let producer, _) = signal,
                producer.caseInsensitiveCompare(sourceID) != .orderedSame
            {
                throw SourceAdapterError.invalidBatch(sourceID)
            }
        }
    }

    func acknowledgeAttention(taskID: String, at now: Date = Date()) {
        guard let target = tasks.first(where: { $0.id == taskID }),
              target.attention != nil
        else {
            return
        }
        if case .success(let cleared) = AutodoStateMachine.transition(target, on: .acknowledgeAttention(at: now)) {
            recordUndo("Dismiss activity: \(target.shortTitle)", transitions: [cleared], ownsAttentionChange: true, at: now) {
                applyLocalTransitions([cleared])
            }
        }
    }

    /// The idea disappears from the list, but its lines and events stay in the store. Undo brings it back whole.
    func deleteLocalIdea(taskID: String) {
        guard let target = tasks.first(where: { $0.id == taskID }),
              target.source == .local
        else {
            return
        }
        let bindingScope = WorkspaceBindingScope.item(taskID: taskID)
        recordUndo(
            "Delete idea: \(target.shortTitle)",
            taskIDs: [taskID],
            bindingScopes: [bindingScope],
            softDeletedTaskIDs: [taskID]
        ) {
            tasks.removeAll { $0.id == taskID }
            manifest.pinnedItemIDs.removeAll { $0 == taskID }
            if selectedItemID == taskID { selectedItemID = nil }
            if !canEnterFocusOnly { focusOnlyMode = false }
            persistManifest()
            reconcilePresentation(cause: .localAction)
            syncActingTicker()
            enqueueGraphWrite { [weak self, graphStore] in
                try await graphStore.softDeleteTask(id: taskID)
                // A hidden idea adds no work time, so the daily summary changes.
                let summary = try await graphStore.todayWorkSummary(now: Date())
                await MainActor.run {
                    self?.todaySummary = summary
                }
            }
            removeWorkspaceBinding(scope: bindingScope)
        }
    }

    func isPinned(_ itemID: String) -> Bool {
        manifest.pinnedItemIDs.contains(itemID)
    }

    func togglePin(_ itemID: String) {
        setPinned(!isPinned(itemID), itemID: itemID)
    }

    func pin(itemID: String) {
        setPinned(true, itemID: itemID)
    }

    func unpin(itemID: String) {
        setPinned(false, itemID: itemID)
    }

    private func setPinned(_ pinned: Bool, itemID: String) {
        guard isPinned(itemID) != pinned else { return }
        let title = tasks.first { $0.id == itemID }?.shortTitle ?? itemID
        recordUndo("\(pinned ? "Pin" : "Unpin"): \(title)", taskIDs: [itemID]) {
            if !pinned, let index = manifest.pinnedItemIDs.firstIndex(of: itemID) {
                manifest.pinnedItemIDs.remove(at: index)
                if !canEnterFocusOnly {
                    focusOnlyMode = false
                }
            } else if pinned {
                if manifest.pinnedItemIDs.count >= AppManifest.maxPinnedItems {
                    manifest.pinnedItemIDs.removeFirst()
                }
                manifest.pinnedItemIDs.append(itemID)
            }
            tasks = AutodoStateMachine.sortTasks(tasks, pinnedIDs: pinnedSet)
            persistManifest()
            reconcilePresentation(cause: .localAction)
        }
    }

    func clearFocus() {
        recordUndo("Clear Right Now focus") {
            manifest.pinnedItemIDs = []
            focusOnlyMode = false
            tasks = AutodoStateMachine.sortTasks(tasks, pinnedIDs: pinnedSet)
            persistManifest()
            reconcilePresentation(cause: .localAction)
        }
    }

    func toggleFocusOnlyMode() {
        guard focusOnlyMode || canEnterFocusOnly else { return }
        recordUndo(focusOnlyMode ? "Show full stream" : "Enable Focus only") {
            focusOnlyMode.toggle()
        }
    }

    func openTask(_ task: WorkTask, preferCommentLink: Bool = true) {
        selectedItemID = task.id
        if task.attention != nil {
            acknowledgeAttention(taskID: task.id)
        }
        let targetURL = preferCommentLink ? (task.directCommentURL ?? task.url) : task.url
        if let targetURL {
            open(targetURL)
        }
    }

    func open(_ url: URL) {
        if NSWorkspace.shared.open(url) {
            actionError = nil
        } else {
            actionError = "Cannot open the link. Copy it and open it in a browser."
        }
    }

    // MARK: - Workspace Bindings

    /// An item binding wins over a repository binding.
    func bindingForTask(_ task: WorkTask) -> WorkspaceBinding? {
        let repositoryScope = task.repositoryBindingKey.map { WorkspaceBindingScope.repository(canonicalKey: $0) }
        return workspaceBindings.first { $0.scope == .item(taskID: task.id) }
            ?? workspaceBindings.first { $0.scope == repositoryScope }
    }

    /// The caller saves a binding only after the user confirmed the folder and any terminal command.
    func saveWorkspaceBinding(_ binding: WorkspaceBinding) {
        recordUndo("Bind folder: \(Self.bindingName(binding))", bindingScopes: [binding.scope]) {
            workspaceBindings = Self.sortedBindings(workspaceBindings.filter { $0.scope != binding.scope } + [binding])
            enqueueGraphWrite { [graphStore] in
                try await graphStore.saveWorkspaceBinding(binding)
            }
        }
    }

    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) {
        let name = workspaceBindings.first { $0.scope == scope }.map(Self.bindingName) ?? scope.storageKey
        recordUndo("Remove binding: \(name)", bindingScopes: [scope]) {
            removeWorkspaceBinding(scope: scope)
        }
    }

    private func removeWorkspaceBinding(scope: WorkspaceBindingScope) {
        workspaceBindings.removeAll { $0.scope == scope }
        enqueueGraphWrite { [graphStore] in
            try await graphStore.deleteWorkspaceBinding(scope: scope)
        }
    }

    private static func bindingName(_ binding: WorkspaceBinding) -> String {
        binding.workspaceFolderURL?.lastPathComponent ?? binding.scope.storageKey
    }

    private static func sortedBindings(_ bindings: [WorkspaceBinding]) -> [WorkspaceBinding] {
        bindings.sorted {
            $0.confirmedAt == $1.confirmedAt
                ? $0.scope.storageKey < $1.scope.storageKey
                : $0.confirmedAt > $1.confirmedAt
        }
    }

    // MARK: - Undo and Redo (DP16 CommandUndoHistory)

    var canUndo: Bool { undoHistory.canUndo }
    var canRedo: Bool { undoHistory.canRedo }
    var nextUndoSummary: String? { undoHistory.nextUndoSummary }
    var nextRedoSummary: String? { undoHistory.nextRedoSummary }

    func undo() {
        let undoesMergeNotice = mergeUndoNotice.map {
            $0.cursorBefore + 1 == undoHistory.cursor
        } ?? false
        guard let patch = undoHistory.stepBackward() else { return }
        applyUndoPatch(patch)
        if undoesMergeNotice {
            mergeUndoNotice = nil
        }
    }

    func redo() {
        guard let patch = undoHistory.stepForward() else { return }
        applyUndoPatch(patch)
        mergeUndoNotice = nil
    }

    func jumpToHistoryCursor(_ targetCursor: Int) {
        guard let patch = undoHistory.jump(toCursor: targetCursor) else { return }
        mergeUndoNotice = nil
        applyUndoPatch(patch)
    }

    /// Runs one user command and records the exact images of what it can change.
    /// These are the named tasks and binding scopes, the pins, the filters, the search text, and Focus-only mode.
    /// `transitions` are the outputs that the command applies. Their tasks join the named tasks, and their lines go into the step.
    /// `softDeletedTaskIDs` are the local ideas that the command hides in the store.
    /// `ownsAttentionChange` is `true` when the command itself clears `attention`.
    /// A command that changes nothing leaves no step.
    private func recordUndo(
        _ summary: String,
        taskIDs: Set<String> = [],
        bindingScopes: Set<WorkspaceBindingScope> = [],
        transitions: [AutodoTransitionOutput] = [],
        softDeletedTaskIDs: Set<String> = [],
        ownsAttentionChange: Bool = false,
        at now: Date = Date(),
        command: () -> Void
    ) {
        mergeUndoNotice = nil
        let changedTaskIDs = taskIDs.union(transitions.map(\.task.id))
        let tasksBefore = taskImages(changedTaskIDs)
        let pinnedIDsBefore = manifest.pinnedItemIDs
        let filtersBefore = manifest.filters
        let searchQueryBefore = searchQuery
        let focusOnlyBefore = focusOnlyMode
        let bindingsBefore = bindingImages(bindingScopes)
        let lines = Self.lineImages(of: transitions, tasksBefore: tasksBefore)

        noteLocalMutation(taskIDs: changedTaskIDs)
        command()

        undoHistory.record(
            summary: summary,
            delta: UndoDelta(
                tasksBefore: tasksBefore,
                tasksAfter: taskImages(changedTaskIDs),
                pinnedIDsBefore: pinnedIDsBefore,
                pinnedIDsAfter: manifest.pinnedItemIDs,
                filtersBefore: filtersBefore,
                filtersAfter: manifest.filters,
                focusOnlyBefore: focusOnlyBefore,
                focusOnlyAfter: focusOnlyMode,
                bindingsBefore: bindingsBefore,
                bindingsAfter: bindingImages(bindingScopes),
                searchQueryBefore: searchQueryBefore,
                searchQueryAfter: searchQuery,
                linesBefore: lines.before,
                linesAfter: lines.after,
                softDeletedIDsBefore: [],
                softDeletedIDsAfter: softDeletedTaskIDs,
                ownsAttentionChange: ownsAttentionChange
            ),
            at: now
        )
    }

    private func setMergeUndoNotice(_ message: String) {
        mergeUndoNotice = MergeUndoNotice(
            message: message,
            cursorBefore: max(0, undoHistory.cursor - 1)
        )
    }

    private func itemReference(_ task: WorkTask) -> String {
        task.number.map { "#\(String($0))" }
            ?? GitHubTextFormatting.plainTitle(task.title)
    }

    private func seedPendingAgentActionForUITests() {
        guard CommandLine.arguments.contains("--ui-test-pending-agent-action"),
              pendingAgentActions.isEmpty,
              let grant = manifest.agents.first(where: { !$0.isRevoked }),
              let source = tasks.first(where: { $0.lifecycle != .acting && $0.number == 75 }),
              let lead = tasks.first(where: { $0.number == 71 })
        else {
            return
        }
        let operation = AgentOperation.merge(
            itemId: source.id,
            leadId: lead.id,
            key: "ui-test-pending-merge"
        )
        let pending = agentPendingAction(
            agentID: grant.id,
            operation: operation,
            at: agentClock()
        ) ?? PendingAgentAction(
                    id: "ui-test-pending-merge",
                    agentID: grant.id,
                    agentName: grant.name,
                    operation: operation,
                    summary: "\(grant.name) wants to merge #77 into #71.",
                    createdAt: agentClock()
                )
        _ = queueAgentPendingAction(pending)
    }

    private func seedB2UITestData() async throws {
        if CommandLine.arguments.contains("--ui-test-appearance-dark") {
            manifest.preferences.appearance = .dark
        } else if CommandLine.arguments.contains("--ui-test-appearance-light") {
            manifest.preferences.appearance = .light
        }
        persistManifest()

        let now = Date()
        let minted = try agentRegistry.mint(
            name: "Claude",
            scopes: [.read, .meta, .work, .lifecycle, .merge],
            confirmScopes: [.merge],
            now: now.addingTimeInterval(-3_600)
        )
        manifest.agents = [minted.grant]
        persistManifest()

        var lead = AutodoStateMachine.seedRemoteTask(
            from: uiTestRemoteItem(
                id: "github:issue-71",
                source: .github,
                kind: .issue,
                number: 71,
                title: "Record agent work on one item",
                repository: "acme/gadhd",
                organization: "acme",
                updatedAt: now.addingTimeInterval(-120),
                createdAt: now.addingTimeInterval(-86_400)
            ),
            isInitialBaseline: true,
            at: now
        ).task
        lead.rankTimestamp = now.addingTimeInterval(60)

        var idea = AutodoStateMachine.createLocalIdea(
            title: "Idea: record agent work",
            at: now.addingTimeInterval(-172_800)
        ).task
        idea.mergedInto = lead.id

        var adoMember = AutodoStateMachine.seedRemoteTask(
            from: uiTestRemoteItem(
                id: "ado:pull-request-42",
                source: .azureDevOps,
                kind: .pullRequest,
                number: 42,
                title: "Add agent activity records",
                repository: "acme/Platform",
                organization: "acme",
                project: "Platform",
                updatedAt: now.addingTimeInterval(-43_200),
                createdAt: now.addingTimeInterval(-43_200)
            ),
            isInitialBaseline: true,
            at: now
        ).task
        adoMember.mergedInto = lead.id

        var candidate = AutodoStateMachine.seedRemoteTask(
            from: uiTestRemoteItem(
                id: "github:pull-request-75",
                source: .github,
                kind: .pullRequest,
                number: 75,
                title: "Record Agent Work on One Item",
                repository: "acme/gadhd",
                organization: "acme",
                updatedAt: now.addingTimeInterval(-600),
                createdAt: now.addingTimeInterval(-7_200)
            ),
            isInitialBaseline: true,
            at: now
        ).task
        candidate.rankTimestamp = now.addingTimeInterval(-300)
        candidate.latestActivity = RemoteActivity(
            externalEventID: "ui-test-candidate-activity",
            kind: .comment,
            actorLogin: "reviewer",
            actorKind: .human,
            occurredAt: now.addingTimeInterval(-300),
            deepLinkURL: URL(string: "https://github.com/acme/gadhd/pull/75#issuecomment-1")!,
            preview: "This continues acme/gadhd#71."
        )

        let seededOutputs = [
            uiTestOutput(
                task: lead,
                counts: [("touch_act", 2), ("touch_defer", 1)]
            ),
            uiTestOutput(
                task: idea,
                counts: [("touch_act", 1), ("touch_defer", 1)]
            ),
            uiTestOutput(task: adoMember, counts: []),
            uiTestOutput(task: candidate, counts: [])
        ]
        try await graphStore.saveTransitions(seededOutputs)

        for (index, taskID) in [lead.id, lead.id, adoMember.id, adoMember.id, adoMember.id].enumerated() {
            _ = try await graphStore.appendAgentEvent(
                taskID: taskID,
                eventType: .work,
                agentID: minted.grant.id,
                idempotencyKey: "ui-seed-agent-\(index)",
                metadata: ItemMetadataBundle(
                    sessionId: "session-\(index + 1)",
                    summary: index < 2
                        ? "Claude updated the item plan."
                        : "Claude checked the implementation."
                ),
                summary: index < 2
                    ? "Claude updated the item plan."
                    : "Claude checked the implementation.",
                at: now.addingTimeInterval(TimeInterval(-index * 240))
            )
        }

        agentAuditLog = [
            AgentAuditEntry(
                time: now.addingTimeInterval(-180),
                agentID: minted.grant.id,
                tool: "gadhd_record_work",
                itemID: adoMember.id,
                outcome: "done"
            ),
            AgentAuditEntry(
                time: now.addingTimeInterval(-60),
                agentID: minted.grant.id,
                tool: "gadhd_merge",
                itemID: candidate.id,
                outcome: "pending"
            )
        ]
    }

    private func uiTestOutput(
        task: WorkTask,
        counts: [(String, Int)]
    ) -> AutodoTransitionOutput {
        let events = counts.flatMap { eventType, count in
            (0..<count).map { index in
                AutodoGraphEventRecord(
                    taskID: task.id,
                    provider: task.source,
                    externalEventID: nil,
                    eventType: eventType,
                    actorLogin: nil,
                    actorKind: .viewer,
                    deepLinkURL: nil,
                    summary: "\(eventType.replacingOccurrences(of: "touch_", with: "")) \(index + 1)",
                    occurredAt: task.createdAt.addingTimeInterval(TimeInterval(index + 1))
                )
            }
        }
        return AutodoTransitionOutput(
            task: task,
            sealedLines: [],
            createdLines: [],
            supersededEdges: [],
            graphEvents: events
        )
    }

    private func uiTestRemoteItem(
        id: String,
        source: WorkSource,
        kind: WorkItemKind,
        number: Int,
        title: String,
        repository: String,
        organization: String,
        project: String? = nil,
        updatedAt: Date,
        createdAt: Date
    ) -> RemoteWorkItem {
        let url: URL
        if source == .azureDevOps {
            url = URL(
                string: "https://dev.azure.com/\(organization)/\(project ?? "Project")/_git/\(repository.split(separator: "/").last ?? "repo")/pullrequest/\(number)"
            )!
        } else {
            let path = kind == .pullRequest ? "pull" : "issues"
            url = URL(string: "https://github.com/\(repository)/\(path)/\(number)")!
        }
        return RemoteWorkItem(
            canonicalID: id,
            source: source,
            kind: kind,
            remoteState: .open,
            number: number,
            title: title,
            url: url,
            repository: repository,
            organization: organization,
            project: project,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
            labels: [],
            people: [],
            issueType: kind == .issue ? "Task" : nil,
            parent: nil,
            remoteUpdatedAt: updatedAt,
            createdAt: createdAt,
            headerFingerprint: nil,
            activities: [],
            wasHydrated: true
        )
    }

    private func taskImages(_ taskIDs: Set<String>) -> [String: WorkTask?] {
        Dictionary(uniqueKeysWithValues: taskIDs.map { taskID in (taskID, tasks.first { $0.id == taskID }) })
    }

    private func bindingImages(_ scopes: Set<WorkspaceBindingScope>) -> [WorkspaceBindingScope: WorkspaceBinding?] {
        Dictionary(uniqueKeysWithValues: scopes.map { scope in (scope, workspaceBindings.first { $0.scope == scope }) })
    }

    /// The lines that the transitions seal or create. `before` holds each sealed line as its task held it. `after` holds the sealed and the new lines.
    private static func lineImages(
        of transitions: [AutodoTransitionOutput],
        tasksBefore: [String: WorkTask?]
    ) -> (before: [AutodoLine], after: [AutodoLine]) {
        var before: [AutodoLine] = []
        var after: [AutodoLine] = []
        for transition in transitions {
            let sealedLineIDs = Set(transition.sealedLines.map(\.id))
            if let line = (tasksBefore[transition.task.id] ?? nil)?.currentLine, sealedLineIDs.contains(line.id) {
                before.append(line)
            }
            after += transition.sealedLines + transition.createdLines
        }
        return (before, after)
    }

    /// Writes one patch into memory, the manifest, and the graph store. It never starts a workspace launch.
    private func applyUndoPatch(_ patch: UndoStepPatch) {
        noteLocalMutation(taskIDs: Set(patch.taskSnapshots.keys))
        manifest.pinnedItemIDs = patch.pinnedIDs
        manifest.filters = patch.filters
        focusOnlyMode = patch.focusOnlyMode
        restoreSearchQuery(patch.searchQuery)

        var tasksByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        // The store gets the same images as memory, including the newer remote data that an image keeps.
        let restoredSnapshots = patch.restoredTaskSnapshots(over: tasksByID)
        for (taskID, snapshot) in restoredSnapshots {
            tasksByID[taskID] = snapshot
        }
        tasks = AutodoStateMachine.sortTasks(Array(tasksByID.values), pinnedIDs: pinnedSet)
        if let selected = selectedItemID, tasksByID[selected] == nil { selectedItemID = nil }
        if !canEnterFocusOnly { focusOnlyMode = false }

        var bindingsByScope = Dictionary(workspaceBindings.map { ($0.scope, $0) }, uniquingKeysWith: { _, latest in latest })
        for (scope, snapshot) in patch.bindingSnapshots {
            bindingsByScope[scope] = snapshot
        }
        workspaceBindings = Self.sortedBindings(Array(bindingsByScope.values))

        persistManifest()
        reconcilePresentation(cause: .localAction)
        syncActingTicker()

        guard !restoredSnapshots.isEmpty || !patch.lineSnapshots.isEmpty || !patch.bindingSnapshots.isEmpty else { return }
        let lineSnapshots = patch.lineSnapshots
        let softDeletedTaskIDs = patch.softDeletedTaskIDs
        let bindingSnapshots = patch.bindingSnapshots
        enqueueGraphWrite { [weak self, graphStore] in
            try await graphStore.restoreState(
                taskSnapshots: restoredSnapshots,
                lineSnapshots: lineSnapshots,
                softDeletedTaskIDs: softDeletedTaskIDs,
                bindingSnapshots: bindingSnapshots
            )
            let summary = try await graphStore.todayWorkSummary(now: Date())
            let counts = try await graphStore.itemCounts()
            await MainActor.run {
                self?.todaySummary = summary
                self?.itemCounts = counts
            }
        }
    }

    /// Sets the search text without the presentation update of its observer. The caller updates the presentation once.
    private func restoreSearchQuery(_ query: String) {
        isRestoringSearchQuery = true
        searchQuery = query
        isRestoringSearchQuery = false
    }

    // MARK: - Local Event API

    /// Starts the API when a launch override or the saved preference asks for it.
    func startLocalAPIIfEnabled() {
        guard launchConfig.apiPortOverride != nil || manifest.preferences.localAPIEnabled else { return }
        startLocalAPI(port: configuredLocalAPIPort)
    }

    func setLocalAPIEnabled(_ enabled: Bool) {
        manifest.preferences.localAPIEnabled = enabled
        persistManifest()
        if enabled {
            startLocalAPI(port: configuredLocalAPIPort)
        } else {
            stopLocalAPI()
        }
    }

    func setLocalAPIPort(_ port: Int) {
        guard let validPort = UInt16(exactly: port) else {
            apiError = "The API port must be a whole number from 0 to 65535."
            return
        }
        manifest.preferences.localAPIPort = Int(validPort)
        persistManifest()
        // A model that never started the API only saves the port. A started API moves to the new port.
        if manifest.preferences.localAPIEnabled, apiServer != nil {
            startLocalAPI(port: configuredLocalAPIPort)
        }
    }

    /// A launch override wins over the saved port for the whole run.
    private var configuredLocalAPIPort: UInt16? {
        launchConfig.apiPortOverride ?? UInt16(exactly: manifest.preferences.localAPIPort)
    }

    private func startLocalAPI(port: UInt16?) {
        guard let port else {
            stopLocalAPI()
            apiError = "The saved API port is not valid. Enter a whole number from 0 to 65535."
            return
        }
        guard apiRequestedPort != port else { return }

        let server = apiServer ?? LocalEventAPIServer(handler: WeakAppModelHandler(model: self))
        apiServer = server
        server.stop()
        apiGeneration += 1
        let generation = apiGeneration
        apiRequestedPort = port
        apiListeningPort = nil
        apiError = nil

        // Each start waits for the one before it, so two starts never bind at the same time.
        let previous = apiTask
        apiTask = Task { [weak self] in
            await previous?.value
            guard self?.apiGeneration == generation else { return }
            do {
                let boundPort = try await server.start(port: port)
                guard let self, self.apiGeneration == generation else { return }
                self.apiListeningPort = boundPort
            } catch {
                guard let self, self.apiGeneration == generation else { return }
                self.apiRequestedPort = nil
                self.apiError = "The local API is off. \(error.localizedDescription)"
            }
        }
    }

    private func stopLocalAPI() {
        apiGeneration += 1
        apiRequestedPort = nil
        apiListeningPort = nil
        apiError = nil
        apiServer?.stop()
    }

    // MARK: - GitHub Connection

    func connectFromGitHubCLI() {
        beginGitHubCLIConnection(expectedAccount: nil)
    }

    func reconnectFromGitHubCLI() {
        guard let githubAccount else {
            connectFromGitHubCLI()
            return
        }
        beginGitHubCLIConnection(expectedAccount: githubAccount)
    }

    private func beginGitHubCLIConnection(expectedAccount: GitHubAccount?) {
        githubConnectionTask?.cancel()
        githubGeneration += 1
        let generation = githubGeneration
        githubConnectionState = .connecting
        githubError = nil

        githubConnectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let connected: AuthenticatedAccount
                if let expectedAccount {
                    connected = try await githubSession.reconnectFromGitHubCLI(
                        expectedAccountID: expectedAccount.id,
                        expectedLogin: expectedAccount.login
                    )
                } else {
                    connected = try await githubSession.connectFromGitHubCLI()
                }
                try Task.checkCancellation()
                guard githubGeneration == generation else { return }

                if manifest.githubAccount?.id != connected.account.id {
                    let oldScope = manifest.githubAccount.map { AppManifest.githubBaselineScope(accountID: $0.id) }
                    if let oldScope { manifest.baselineSeededScopes.remove(oldScope) }
                    manifest.githubLastSyncAt = nil
                    // Removed tasks must not come back through an old history step.
                    if tasks.contains(where: { $0.source == .github }) { undoHistory.clear() }
                    tasks.removeAll { $0.source == .github }
                    reconcilePresentation(cause: .filterOrSourceChange)
                    _ = await performSerializedGraphWrite { [graphStore] in
                        try await graphStore.deleteTasks(provider: .github)
                    }
                    // Post-await generation guard!
                    guard githubGeneration == generation else { return }
                }

                manifest.githubAccount = connected.account
                githubConnectionState = .connected
                persistManifest()
                refresh(userInitiated: true)
            } catch is CancellationError {
                if githubGeneration == generation {
                    githubConnectionState = .idle
                }
            } catch {
                guard githubGeneration == generation else { return }
                Self.logger.error("GitHub CLI connection failed: \(error.localizedDescription, privacy: .public)")
                githubConnectionState = .failed(error.localizedDescription)
            }
        }
    }

    func signOutGitHub() {
        guard let githubAccount else { return }
        do {
            try githubSession.deleteCredential(accountID: githubAccount.id)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
            return
        }

        githubConnectionTask?.cancel()
        githubGeneration += 1
        manifest.baselineSeededScopes.remove(AppManifest.githubBaselineScope(accountID: githubAccount.id))
        manifest.githubAccount = nil
        manifest.githubLastSyncAt = nil
        githubError = nil
        githubConnectionState = .idle
        closedArchiveLoadedForScope.remove(AppManifest.githubBaselineScope(accountID: githubAccount.id))

        let removedIDs = Set(tasks.filter { $0.source == .github }.map(\.id))
        tasks.removeAll { $0.source == .github }
        if !removedIDs.isEmpty { undoHistory.clear() }
        manifest.pinnedItemIDs.removeAll { removedIDs.contains($0) }
        if let selected = selectedItemID, removedIDs.contains(selected) {
            selectedItemID = nil
        }
        if !canEnterFocusOnly { focusOnlyMode = false }
        persistManifest()
        reconcilePresentation(cause: .filterOrSourceChange)
        syncActingTicker()

        enqueueGraphWrite { [graphStore] in
            try await graphStore.deleteTasks(provider: .github)
        }
    }

    // MARK: - Azure DevOps Connection (Per-Org Isolated)

    func connectAzureDevOpsOrganization(
        _ organization: String,
        tenantID: String? = nil,
        includeTeamReviews: Bool = false
    ) {
        let normalizedID = AzureDevOpsOrgConfig.normalizeOrganization(organization).lowercased()
        adoConnectionTask?.cancel()
        let nextGen = (adoOrgGenerations[normalizedID] ?? 0) + 1
        adoOrgGenerations[normalizedID] = nextGen
        adoConnectionState = .connecting
        adoOrgErrors[normalizedID] = nil

        adoConnectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let connectedOrg = try await adoSession.connectOrganization(
                    organization,
                    explicitTenantID: tenantID,
                    includeTeamReviews: includeTeamReviews
                )
                try Task.checkCancellation()
                guard adoOrgGenerations[connectedOrg.id] == nextGen else { return }

                if let idx = manifest.adoOrganizations.firstIndex(where: { $0.id == connectedOrg.id }) {
                    manifest.adoOrganizations[idx] = connectedOrg
                } else {
                    manifest.adoOrganizations.append(connectedOrg)
                }
                adoConnectionState = .connected
                persistManifest()
                refresh(userInitiated: true)
            } catch is CancellationError {
                if adoOrgGenerations[normalizedID] == nextGen {
                    adoConnectionState = .idle
                }
            } catch {
                guard adoOrgGenerations[normalizedID] == nextGen else { return }
                Self.logger.error("ADO connection failed: \(error.localizedDescription, privacy: .public)")
                adoConnectionState = .failed(error.localizedDescription)
            }
        }
    }

    func setADOTeamReviews(organizationID: String, enabled: Bool) {
        guard let idx = manifest.adoOrganizations.firstIndex(where: { $0.id == organizationID }) else {
            return
        }
        manifest.adoOrganizations[idx].includeTeamReviews = enabled
        persistManifest()
        refresh(userInitiated: true)
    }

    func removeAzureDevOpsOrganization(_ organizationID: String) {
        let orgKey = organizationID.lowercased()
        adoOrgGenerations[orgKey, default: 0] += 1
        let removedOrg = manifest.adoOrganizations.first { $0.id == orgKey }
        manifest.adoOrganizations.removeAll { $0.id == orgKey }
        manifest.adoOrgLastSyncAt[orgKey] = nil
        manifest.baselineSeededScopes.remove(AppManifest.adoBaselineScope(organizationID: orgKey))
        adoOrgErrors[orgKey] = nil
        closedArchiveLoadedForScope.remove(AppManifest.adoBaselineScope(organizationID: orgKey))
        if manifest.adoOrganizations.isEmpty {
            adoConnectionState = .idle
        }

        let orgLower = removedOrg?.organization.lowercased() ?? orgKey
        let removedIDs = Set(tasks.filter {
            $0.source == .azureDevOps && ($0.organization?.lowercased() == orgLower)
        }.map(\.id))
        tasks.removeAll { removedIDs.contains($0.id) }
        if !removedIDs.isEmpty { undoHistory.clear() }
        manifest.pinnedItemIDs.removeAll { removedIDs.contains($0) }
        if let selected = selectedItemID, removedIDs.contains(selected) {
            selectedItemID = nil
        }
        if !canEnterFocusOnly { focusOnlyMode = false }
        persistManifest()
        reconcilePresentation(cause: .filterOrSourceChange)
        syncActingTicker()

        enqueueGraphWrite { [graphStore] in
            try await graphStore.deleteTasks(provider: .azureDevOps, organization: orgLower)
        }
    }

    // MARK: - Concurrent Multi-Source Refresh (Always Open Scope + Independent Per-Org ADO)

    /// Per-source staleness check (DP6): triggers refresh if ANY connected source/org is stale or errored.
    func refreshIfStale(maxAge: TimeInterval = 30) {
        guard hasConnectedRemoteSource, !isRefreshing, !launchConfig.disableRemoteSync else {
            return
        }
        let now = Date()
        let githubStale: Bool = {
            guard manifest.githubAccount != nil else { return false }
            if githubError != nil { return true }
            guard let last = manifest.githubLastSyncAt else { return true }
            return now.timeIntervalSince(last) >= maxAge
        }()
        let anyADOStale = manifest.adoOrganizations.contains { org in
            if adoOrgErrors[org.id] != nil { return true }
            guard let last = manifest.adoOrgLastSyncAt[org.id] else { return true }
            return now.timeIntervalSince(last) >= maxAge
        }
        let anyAdapterStale = sourceAdapters.contains {
            let sourceID = $0.descriptor.sourceID
            return adapterErrors[sourceID] != nil
                || adapterLastSyncAt[sourceID].map { now.timeIntervalSince($0) >= maxAge } ?? true
        }
        if githubStale || anyADOStale || anyAdapterStale {
            refresh(userInitiated: false)
        }
    }

    func refresh(userInitiated: Bool = true) {
        refreshTask?.cancel()

        // An isolated run (`--disable-remote-sync`) never reads GitHub or Azure DevOps.
        guard hasConnectedRemoteSource, !launchConfig.disableRemoteSync else {
            refreshState = .idle
            return
        }

        refreshGeneration += 1
        let currentRefreshGen = refreshGeneration
        let ghGen = githubGeneration
        let ghAccount = manifest.githubAccount
        let adoOrgs = manifest.adoOrganizations
        let orgGens = Dictionary(uniqueKeysWithValues: adoOrgs.map { ($0.id, adoOrgGenerations[$0.id, default: 0]) })
        // Always sync `.open` as the authoritative background scope (DP2 decoupled from DP1 UI filter!)
        let syncClosedArchive = manifest.filters.state != .open
        refreshState = .loading

        refreshTask = Task { [weak self] in
            guard let self else { return }

            // Barrier: never reconcile before initial SQLite graph load finishes (Fix §4.1!)
            await awaitInitialLoad()
            guard !Task.isCancelled, refreshGeneration == currentRefreshGen else { return }

            // Pass ONLY the dedicated hydration watermark (DP3), never `remoteUpdatedAt`!
            let knownGitHubHydratedAt: [String: Date] = Dictionary(
                uniqueKeysWithValues:
                    tasks
                    .filter { $0.source == .github }
                    .compactMap { task in
                        task.hydratedRemoteUpdatedAt.map { (task.id, $0) }
                    }
            )

            var succeededAny = false
            var firstErrorMessage: String?

            await withTaskGroup(of: SourceRefreshOutcome.self) { group in
                if ghAccount != nil {
                    group.addTask {
                        .github(
                            await self.fetchGitHubOutcome(
                                account: ghAccount,
                                includeClosedArchive: syncClosedArchive,
                                knownHydratedAtByID: knownGitHubHydratedAt
                            ))
                    }
                }
                for org in adoOrgs {
                    group.addTask {
                        .ado(
                            org,
                            await self.fetchADOOutcome(
                                organization: org,
                                includeClosedArchive: syncClosedArchive
                            ))
                    }
                }
                for adapter in sourceAdapters {
                    group.addTask {
                        .adapter(adapter.descriptor, await self.fetchAdapterOutcome(adapter))
                    }
                }

                for await outcome in group {
                    guard !Task.isCancelled, refreshGeneration == currentRefreshGen else {
                        group.cancelAll()
                        break
                    }
                    let now = Date()
                    switch outcome {
                    case .github(let ghResult):
                        if let ghResult, let ghAccount,
                            githubGeneration == ghGen,
                            manifest.githubAccount?.id == ghAccount.id
                        {
                            switch ghResult {
                            case .success(let payload):
                                if let refreshedAccount = payload.refreshedAccount {
                                    manifest.githubAccount = refreshedAccount
                                }
                                let scopeKey = AppManifest.githubBaselineScope(accountID: ghAccount.id)
                                let isInitialBaseline = !manifest.baselineSeededScopes.contains(scopeKey)
                                let persisted = await reconcileRemoteBatch(
                                    provider: .github,
                                    organizationFilter: nil,
                                    openBatch: payload.openBatch,
                                    closedArchiveItems: payload.closedArchiveItems,
                                    isInitialBaseline: isInitialBaseline,
                                    expectedGeneration: { [weak self] in
                                        self?.githubGeneration == ghGen
                                            && self?.manifest.githubAccount?.id == ghAccount.id
                                    },
                                    at: now
                                )
                                if persisted && githubGeneration == ghGen && manifest.githubAccount?.id == ghAccount.id
                                {
                                    succeededAny = true
                                    githubError = nil
                                    manifest.githubLastSyncAt = now
                                    manifest.baselineSeededScopes.insert(scopeKey)
                                    if syncClosedArchive { closedArchiveLoadedForScope.insert(scopeKey) }
                                }
                            case .failure(let error):
                                if !(error is CancellationError) {
                                    Self.logger.error(
                                        "GitHub sync failed: \(error.localizedDescription, privacy: .public)")
                                    githubError = error.localizedDescription
                                    firstErrorMessage = firstErrorMessage ?? error.localizedDescription
                                }
                            }
                        }

                    case .ado(let orgConfig, let outcome):
                        let expectedGen = orgGens[orgConfig.id, default: 0]
                        guard adoOrgGenerations[orgConfig.id, default: 0] == expectedGen,
                            manifest.adoOrganizations.contains(where: { $0.id == orgConfig.id })
                        else {
                            continue
                        }

                        switch outcome {
                        case .success(let payload):
                            if let idx = manifest.adoOrganizations.firstIndex(where: {
                                $0.id == payload.updatedConfig.id
                            }) {
                                manifest.adoOrganizations[idx] = payload.updatedConfig
                            }
                            let scopeKey = AppManifest.adoBaselineScope(organizationID: orgConfig.id)
                            let isInitialBaseline = !manifest.baselineSeededScopes.contains(scopeKey)
                            let persisted = await reconcileRemoteBatch(
                                provider: .azureDevOps,
                                organizationFilter: orgConfig.organization,
                                openBatch: payload.openBatch,
                                closedArchiveItems: payload.closedArchiveItems,
                                isInitialBaseline: isInitialBaseline,
                                expectedGeneration: { [weak self] in
                                    self?.adoOrgGenerations[orgConfig.id, default: 0] == expectedGen
                                        && self?.manifest.adoOrganizations.contains(where: { $0.id == orgConfig.id })
                                            == true
                                },
                                at: now
                            )
                            if persisted && adoOrgGenerations[orgConfig.id, default: 0] == expectedGen {
                                succeededAny = true
                                adoOrgErrors[orgConfig.id] = nil
                                manifest.adoOrgLastSyncAt[orgConfig.id] = now
                                manifest.baselineSeededScopes.insert(scopeKey)
                                if syncClosedArchive { closedArchiveLoadedForScope.insert(scopeKey) }
                            }
                        case .failure(let error):
                            if !(error is CancellationError) {
                                Self.logger.error(
                                    "ADO org \(orgConfig.organization, privacy: .public) sync failed: \(error.localizedDescription, privacy: .public)"
                                )
                                adoOrgErrors[orgConfig.id] = error.localizedDescription
                                firstErrorMessage = firstErrorMessage ?? error.localizedDescription
                            }
                        }
                    case .adapter(let descriptor, let result):
                        switch result {
                        case .success(let batch):
                            do {
                                _ = try await ingestSignals(
                                    batch.signals,
                                    snapshot: AdapterSnapshot(
                                        descriptor: descriptor,
                                        batch: batch,
                                        refreshGeneration: currentRefreshGen
                                    ),
                                    at: now
                                )
                                guard refreshGeneration == currentRefreshGen else { continue }
                                adapterErrors[descriptor.sourceID] = nil
                                adapterLastSyncAt[descriptor.sourceID] = now
                                succeededAny = true
                            } catch {
                                if !(error is CancellationError) {
                                    adapterErrors[descriptor.sourceID] = error.localizedDescription
                                    firstErrorMessage = firstErrorMessage ?? error.localizedDescription
                                }
                            }
                        case .failure(let error):
                            if !(error is CancellationError) {
                                adapterErrors[descriptor.sourceID] = error.localizedDescription
                                firstErrorMessage = firstErrorMessage ?? error.localizedDescription
                            }
                        }
                    }
                    if refreshGeneration == currentRefreshGen {
                        persistManifest()
                        reconcilePresentation(cause: userInitiated ? .userRefresh : .backgroundSync)
                        syncActingTicker()
                    }
                }
            }

            guard refreshGeneration == currentRefreshGen else { return }

            let now = Date()
            if let firstErrorMessage, !succeededAny {
                refreshState = .failed(firstErrorMessage)
            } else {
                refreshState = .loaded(now)
            }
            persistManifest()
            reconcilePresentation(cause: userInitiated ? .userRefresh : .backgroundSync)
            syncActingTicker()
        }
    }

    private enum SourceRefreshOutcome: Sendable {
        case github(Result<GitHubSyncPayload, Error>?)
        case ado(AzureDevOpsOrgConfig, Result<ADOOrgSyncPayload, Error>)
        case adapter(SourceDescriptor, Result<SourceSyncBatch, Error>)
    }

    private struct GitHubSyncPayload: Sendable {
        let openBatch: RemoteSyncBatch
        let closedArchiveItems: [RemoteWorkItem]
        let refreshedAccount: GitHubAccount?
    }

    private struct ADOOrgSyncPayload: Sendable {
        let updatedConfig: AzureDevOpsOrgConfig
        let openBatch: RemoteSyncBatch
        let closedArchiveItems: [RemoteWorkItem]
    }

    private func fetchGitHubOutcome(
        account: GitHubAccount?,
        includeClosedArchive: Bool,
        knownHydratedAtByID: [String: Date]
    ) async -> Result<GitHubSyncPayload, Error>? {
        guard let account else { return nil }
        do {
            let credential = try githubSession.credential(accountID: account.id)
            let (openBatch, refreshedAccount, activeToken) = try await fetchGitHubBatchWithRetry(
                account: account,
                credential: credential,
                state: .open,
                knownHydratedAtByID: knownHydratedAtByID
            )
            var closedItems: [RemoteWorkItem] = []
            if includeClosedArchive {
                let closedBatch = try await githubClient.syncWorkItems(
                    accessToken: activeToken,
                    state: .closed,
                    knownHydratedAtByID: knownHydratedAtByID
                )
                closedItems = closedBatch.items
            }
            return .success(
                GitHubSyncPayload(
                    openBatch: openBatch,
                    closedArchiveItems: closedItems,
                    refreshedAccount: refreshedAccount
                ))
        } catch {
            return .failure(error)
        }
    }

    private func fetchADOOutcome(
        organization orgConfig: AzureDevOpsOrgConfig,
        includeClosedArchive: Bool
    ) async -> Result<ADOOrgSyncPayload, Error> {
        do {
            let (updated, openBatch) = try await adoSession.syncPullRequests(
                orgConfig: orgConfig,
                state: .open
            )
            var closedItems: [RemoteWorkItem] = []
            if includeClosedArchive {
                let (_, closedBatch) = try await adoSession.syncPullRequests(
                    orgConfig: updated,
                    state: .closed
                )
                closedItems = closedBatch.items
            }
            return .success(
                ADOOrgSyncPayload(
                    updatedConfig: updated,
                    openBatch: openBatch,
                    closedArchiveItems: closedItems
                ))
        } catch {
            return .failure(error)
        }
    }

    private func fetchAdapterOutcome(
        _ adapter: any WorkSourceAdapter
    ) async -> Result<SourceSyncBatch, Error> {
        do {
            let descriptor = adapter.descriptor
            guard descriptor.capabilities.contains(.poll),
                !descriptor.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !descriptor.sourceID.contains("::"),
                sourceAdapters.filter({
                    $0.descriptor.sourceID.caseInsensitiveCompare(descriptor.sourceID) == .orderedSame
                }).count == 1
            else {
                throw SourceAdapterError.invalidBatch(descriptor.sourceID)
            }
            let watermarks = Dictionary(
                uniqueKeysWithValues:
                    tasks
                    .filter {
                        $0.source == .external
                            && $0.sourceID.caseInsensitiveCompare(descriptor.sourceID) == .orderedSame
                    }
                    .compactMap { task in task.hydratedRemoteUpdatedAt.map { (task.id, $0) } })
            let prefix = "\(descriptor.sourceID.lowercased())::"
            let knownIDs = try await graphStore.knownExternalEventIDs(provider: .external).filter {
                $0.hasPrefix(prefix)
            }
            return .success(try await adapter.poll(watermarks: watermarks, knownExternalEventIDs: knownIDs))
        } catch {
            return .failure(error)
        }
    }

    /// Never mutates `manifest` directly; returns `refreshedAccount` so the caller checks `githubGeneration` first!
    private func fetchGitHubBatchWithRetry(
        account: GitHubAccount,
        credential: GitHubCredential,
        state: AssignedItemState,
        knownHydratedAtByID: [String: Date]
    ) async throws -> (batch: RemoteSyncBatch, refreshedAccount: GitHubAccount?, activeToken: String) {
        do {
            let batch = try await githubClient.syncWorkItems(
                accessToken: credential.accessToken,
                state: state,
                knownHydratedAtByID: knownHydratedAtByID
            )
            return (batch, nil, credential.accessToken)
        } catch GitHubServiceError.authenticationRequired {
            let refreshed = try await githubSession.reconnectFromGitHubCLI(
                expectedAccountID: account.id,
                expectedLogin: account.login
            )
            let batch = try await githubClient.syncWorkItems(
                accessToken: refreshed.credential.accessToken,
                state: state,
                knownHydratedAtByID: knownHydratedAtByID
            )
            return (batch, refreshed.account, refreshed.credential.accessToken)
        }
    }

    /// Reconciles one provider (or one ADO organization) atomically. Returns `true` ONLY when SQLite persistence succeeded.
    /// It runs inside the mutation gate, so no other sync, API ingestion, or reset overlaps it.
    private func reconcileRemoteBatch(
        provider: WorkSource,
        organizationFilter: String?,
        openBatch: RemoteSyncBatch,
        closedArchiveItems: [RemoteWorkItem],
        isInitialBaseline: Bool,
        expectedGeneration: () -> Bool,
        at now: Date
    ) async -> Bool {
        let startedRefreshGeneration = refreshGeneration
        return await runSerializedMutation { () async -> Bool in
            // Earlier writes land first, so the stored event IDs are complete.
            await writeChain?.value
            let knownEventIDs: Set<String>
            do {
                knownEventIDs = try await graphStore.knownExternalEventIDs(provider: provider)
            } catch {
                graphStoreError = error.localizedDescription
                return false
            }

            // Strict post-await generation check before ANY state mutation!
            guard expectedGeneration(), refreshGeneration == startedRefreshGeneration else { return false }

            let matchesScope: (WorkTask) -> Bool = { task in
                guard task.source == provider else { return false }
                if let org = organizationFilter {
                    return task.organization?.caseInsensitiveCompare(org) == .orderedSame
                }
                return true
            }

            // No await below until the save starts, so the outputs come from the live tasks.
            let originals = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var existingByID = Dictionary(
                uniqueKeysWithValues: tasks.filter(matchesScope).map { ($0.id, $0) }
            )
            var outputs: [AutodoTransitionOutput] = []
            var seenOpenRemoteIDs = Set<String>()
            var closedTaskIDs = Set<String>()

            for remote in openBatch.items {
                seenOpenRemoteIDs.insert(remote.canonicalID)
                if let existing = existingByID[remote.canonicalID] {
                    let output = AutodoStateMachine.reconcile(
                        existing: existing,
                        knownExternalEventIDs: knownEventIDs,
                        remote: remote,
                        rolesAreComplete: openBatch.isCompleteSnapshot,
                        at: now
                    )
                    outputs.append(output)
                    existingByID[remote.canonicalID] = output.task
                    if output.task.lifecycle == .done { closedTaskIDs.insert(output.task.id) }
                } else {
                    let seeded = AutodoStateMachine.seedRemoteTask(
                        from: remote,
                        isInitialBaseline: isInitialBaseline,
                        at: now
                    )
                    outputs.append(seeded)
                    existingByID[remote.canonicalID] = seeded.task
                }
            }

            // Merge additive closed archive items without interfering with open-item detection
            for remote in closedArchiveItems where !seenOpenRemoteIDs.contains(remote.canonicalID) {
                if let existing = existingByID[remote.canonicalID] {
                    let output = AutodoStateMachine.reconcile(
                        existing: existing,
                        knownExternalEventIDs: knownEventIDs,
                        remote: remote,
                        at: now
                    )
                    outputs.append(output)
                    existingByID[remote.canonicalID] = output.task
                } else {
                    let seeded = AutodoStateMachine.seedRemoteTask(
                        from: remote,
                        isInitialBaseline: true,
                        at: now
                    )
                    outputs.append(seeded)
                    existingByID[remote.canonicalID] = seeded.task
                }
                closedTaskIDs.insert(remote.canonicalID)
            }

            // An open item that a COMPLETE open snapshot no longer lists left the scope. The source did not say that it closed.
            if openBatch.isCompleteSnapshot {
                for (id, existing) in existingByID where !seenOpenRemoteIDs.contains(id) && existing.remoteState == .open && existing.lifecycle != .done {
                    if case .success(let left) = AutodoStateMachine.transition(
                        existing,
                        on: .remoteOutOfScope(at: now)
                    ) {
                        outputs.append(left)
                        existingByID[id] = left.task
                        closedTaskIDs.insert(id)
                    }
                }
            }

            // Persist atomically through the serialized SQLite write chain BEFORE advancing timestamps or memory
            let outputsToSave = outputs
            let (writeSucceeded, locallyMutatedTaskIDs) = await trackingLocalMutations {
                await performSerializedGraphWrite { [graphStore] in
                    try await graphStore.saveTransitions(outputsToSave)
                }
            }
            // A newer refresh can start during a save. Keep committed activity unless its source owner changed.
            guard writeSucceeded, expectedGeneration() else { return false }

            // Prune closed/done items from the single pin owner (`manifest.pinnedItemIDs`)
            let appliedClosedTaskIDs = closedTaskIDs.subtracting(locallyMutatedTaskIDs)
            if !appliedClosedTaskIDs.isEmpty {
                manifest.pinnedItemIDs.removeAll { appliedClosedTaskIDs.contains($0) }
            }
            // A task that a local command changed during the save keeps its live state.
            mergeSavedTransitions(outputs, locallyMutatedTaskIDs: locallyMutatedTaskIDs, originals: originals)
            if !canEnterFocusOnly { focusOnlyMode = false }
            if let summary = try? await graphStore.todayWorkSummary(now: now), expectedGeneration() {
                todaySummary = summary
            }
            if let counts = try? await graphStore.itemCounts(), expectedGeneration() {
                itemCounts = counts
            }
            return refreshGeneration == startedRefreshGeneration
        }
    }

    // MARK: - Filters (DP1 Pure Local View Predicate) & Preferences

    func updateFilters(_ newFilters: AssignedItemFilters) {
        var sanitized = newFilters
        if let organization = sanitized.organization,
           let repository = sanitized.repository,
           !repository.lowercased().hasPrefix("\(organization.lowercased())/") {
            sanitized.repository = nil
        }
        recordUndo("Filter: \(sanitized.summary)") {
            applyFilters(sanitized)
        }
    }

    private func applyFilters(_ filters: AssignedItemFilters) {
        let needsClosedArchive = filters.state != .open && hasConnectedRemoteSource && !allConnectedScopesHaveClosedArchive
        manifest.filters = filters
        persistManifest()
        reconcilePresentation(cause: .filterOrSourceChange)
        // Only trigger an additive closed-archive fetch if user explicitly views Closed/All and hasn't loaded closed items yet
        if needsClosedArchive {
            refresh(userInitiated: true)
        }
    }

    private var allConnectedScopesHaveClosedArchive: Bool {
        if let gh = manifest.githubAccount,
           !closedArchiveLoadedForScope.contains(AppManifest.githubBaselineScope(accountID: gh.id)) {
            return false
        }
        for org in manifest.adoOrganizations {
            if !closedArchiveLoadedForScope.contains(AppManifest.adoBaselineScope(organizationID: org.id)) {
                return false
            }
        }
        return true
    }

    func setSourceFilter(_ source: WorkSourceFilter) {
        var next = manifest.filters
        next.source = source
        updateFilters(next)
    }

    func setKindFilter(_ kind: AssignedItemKindFilter) {
        var next = manifest.filters
        next.kind = kind
        updateFilters(next)
    }

    func setRoleFilter(_ role: ParticipationRoleFilter) {
        var next = manifest.filters
        next.role = role
        updateFilters(next)
    }

    func setOrganization(_ organization: String?) {
        var next = manifest.filters
        next.organization = organization
        updateFilters(next)
    }

    func setRepository(_ repository: String?) {
        var next = manifest.filters
        next.repository = repository
        updateFilters(next)
    }

    func setIssueType(_ issueType: String?) {
        var next = manifest.filters
        next.issueType = issueType
        updateFilters(next)
    }

    func setState(_ state: AssignedItemState) {
        var next = manifest.filters
        next.state = state
        updateFilters(next)
    }

    func setLabel(_ label: String, selected: Bool) {
        var next = manifest.filters
        if selected {
            if !next.labels.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) {
                next.labels.append(label)
            }
        } else {
            next.labels.removeAll { $0.caseInsensitiveCompare(label) == .orderedSame }
        }
        next.labels.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        updateFilters(next)
    }

    func clearFilterDimension(_ dimension: ActiveFilterDimension) {
        updateFilters(dimension.applyingClear(to: manifest.filters))
    }

    func clearFilters() {
        recordUndo("Reset filters") {
            searchQuery = ""
            applyFilters(.initial)
        }
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        manifest.preferences.refreshInterval = interval
        persistManifest()
        restartPeriodicRefresh()
    }

    func setAppearance(_ appearance: AppAppearance) {
        manifest.preferences.appearance = appearance
        persistManifest()
    }

    func setTextSize(_ textSize: TextSizePreference) {
        manifest.preferences.textSize = textSize
        persistManifest()
    }

    /// The upper bound never drops below the lower bound.
    func setDeferWindow(minHours: Int, maxHours: Int) {
        let lowerHours = max(0, minHours)
        manifest.preferences.deferMinHours = lowerHours
        manifest.preferences.deferMaxHours = max(lowerHours, maxHours)
        persistManifest()
    }

    func clearError() {
        manifestError = nil
        graphStoreError = nil
        actionError = nil
        githubError = nil
        adoOrgErrors = [:]
        adapterErrors = [:]
        if case .failed = refreshState {
            refreshState = .idle
        }
    }

    /// Backs up the local database, then resets the saved settings and the database to a clean state.
    /// Returns `false` when the reset stopped. A failed backup stops it before anything is wiped.
    @discardableResult
    func resetSavedState() async -> Bool {
        await awaitInitialLoad()
        return await runSerializedMutation { () async -> Bool in
            // The backup must hold every write that the app accepted.
            await flushPendingWrites()

            // A database in memory has no file to back up.
            let databasePath = await graphStore.databasePath()
            if databasePath != ":memory:" {
                do {
                    try await graphStore.backup(toFilePath: Self.backupFilePath(besides: databasePath, at: Date()))
                } catch {
                    manifestError = "Reset stopped. GADHD could not back up the local database, so it kept all data. \(error.localizedDescription)"
                    return false
                }
            }

            do {
                try await graphStore.clearAll()
            } catch {
                manifestError = "Reset stopped. GADHD could not clear the local database, so it kept the settings. \(error.localizedDescription)"
                return false
            }
            let resetManifest = AppManifest.initial
            do {
                try manifestStore.reset(resetManifest)
            } catch {
                manifestError = "GADHD cleared the local database but could not reset the settings. \(error.localizedDescription)"
                return false
            }

            refreshTask?.cancel()
            githubConnectionTask?.cancel()
            adoConnectionTask?.cancel()
            refreshGeneration += 1
            githubGeneration += 1
            for key in adoOrgGenerations.keys {
                adoOrgGenerations[key, default: 0] += 1
            }
            manifest = resetManifest
            tasks = []
            workspaceBindings = []
            undoHistory.clear()
            todaySummary = .empty
            itemCounts = [:]
            pendingAgentActions = []
            agentAuditLog = []
            mergeUndoNotice = nil
            lastPersistedAgentUseByID = [:]
            selectedItemID = nil
            searchQuery = ""
            focusOnlyMode = false
            githubError = nil
            adoOrgErrors = [:]
            adapterErrors = [:]
            adapterLastSyncAt = [:]
            manifestError = nil
            graphStoreError = nil
            actionError = nil
            refreshState = .idle
            githubConnectionState = .idle
            adoConnectionState = .idle
            closedArchiveLoadedForScope = []
            allowsStateWrites = true
            requiresStateReset = false
            reconcilePresentation(cause: .filterOrSourceChange)
            restartPeriodicRefresh()
            syncActingTicker()
            // The reset restores the default API settings. A running API follows them.
            if apiRequestedPort != nil {
                startLocalAPI(port: configuredLocalAPIPort)
            }
            return true
        }
    }

    /// A file next to the database, such as `graph-backup-2026-12-10T14-30-38-<UUID>.sqlite`.
    private static func backupFilePath(besides databasePath: String, at date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime]
        let timestamp = formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
        return URL(fileURLWithPath: databasePath)
            .deletingLastPathComponent()
            .appendingPathComponent("graph-backup-\(timestamp)-\(UUID().uuidString).sqlite")
            .path
    }

    // MARK: - Private Serialized Persistence & Helpers

    private func reconcilePresentation(cause: PresentationUpdateCause) {
        presentation.reconcile(incoming: visibleTasks, allItems: tasks, cause: cause)
    }

    private func applyLocalTransitions(_ outputs: [AutodoTransitionOutput]) {
        guard !outputs.isEmpty else { return }
        mergeTransitions(outputs)

        enqueueGraphWrite { [weak self, graphStore] in
            try await graphStore.saveTransitions(outputs)
            let summary = try await graphStore.todayWorkSummary(now: Date())
            let counts = try await graphStore.itemCounts()
            await MainActor.run {
                self?.todaySummary = summary
                self?.itemCounts = counts
            }
        }
    }

    /// Puts the outputs into the in-memory list and shows them at once.
    private func mergeTransitions(_ outputs: [AutodoTransitionOutput]) {
        for output in outputs {
            if let idx = tasks.firstIndex(where: { $0.id == output.task.id }) {
                tasks[idx] = output.task
            } else {
                tasks.append(output.task)
            }
        }
        tasks = AutodoStateMachine.sortTasks(tasks, pinnedIDs: pinnedSet)
        reconcilePresentation(cause: .localAction)
    }

    /// Puts outputs that the store already saved into the live task list. The caller shows them.
    /// Local commands keep their sessions. New remote activity and metadata remain in memory and on disk.
    private func mergeSavedTransitions(
        _ outputs: [AutodoTransitionOutput],
        locallyMutatedTaskIDs: Set<String>,
        originals: [String: WorkTask]
    ) {
        var savedByID: [String: WorkTask] = [:]
        for output in outputs {
            savedByID[output.task.id] = output.task
        }
        var liveByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var correctionOutputs: [AutodoTransitionOutput] = []
        for (taskID, saved) in savedByID where !locallyMutatedTaskIDs.contains(taskID) {
            liveByID[taskID] = saved
        }
        for taskID in locallyMutatedTaskIDs {
            guard var live = liveByID[taskID], let saved = savedByID[taskID],
                let original = originals[taskID]
            else { continue }
            func merge<Value: Equatable>(_ keyPath: WritableKeyPath<WorkTask, Value>) {
                if saved[keyPath: keyPath] != original[keyPath: keyPath] {
                    live[keyPath: keyPath] = saved[keyPath: keyPath]
                }
            }
            merge(\.title)
            merge(\.url)
            merge(\.repository)
            merge(\.organization)
            merge(\.project)
            merge(\.repositoryOwnerKind)
            merge(\.roles)
            merge(\.reviewStatus)
            merge(\.labels)
            merge(\.people)
            merge(\.issueType)
            merge(\.parent)
            merge(\.headerFingerprint)
            merge(\.remoteState)
            live.remoteUpdatedAt = max(live.remoteUpdatedAt, saved.remoteUpdatedAt)
            live.hydratedRemoteUpdatedAt = saved.hydratedRemoteUpdatedAt
            live.needsBaselineHydration = saved.needsBaselineHydration
            live.baselineActivityCutoffAt = saved.baselineActivityCutoffAt
            if let activity = saved.latestActivity,
                live.latestActivity == nil || activity.occurredAt >= live.latestActivity!.occurredAt
            {
                live.latestActivity = activity
            }
            if let mine = saved.lastMyActivityAt {
                live.lastMyActivityAt = max(live.lastMyActivityAt ?? mine, mine)
            }
            if let other = saved.lastOtherActivityAt,
                live.lastOtherActivityAt == nil || other >= live.lastOtherActivityAt!
            {
                live.lastOtherActivityAt = other
                live.lastOtherActorLogin = saved.lastOtherActorLogin
            }
            if let attention = saved.attention, attention != original.attention,
                live.lifecycle != .forgotten, live.lifecycle != .done
            {
                live.attention = attention
                live.rankTimestamp = max(live.rankTimestamp, attention.occurredAt)
                if live.lifecycle == .deferred {
                    live.lifecycle = .idle
                    live.deferUntil = nil
                }
            }
            if saved.lifecycle == .done, original.lifecycle != .done {
                let endedAt = outputs.lazy.filter { $0.task.id == taskID }
                    .flatMap(\.graphEvents)
                    .filter { $0.eventType == "remote_closed" || $0.eventType == "remote_out_of_scope" }
                    .map(\.occurredAt).max() ?? saved.remoteUpdatedAt
                let event: AutodoEvent =
                    saved.remoteState == .open
                    ? .remoteOutOfScope(at: endedAt)
                    : .remoteClosed(state: saved.remoteState, at: endedAt)
                if case .success(let output) = AutodoStateMachine.transition(live, on: event) {
                    live = output.task
                    correctionOutputs.append(output)
                }
            }
            liveByID[taskID] = live
        }
        tasks = AutodoStateMachine.sortTasks(Array(liveByID.values), pinnedIDs: pinnedSet)
        let hiddenIDs = Set(tasks.filter { $0.lifecycle == .done || $0.lifecycle == .forgotten }.map(\.id))
        if !hiddenIDs.isDisjoint(with: manifest.pinnedItemIDs) {
            manifest.pinnedItemIDs.removeAll { hiddenIDs.contains($0) }
            persistManifest()
        }

        var liveSnapshots: [String: WorkTask?] = [:]
        for taskID in locallyMutatedTaskIDs.intersection(savedByID.keys) {
            if let live = liveByID[taskID] {
                liveSnapshots.updateValue(live, forKey: taskID)
            }
        }
        guard !liveSnapshots.isEmpty else { return }
        let snapshots = liveSnapshots
        let corrections = correctionOutputs
        enqueueGraphWrite { [graphStore] in
            try await graphStore.saveTransitions(corrections)
            try await graphStore.restoreState(
                taskSnapshots: snapshots,
                lineSnapshots: [],
                softDeletedTaskIDs: [],
                bindingSnapshots: [:]
            )
        }
    }

    /// Counts one local command. While a save is tracked, it also records the tasks that the command changed.
    private func noteLocalMutation(taskIDs: Set<String> = []) {
        localMutationRevision += 1
        locallyMutatedTaskIDsSinceSync?.formUnion(taskIDs)
    }

    /// Runs `operation` and returns the IDs of the tasks that local commands changed while it waited.
    /// The caller builds the outputs without an await and then calls this, so no command runs in between.
    private func trackingLocalMutations<Value>(
        _ operation: () async throws -> Value
    ) async rethrows -> (value: Value, mutatedTaskIDs: Set<String>) {
        let startRevision = localMutationRevision
        locallyMutatedTaskIDsSinceSync = []
        defer { locallyMutatedTaskIDsSinceSync = nil }
        let value = try await operation()
        let mutatedTaskIDs = localMutationRevision == startRevision ? [] : (locallyMutatedTaskIDsSinceSync ?? [])
        return (value, mutatedTaskIDs)
    }

    /// Runs `operation` after every earlier gated operation ended, so two of them never overlap.
    /// Sync, API ingestion, and reset each read the stored event IDs and then save. Two at once would read stale IDs.
    private func runSerializedMutation<Value>(_ operation: () async throws -> Value) async rethrows -> Value {
        let previous = mutationGate
        let (releases, release) = AsyncStream.makeStream(of: Void.self)
        mutationGate = Task { for await _ in releases {} }
        defer { release.finish() }
        await previous?.value
        return try await operation()
    }

    /// FIFO serialized graph write queue (Fix §4.2): guarantees SQLite mutations execute in exact UI order
    /// and never swallow errors silently.
    private func enqueueGraphWrite(_ operation: @escaping @Sendable () async throws -> Void) {
        _ = appendGraphWrite(operation)
    }

    /// Awaits a serialized graph write operation and returns whether it succeeded.
    private func performSerializedGraphWrite(
        _ operation: @escaping @Sendable () async throws -> Void
    ) async -> Bool {
        do {
            try await performThrowingSerializedGraphWrite(operation)
            return true
        } catch {
            return false
        }
    }

    /// Awaits a serialized graph write operation and throws its error. A failed write also shows in `graphStoreError`.
    private func performThrowingSerializedGraphWrite<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await appendGraphWrite(operation).value
    }

    /// Puts the operation at the end of `writeChain` before it returns, so the order of the calls is the order of the writes.
    private func appendGraphWrite<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) -> Task<Value, any Error> {
        let previous = writeChain
        let operationTask = Task<Value, any Error> { [weak self] in
            await previous?.value
            do {
                let value = try await operation()
                if self?.graphStoreError?.hasPrefix("Local database could not open") != true {
                    self?.graphStoreError = nil
                }
                return value
            } catch {
                self?.graphStoreError = error.localizedDescription
                throw error
            }
        }
        writeChain = Task { _ = await operationTask.result }
        return operationTask
    }

    private func restartPeriodicRefresh() {
        periodicRefreshTask?.cancel()
        let interval = manifest.preferences.refreshInterval
        guard interval != .off, !launchConfig.disableRemoteSync else { return }

        periodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(interval.rawValue * 60))
                } catch {
                    return
                }
                self?.refresh(userInitiated: false)
            }
        }
    }

    private func syncActingTicker() {
        activeTimerTask?.cancel()
        activeTimerTask = nil
        guard actingTask != nil else { return }
        clockNow = Date()
        activeTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                } catch {
                    return
                }
                self?.clockNow = Date()
            }
        }
    }

    private func persistManifest() {
        guard allowsStateWrites else {
            manifestError = "Saved settings cannot be read. Open General Settings to reset them."
            return
        }
        do {
            try manifestStore.save(manifest)
            manifestError = nil
        } catch {
            manifestError = error.localizedDescription
        }
    }
}

extension GADHDAppModel: AgentCommandPort {
    var agentTasks: [WorkTask] { tasks }
    var agentCounts: [String: ItemCounts] { itemCounts }

    func agentMetadata(
        forTaskIDs taskIDs: [String]
    ) async throws -> [String: ItemMetadataBundle] {
        try await graphStore.itemMetadata(forTaskIDs: taskIDs)
    }

    func agentLines(forTaskID taskID: String) async throws -> [AutodoLine] {
        try await graphStore.sessionHistory(forTaskID: taskID)
    }

    func agentRecentEvents(
        forTaskID taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] {
        try await graphStore.recentAgentEvents(taskID: taskID, limit: limit)
    }

    func agentEventExists(
        agentID: String,
        key: String
    ) async throws -> Bool {
        try await graphStore.agentEventExists(
            agentID: agentID,
            idempotencyKey: key
        )
    }

    func agentPendingAction(
        agentID: String,
        operation: AgentOperation,
        at now: Date
    ) -> PendingAgentAction? {
        purgeExpiredPendingAgentActions(at: now)
        return pendingAgentActions.first {
            $0.agentID == agentID && $0.operation == operation
        }
    }

    func queueAgentPendingAction(
        _ action: PendingAgentAction
    ) -> PendingAgentAction {
        purgeExpiredPendingAgentActions(at: agentClock())
        pendingAgentActions.append(action)
        if pendingAgentActions.count > 20 {
            pendingAgentActions.removeFirst(pendingAgentActions.count - 20)
        }
        return action
    }

    func executeAgentOperation(
        _ operation: AgentOperation,
        agentID: String,
        at now: Date
    ) async throws -> GraphEventAppendResult {
        try await runSerializedMutation { () async throws -> GraphEventAppendResult in
            await writeChain?.value
            guard let currentGrant = manifest.agents.first(where: { $0.id == agentID }) else {
                throw AgentOperationError.grantRevoked
            }
            guard !currentGrant.isRevoked else {
                throw AgentOperationError.grantRevoked
            }
            guard currentGrant.scopes.contains(operation.scope) else {
                throw AgentOperationError.scopeDenied(operation.scope)
            }
            guard let key = operation.idempotencyKey else {
                throw AgentOperationError.invalidArgument(
                    "This operation needs an idempotency key."
                )
            }
            if try await graphStore.agentEventExists(
                agentID: agentID,
                idempotencyKey: key
            ) {
                return .duplicate
            }

            let result: GraphEventAppendResult
            switch operation {
            case .recordWork(let itemId, _, let bundle):
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.appendAgentEvent(
                        taskID: itemId,
                        eventType: .work,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: bundle,
                        summary: bundle.summary ?? "Agent recorded work.",
                        at: now
                    )
                }
            case .attachMetadata(let itemId, _, let bundle):
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.appendAgentEvent(
                        taskID: itemId,
                        eventType: .attach,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: bundle,
                        summary: bundle.summary ?? "Agent attached metadata.",
                        at: now
                    )
                }
            case .act, .unAct, .defer, .forget, .unforget, .done, .reopen:
                let outputs = try agentLifecycleOutputs(
                    for: operation,
                    agentID: agentID,
                    at: now
                )
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.saveAgentTransitions(
                        outputs,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: nil
                    )
                }
                if result == .appended {
                    let summary = operation.toolName
                        .replacingOccurrences(of: "gadhd_", with: "")
                        .replacingOccurrences(of: "_", with: " ")
                    recordUndo(
                        "Agent \(summary): \(agentTitle(for: operation))",
                        transitions: outputs,
                        ownsAttentionChange: operation.scope == .lifecycle
                            && operation.toolName == "gadhd_act",
                        at: now
                    ) {
                        applyAgentLifecycleState(
                            for: operation,
                            outputs: outputs
                        )
                    }
                    selectedItemID = operation.itemID
                    syncActingTicker()
                }
            case .merge, .release, .makeLead:
                let undoNotice = agentMergeUndoNotice(for: operation)
                let outputs = try agentMergeOutputs(
                    for: operation,
                    agentID: agentID,
                    at: now
                )
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.saveAgentTransitions(
                        outputs,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: nil
                    )
                }
                if result == .appended {
                    let action = operation.toolName
                        .dropFirst("gadhd_".count)
                    recordUndo(
                        "Agent \(action): \(agentTitle(for: operation))",
                        transitions: outputs,
                        at: now
                    ) {
                        mergeTransitions(outputs)
                    }
                    if let undoNotice {
                        setMergeUndoNotice(undoNotice)
                    }
                    selectedItemID = operation.itemID
                    syncActingTicker()
                }
            case .pin(let itemId, _), .unpin(let itemId, _):
                let eventType: AgentEventType = operation.toolName == "gadhd_pin"
                    ? .pin
                    : .unpin
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.appendAgentEvent(
                        taskID: itemId,
                        eventType: eventType,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: nil,
                        summary: eventType == .pin
                            ? "Agent pinned item."
                            : "Agent unpinned item.",
                        at: now
                    )
                }
                if result == .appended {
                    if eventType == .pin {
                        pin(itemID: itemId)
                    } else {
                        unpin(itemID: itemId)
                    }
                }
            case .undo, .redo:
                let isUndo = operation.toolName == "gadhd_undo"
                guard let taskID = agentHistoryItemID(forUndo: isUndo) else {
                    throw AgentOperationError.unavailable(
                        isUndo
                            ? "There is no app action to undo for an item."
                            : "There is no app action to redo for an item."
                    )
                }
                result = try await performThrowingSerializedGraphWrite { [graphStore] in
                    try await graphStore.appendAgentEvent(
                        taskID: taskID,
                        eventType: isUndo ? .undo : .redo,
                        agentID: agentID,
                        idempotencyKey: key,
                        metadata: nil,
                        summary: isUndo
                            ? "Agent undid an action."
                            : "Agent redid an action.",
                        at: now
                    )
                }
                if result == .appended {
                    if isUndo {
                        undo()
                    } else {
                        redo()
                    }
                    await flushPendingWrites()
                }
            case .listItems, .getItem, .readCounts:
                throw AgentOperationError.invalidArgument(
                    "A read operation cannot be executed as a write."
                )
            }

            if result == .appended {
                itemCounts = try await graphStore.itemCounts()
                todaySummary = try await graphStore.todayWorkSummary(now: now)
            }
            return result
        }
    }

    private func agentLifecycleOutputs(
        for operation: AgentOperation,
        agentID: String,
        at now: Date
    ) throws -> [AutodoTransitionOutput] {
        guard let itemID = operation.itemID,
              let task = tasks.first(where: { $0.id == itemID })
        else {
            throw AgentOperationError.itemNotFound(operation.itemID ?? "")
        }
        let actor = CommandActor.agent(id: agentID)

        if case .act = operation {
            do {
                let outputs = try AutodoStateMachine.act(
                    on: itemID,
                    allTasks: tasks,
                    at: now,
                    actor: actor
                ).get()
                guard outputs.last?.graphEvents.isEmpty == false else {
                    throw AgentOperationError.unavailable(
                        "The item cannot start acting in its current state."
                    )
                }
                return outputs.enumerated().map { index, output in
                    guard index < outputs.count - 1 else { return output }
                    return AutodoTransitionOutput(
                        task: output.task,
                        sealedLines: output.sealedLines,
                        createdLines: output.createdLines,
                        supersededEdges: output.supersededEdges,
                        graphEvents: []
                    )
                }
            } catch {
                throw AgentOperationError.unavailable(
                    "The item cannot start acting in its current state."
                )
            }
        }

        let event: AutodoEvent
        switch operation {
        case .unAct:
            event = .unAct(at: now)
        case .defer:
            let delay = deferDelayProvider.nextDelaySeconds(
                minHours: manifest.preferences.deferMinHours,
                maxHours: manifest.preferences.deferMaxHours
            )
            event = .deferWork(until: now.addingTimeInterval(delay), at: now)
        case .forget:
            event = .forget(at: now)
        case .unforget:
            event = .unforget(at: now)
        case .done:
            event = .done(at: now)
        case .reopen:
            event = .reopen(at: now)
        default:
            throw AgentOperationError.invalidArgument(
                "This operation is not a lifecycle action."
            )
        }
        switch AutodoStateMachine.transition(task, on: event, actor: actor) {
        case .success(let output):
            guard output.changes(task), !output.graphEvents.isEmpty else {
                throw AgentOperationError.unavailable(
                    "The item cannot complete this action in its current state."
                )
            }
            return [output]
        case .failure:
            throw AgentOperationError.unavailable(
                "The item cannot complete this action in its current state."
            )
        }
    }

    private func agentMergeOutputs(
        for operation: AgentOperation,
        agentID: String,
        at now: Date
    ) throws -> [AutodoTransitionOutput] {
        let actor = CommandActor.agent(id: agentID)
        switch operation {
        case .merge(let itemId, let leadId, _):
            guard var lower = tasks.first(where: { $0.id == itemId }) else {
                throw AgentOperationError.itemNotFound(itemId)
            }
            let forest: MergeForest
            do {
                forest = try MergeForest(tasks: tasks).merge(
                    lower: itemId,
                    lead: leadId
                )
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
            lower.mergedInto = forest.mergedInto[itemId]
            return [
                mergeOutput(
                    task: lower,
                    eventType: AgentEventType.merge.rawValue,
                    summary: "Merged item into lead.",
                    actor: actor,
                    at: now
                )
            ]
        case .release(let itemId, _):
            guard var lower = tasks.first(where: { $0.id == itemId }) else {
                throw AgentOperationError.itemNotFound(itemId)
            }
            let forest: MergeForest
            do {
                forest = try MergeForest(tasks: tasks).release(lower: itemId)
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
            lower.mergedInto = forest.mergedInto[itemId]
            return [
                mergeOutput(
                    task: lower,
                    eventType: AgentEventType.release.rawValue,
                    summary: "Released item from lead.",
                    actor: actor,
                    at: now
                )
            ]
        case .makeLead(let itemId, _):
            guard var member = tasks.first(where: { $0.id == itemId }),
                  let leadID = member.mergedInto,
                  var lead = tasks.first(where: { $0.id == leadID })
            else {
                throw AgentOperationError.mergeRejected(.notAMember)
            }
            let forest: MergeForest
            do {
                forest = try MergeForest(tasks: tasks).promote(
                    member: itemId,
                    lead: leadID
                )
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
            member.mergedInto = forest.mergedInto[itemId]
            lead.mergedInto = forest.mergedInto[leadID]
            return [
                mergeOutput(
                    task: member,
                    eventType: AgentEventType.promote.rawValue,
                    summary: "Made item the lead.",
                    actor: actor,
                    at: now
                ),
                AutodoTransitionOutput(
                    task: lead,
                    sealedLines: [],
                    createdLines: [],
                    supersededEdges: [],
                    graphEvents: []
                )
            ]
        default:
            throw AgentOperationError.invalidArgument(
                "This operation is not a merge action."
            )
        }
    }

    private func applyAgentLifecycleState(
        for operation: AgentOperation,
        outputs: [AutodoTransitionOutput]
    ) {
        mergeTransitions(outputs)
        if ["forget", "done"].contains(operation.toolName
            .replacingOccurrences(of: "gadhd_", with: "")
        ),
           let itemID = operation.itemID {
            manifest.pinnedItemIDs.removeAll { $0 == itemID }
            persistManifest()
        }
        if !canEnterFocusOnly {
            focusOnlyMode = false
        }
    }

    private func agentTitle(for operation: AgentOperation) -> String {
        operation.itemID.flatMap { itemID in
            tasks.first { $0.id == itemID }?.shortTitle
        } ?? "agent action"
    }

    private func agentMergeUndoNotice(for operation: AgentOperation) -> String? {
        switch operation {
        case .merge(let itemID, let leadID, _):
            guard let item = tasks.first(where: { $0.id == itemID }),
                  let lead = tasks.first(where: { $0.id == leadID })
            else {
                return nil
            }
            return "Merged \(itemReference(item)) into \(itemReference(lead))."
        case .release(let itemID, _):
            guard let item = tasks.first(where: { $0.id == itemID }),
                  let lead = item.mergedInto.flatMap({ leadID in
                      tasks.first { $0.id == leadID }
                  })
            else {
                return nil
            }
            return "Released \(itemReference(item)) from \(itemReference(lead))."
        case .makeLead(let itemID, _):
            guard let item = tasks.first(where: { $0.id == itemID }) else {
                return nil
            }
            return "Made \(itemReference(item)) the lead."
        default:
            return nil
        }
    }

    private func agentHistoryItemID(forUndo isUndo: Bool) -> String? {
        let entry: UndoHistoryEntry?
        if isUndo {
            entry = undoHistory.canUndo
                ? undoHistory.entries[undoHistory.cursor - 1]
                : nil
        } else {
            entry = undoHistory.canRedo
                ? undoHistory.entries[undoHistory.cursor]
                : nil
        }
        let taskIDs = isUndo
            ? entry?.delta.tasksAfter.keys
            : entry?.delta.tasksBefore.keys
        return taskIDs?.sorted().first
    }
}

/// Safe zero-crash in-memory fallback if both disk and `:memory:` SQLite ever fail to open.
private actor InMemoryFallbackGraphStore: GraphStoring {
    private var tasksByID: [String: WorkTask] = [:]
    private var bindingsByKey: [String: WorkspaceBinding] = [:]
    private var events: [AutodoGraphEventRecord] = []
    func loadTasks() async throws -> [WorkTask] { Array(tasksByID.values) }
    func saveTransition(_ output: AutodoTransitionOutput) async throws {
        tasksByID[output.task.id] = output.task
        events.append(contentsOf: output.graphEvents)
    }
    func saveTransitions(_ outputs: [AutodoTransitionOutput]) async throws {
        for output in outputs {
            tasksByID[output.task.id] = output.task
            events.append(contentsOf: output.graphEvents)
        }
    }
    func saveAgentTransition(
        _ output: AutodoTransitionOutput,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult {
        try await saveAgentTransitions(
            [output],
            agentID: agentID,
            idempotencyKey: idempotencyKey,
            metadata: metadata
        )
    }
    func saveAgentTransitions(
        _ outputs: [AutodoTransitionOutput],
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult {
        let externalEventID = "agent:\(agentID):\(idempotencyKey)"
        if events.contains(where: { $0.provider == .local && $0.externalEventID == externalEventID }) {
            return .duplicate
        }
        guard let eventOutput = outputs.last(where: { !$0.graphEvents.isEmpty }),
              let event = eventOutput.graphEvents.last
        else {
            throw GraphStoreError.executionFailed("An agent operation must hold an event.")
        }
        let encoder = JSONEncoder()
        let metaJSON = try metadata.map { data in
            String(data: try encoder.encode(data), encoding: .utf8)
        } ?? nil
        for output in outputs {
            tasksByID[output.task.id] = output.task
            for outputEvent in output.graphEvents {
                let isKeyedEvent = outputEvent == event
                events.append(
                    AutodoGraphEventRecord(
                        taskID: outputEvent.taskID,
                        provider: .local,
                        externalEventID: isKeyedEvent ? externalEventID : nil,
                        eventType: outputEvent.eventType,
                        actorLogin: outputEvent.actorLogin,
                        actorKind: outputEvent.actorKind,
                        deepLinkURL: outputEvent.deepLinkURL,
                        summary: outputEvent.summary,
                        occurredAt: outputEvent.occurredAt,
                        agentID: agentID,
                        metaJSON: isKeyedEvent ? metaJSON : outputEvent.metaJSON
                    )
                )
            }
        }
        return .appended
    }
    func agentEventExists(
        agentID: String,
        idempotencyKey: String
    ) async throws -> Bool {
        events.contains {
            $0.provider == .local
                && $0.externalEventID == "agent:\(agentID):\(idempotencyKey)"
        }
    }
    func appendAgentEvent(
        taskID: String,
        eventType: AgentEventType,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?,
        summary: String,
        at occurredAt: Date
    ) async throws -> GraphEventAppendResult {
        let externalEventID = "agent:\(agentID):\(idempotencyKey)"
        if events.contains(where: { $0.provider == .local && $0.externalEventID == externalEventID }) {
            return .duplicate
        }
        let encoder = JSONEncoder()
        let metaJSON = try metadata.map { value in
            String(data: try encoder.encode(value), encoding: .utf8)
        } ?? nil
        events.append(
            AutodoGraphEventRecord(
                taskID: taskID,
                provider: .local,
                externalEventID: externalEventID,
                eventType: eventType.rawValue,
                actorLogin: nil,
                actorKind: .system,
                deepLinkURL: nil,
                summary: summary,
                occurredAt: occurredAt,
                agentID: agentID,
                metaJSON: metaJSON
            )
        )
        return .appended
    }
    func knownExternalEventIDs(provider: WorkSource) async throws -> Set<String> {
        Set(events.filter { $0.provider == provider }.compactMap(\.externalEventID))
    }
    func sessionHistory(forTaskID taskID: String) async throws -> [AutodoLine] { [] }
    func lines(forTaskIDs taskIDs: [String]) async throws -> [AutodoLine] { [] }
    func ancestorChain(forTaskID taskID: String) async throws -> [GraphNodeSummary] { [] }
    func todayWorkSummary(now: Date) async throws -> WorkTimeSummary { .empty }
    func itemCounts() async throws -> [String: ItemCounts] {
        var result = Dictionary(uniqueKeysWithValues: tasksByID.keys.map { ($0, ItemCounts.zero) })
        for event in events {
            let addition: ItemCounts
            if event.agentID != nil {
                addition = event.eventType == AgentEventType.attach.rawValue
                    ? .zero
                    : ItemCounts(agent: 1)
            } else {
                switch event.eventType {
                case "touch_act": addition = ItemCounts(act: 1)
                case "touch_un_act": addition = ItemCounts(unAct: 1)
                case "touch_defer": addition = ItemCounts(defer: 1)
                case "touch_forget": addition = ItemCounts(forget: 1)
                case "touch_unforget": addition = ItemCounts(unforget: 1)
                case "touch_done": addition = ItemCounts(done: 1)
                case "touch_reopen": addition = ItemCounts(reopen: 1)
                default: addition = .zero
                }
            }
            result[event.taskID] = (result[event.taskID] ?? .zero).adding(addition)
        }
        return result
    }
    func itemMetadata(forTaskIDs taskIDs: [String]) async throws -> [String: ItemMetadataBundle] {
        let decoder = JSONDecoder()
        return Dictionary(uniqueKeysWithValues: taskIDs.map { taskID in
            let bundles = events
                .filter { $0.taskID == taskID }
                .compactMap(\.metaJSON)
                .compactMap { try? decoder.decode(ItemMetadataBundle.self, from: Data($0.utf8)) }
            return (taskID, ItemMetadataBundle.project(bundles))
        })
    }
    func recentAgentEvents(
        taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] {
        events
            .filter { $0.taskID == taskID && $0.agentID != nil }
            .sorted { $0.occurredAt > $1.occurredAt }
            .prefix(max(0, limit))
            .compactMap { event in
                event.agentID.map {
                    AgentRecentEvent(
                        type: event.eventType,
                        agentID: $0,
                        summary: event.summary,
                        at: event.occurredAt
                    )
                }
            }
    }
    // The fallback keeps no lines or events, so hiding a task is the same as deleting it.
    func softDeleteTask(id: String) async throws { tasksByID[id] = nil }
    func deleteTask(id: String) async throws { tasksByID[id] = nil }
    func deleteTasks(provider: WorkSource) async throws { tasksByID = tasksByID.filter { $0.value.source != provider } }
    func deleteTasks(provider: WorkSource, organization: String) async throws {
        let lower = organization.lowercased()
        tasksByID = tasksByID.filter { !($0.value.source == provider && $0.value.organization?.lowercased() == lower) }
    }
    func clearAll() async throws {
        tasksByID.removeAll()
        bindingsByKey.removeAll()
        events.removeAll()
    }
    func restoreState(
        taskSnapshots: [String: WorkTask?],
        lineSnapshots: [AutodoLine],
        softDeletedTaskIDs: Set<String>,
        bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    ) async throws {
        for (taskID, snapshot) in taskSnapshots { tasksByID[taskID] = snapshot }
        for (scope, snapshot) in bindingSnapshots { bindingsByKey[scope.storageKey] = snapshot }
    }
    func loadWorkspaceBinding(taskID: String, repositoryKey: String?) async throws -> WorkspaceBinding? {
        if let binding = bindingsByKey[WorkspaceBindingScope.item(taskID: taskID).storageKey] {
            return binding
        }
        return repositoryKey.flatMap { bindingsByKey[WorkspaceBindingScope.repository(canonicalKey: $0).storageKey] }
    }
    func saveWorkspaceBinding(_ binding: WorkspaceBinding) async throws { bindingsByKey[binding.scope.storageKey] = binding }
    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) async throws { bindingsByKey[scope.storageKey] = nil }
    func listWorkspaceBindings() async throws -> [WorkspaceBinding] {
        bindingsByKey.values.sorted {
            $0.confirmedAt == $1.confirmedAt ? $0.scope.storageKey < $1.scope.storageKey : $0.confirmedAt > $1.confirmedAt
        }
    }
    func databasePath() async -> String { ":memory:" }
    func backup(toFilePath destinationPath: String) async throws {
        throw GraphStoreError.executionFailed("A database in memory cannot be backed up.")
    }
}

// MARK: - Local Event API Conformance

extension GADHDAppModel: LocalEventAPIHandling {
    func apiSnapshot() async -> LocalAPISnapshot {
        await awaitInitialLoad()
        if activeDatabasePath.isEmpty {
            activeDatabasePath = await graphStore.databasePath()
        }
        return LocalAPISnapshot(databasePath: activeDatabasePath, tasks: tasks)
    }

    func apiIngest(_ signals: [SourceSignal]) async throws -> LocalAPIIngestResult {
        try await ingestExternalSignals(signals)
    }
}

/// Hands API calls to the model without a strong reference. The model owns the server, so a strong one would be a cycle.
private struct WeakAppModelHandler: LocalEventAPIHandling, MCPAgentPort {
    weak var model: GADHDAppModel?

    func apiSnapshot() async -> LocalAPISnapshot {
        guard let model else { return LocalAPISnapshot(databasePath: "", tasks: []) }
        return await model.apiSnapshot()
    }

    func apiIngest(_ signals: [SourceSignal]) async throws -> LocalAPIIngestResult {
        guard let model else { return LocalAPIIngestResult(ingestedCount: 0, taskIDs: []) }
        return try await model.apiIngest(signals)
    }

    func mcpGrant(for token: String) async -> AgentGrant? {
        guard let model else { return nil }
        return await model.mcpGrant(for: token)
    }

    func mcpPerformAgentOperation(
        _ operation: AgentOperation,
        token: String
    ) async throws -> AgentOutcome {
        guard let model else {
            throw AgentOperationError.unavailable(
                "The app command service is not available."
            )
        }
        return try await model.performAgentOperation(operation, token: token)
    }
}

// MARK: - Helpers

private extension SourceSignal {
    /// The task that the signal targets. An `upsertItem` targets its own canonical ID.
    var targetTaskID: String {
        switch self {
        case .upsertItem(let item):
            return item.canonicalID
        case .humanActivity(let taskID, _, _), .statusChanged(let taskID, _, _), .closedUpstream(let taskID, _, _):
            return taskID
        }
    }
}

private extension AutodoTransitionOutput {
    /// `false` for a no-op cell of the transition table: the same task and no new rows.
    func changes(_ original: WorkTask) -> Bool {
        task != original || !sealedLines.isEmpty || !createdLines.isEmpty || !graphEvents.isEmpty
    }
}

private extension WorkTask {
    /// The title as the list shows it, cut to 40 characters, for undo summaries.
    var shortTitle: String {
        let clean = GitHubTextFormatting.plainTitle(title)
        guard !clean.isEmpty else { return "Untitled" }
        return clean.count > 40 ? "\(clean.prefix(39))…" : clean
    }
}

extension WorkTask {
    /// Key of the repository scope of a `WorkspaceBinding`, such as `github:owner/repo` or `ado:org/project/repo`.
    /// Local ideas have none. Keys are lowercase, so equal repositories always give equal keys.
    var repositoryBindingKey: String? {
        guard let repository, !repository.isEmpty else { return nil }
        switch source {
        case .github:
            return "github:\(repository.lowercased())"
        case .azureDevOps:
            return "ado:\(repository.lowercased())"
        case .external:
            return "\(sourceID):\(repository)".lowercased()
        case .local:
            return nil
        }
    }
}
