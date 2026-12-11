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
        sourceAdapters: [any WorkSourceAdapter] = []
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
        self.graphStoreError = initialGraphStoreWarning

        do {
            self.manifest = try manifestStore.load() ?? .initial
        } catch {
            self.manifest = .initial
            self.allowsStateWrites = false
            self.requiresStateReset = true
            self.manifestError = "Saved settings cannot be read. Reset them after the app preserves a backup."
        }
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
        let query = searchQuery
        let filtered = tasks.filter { task in
            manifest.filters.allows(task)
                && AssignedItemFilters.matchesSearch(task, query: query)
        }
        return AutodoStateMachine.sortTasks(filtered, pinnedIDs: pinnedSet)
    }

    var actingTask: WorkTask? {
        tasks.first { $0.lifecycle == .acting }
    }

    /// Soonest wake-up first. A task without a stored wake-up time goes last.
    var deferredTasks: [WorkTask] {
        tasks
            .filter { $0.lifecycle == .deferred }
            .sorted {
                let lhs = $0.deferUntil ?? .distantFuture
                let rhs = $1.deferUntil ?? .distantFuture
                return lhs == rhs ? $0.id < $1.id : lhs < rhs
            }
    }

    /// Most recently touched first.
    var forgottenTasks: [WorkTask] {
        tasks
            .filter { $0.lifecycle == .forgotten }
            .sorted {
                $0.rankTimestamp == $1.rankTimestamp ? $0.id < $1.id : $0.rankTimestamp > $1.rankTimestamp
            }
    }

    var pinnedItemCount: Int {
        let existingIDs = Set(tasks.map(\.id))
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
            let loaded = try await graphStore.loadTasks()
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
            hasCompletedInitialLoad = true
            reconcilePresentation(cause: .localAction)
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
    func act(taskID: String, launchContext: Bool = true, at now: Date = Date()) {
        guard let target = tasks.first(where: { $0.id == taskID }),
              case .success(let outputs) = AutodoStateMachine.act(on: taskID, allTasks: tasks, at: now)
        else {
            return
        }
        recordUndo("Act: \(target.shortTitle)", transitions: outputs, ownsAttentionChange: true, at: now) {
            applyLocalTransitions(outputs)
        }
        selectedItemID = taskID
        syncActingTicker()
        if launchContext {
            launchWorkspace(for: target)
        }
    }

    func unAct(taskID: String, at now: Date = Date()) {
        perform(.unAct(at: now), on: taskID, undoLabel: "Un-act", at: now)
    }

    /// Draws the delay once. A task that is already deferred keeps its stored wake-up time.
    func deferTask(taskID: String, at now: Date = Date()) {
        guard let target = tasks.first(where: { $0.id == taskID }),
              target.lifecycle == .idle || target.lifecycle == .acting
        else {
            return
        }
        let delay = deferDelayProvider.nextDelaySeconds(
            minHours: manifest.preferences.deferMinHours,
            maxHours: manifest.preferences.deferMaxHours
        )
        perform(.deferWork(until: now.addingTimeInterval(delay), at: now), on: taskID, undoLabel: "Defer", at: now)
    }

    func forgetTask(taskID: String, at now: Date = Date()) {
        perform(.forget(at: now), on: taskID, undoLabel: "Forget", at: now, dropsPin: true)
    }

    func unforgetTask(taskID: String, at now: Date = Date()) {
        perform(.unforget(at: now), on: taskID, undoLabel: "Unforget", at: now)
    }

    func finishWork(taskID: String, at now: Date = Date()) {
        perform(.done(at: now), on: taskID, undoLabel: "Done", at: now, dropsPin: true)
    }

    func reopenTask(taskID: String, at now: Date = Date()) {
        perform(.reopen(at: now), on: taskID, undoLabel: "Reopen", at: now)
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
        undoLabel: String,
        at now: Date,
        dropsPin: Bool = false
    ) {
        guard let target = tasks.first(where: { $0.id == taskID }),
              case .success(let output) = AutodoStateMachine.transition(target, on: event),
              output.changes(target)
        else {
            return
        }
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
        let title = tasks.first { $0.id == itemID }?.shortTitle ?? itemID
        recordUndo("\(isPinned(itemID) ? "Unpin" : "Pin"): \(title)") {
            if let index = manifest.pinnedItemIDs.firstIndex(of: itemID) {
                manifest.pinnedItemIDs.remove(at: index)
                if !canEnterFocusOnly {
                    focusOnlyMode = false
                }
            } else {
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
        guard let patch = undoHistory.stepBackward() else { return }
        applyUndoPatch(patch)
    }

    func redo() {
        guard let patch = undoHistory.stepForward() else { return }
        applyUndoPatch(patch)
    }

    func jumpToHistoryCursor(_ targetCursor: Int) {
        guard let patch = undoHistory.jump(toCursor: targetCursor) else { return }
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
            await MainActor.run {
                self?.todaySummary = summary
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
        presentation.reconcile(incoming: visibleTasks, cause: cause)
    }

    private func applyLocalTransitions(_ outputs: [AutodoTransitionOutput]) {
        guard !outputs.isEmpty else { return }
        mergeTransitions(outputs)

        enqueueGraphWrite { [weak self, graphStore] in
            try await graphStore.saveTransitions(outputs)
            let summary = try await graphStore.todayWorkSummary(now: Date())
            await MainActor.run {
                self?.todaySummary = summary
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
    private func performSerializedGraphWrite(_ operation: @escaping @Sendable () async throws -> Void) async -> Bool {
        do {
            try await performThrowingSerializedGraphWrite(operation)
            return true
        } catch {
            return false
        }
    }

    /// Awaits a serialized graph write operation and throws its error. A failed write also shows in `graphStoreError`.
    private func performThrowingSerializedGraphWrite(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        try await appendGraphWrite(operation).value
    }

    /// Puts the operation at the end of `writeChain` before it returns, so the order of the calls is the order of the writes.
    private func appendGraphWrite(_ operation: @escaping @Sendable () async throws -> Void) -> Task<Void, any Error> {
        let previous = writeChain
        let operationTask = Task<Void, any Error> { [weak self] in
            await previous?.value
            do {
                try await operation()
                if self?.graphStoreError?.hasPrefix("Local database could not open") != true {
                    self?.graphStoreError = nil
                }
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

/// Safe zero-crash in-memory fallback if both disk and `:memory:` SQLite ever fail to open.
private actor InMemoryFallbackGraphStore: GraphStoring {
    private var tasksByID: [String: WorkTask] = [:]
    private var bindingsByKey: [String: WorkspaceBinding] = [:]
    func loadTasks() async throws -> [WorkTask] { Array(tasksByID.values) }
    func saveTransition(_ output: AutodoTransitionOutput) async throws { tasksByID[output.task.id] = output.task }
    func saveTransitions(_ outputs: [AutodoTransitionOutput]) async throws { for o in outputs { tasksByID[o.task.id] = o.task } }
    func knownExternalEventIDs(provider: WorkSource) async throws -> Set<String> { [] }
    func sessionHistory(forTaskID taskID: String) async throws -> [AutodoLine] { [] }
    func lines(forTaskIDs taskIDs: [String]) async throws -> [AutodoLine] { [] }
    func ancestorChain(forTaskID taskID: String) async throws -> [GraphNodeSummary] { [] }
    func todayWorkSummary(now: Date) async throws -> WorkTimeSummary { .empty }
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
private struct WeakAppModelHandler: LocalEventAPIHandling {
    weak var model: GADHDAppModel?

    func apiSnapshot() async -> LocalAPISnapshot {
        guard let model else { return LocalAPISnapshot(databasePath: "", tasks: []) }
        return await model.apiSnapshot()
    }

    func apiIngest(_ signals: [SourceSignal]) async throws -> LocalAPIIngestResult {
        guard let model else { return LocalAPIIngestResult(ingestedCount: 0, taskIDs: []) }
        return try await model.apiIngest(signals)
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
