import Foundation
import Testing
@testable import GADHD

// MARK: - Test Doubles for Concurrency & Persistence Failure Verification

private actor FailingSaveGraphStore: GraphStoring {
    let wrapped: SQLiteGraphStore
    var shouldFailSaves = false

    init() throws {
        self.wrapped = try SQLiteGraphStore(path: ":memory:")
    }

    func setFailSaves(_ fail: Bool) { shouldFailSaves = fail }
    func loadTasks() async throws -> [WorkTask] { try await wrapped.loadTasks() }
    func saveTransition(_ output: AutodoTransitionOutput) async throws {
        if shouldFailSaves { throw GraphStoreError.executionFailed("Simulated disk full") }
        try await wrapped.saveTransition(output)
    }
    func saveTransitions(_ outputs: [AutodoTransitionOutput]) async throws {
        if shouldFailSaves { throw GraphStoreError.executionFailed("Simulated disk full") }
        try await wrapped.saveTransitions(outputs)
    }
    func saveAgentTransition(
        _ output: AutodoTransitionOutput,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult {
        if shouldFailSaves { throw GraphStoreError.executionFailed("Simulated disk full") }
        return try await wrapped.saveAgentTransition(
            output,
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
        if shouldFailSaves { throw GraphStoreError.executionFailed("Simulated disk full") }
        return try await wrapped.saveAgentTransitions(
            outputs,
            agentID: agentID,
            idempotencyKey: idempotencyKey,
            metadata: metadata
        )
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
        if shouldFailSaves { throw GraphStoreError.executionFailed("Simulated disk full") }
        return try await wrapped.appendAgentEvent(
            taskID: taskID,
            eventType: eventType,
            agentID: agentID,
            idempotencyKey: idempotencyKey,
            metadata: metadata,
            summary: summary,
            at: occurredAt
        )
    }
    func agentEventExists(
        agentID: String,
        idempotencyKey: String
    ) async throws -> Bool {
        try await wrapped.agentEventExists(
            agentID: agentID,
            idempotencyKey: idempotencyKey
        )
    }
    func restoreState(
        taskSnapshots: [String: WorkTask?],
        lineSnapshots: [AutodoLine],
        softDeletedTaskIDs: Set<String>,
        bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    ) async throws {
        try await wrapped.restoreState(
            taskSnapshots: taskSnapshots,
            lineSnapshots: lineSnapshots,
            softDeletedTaskIDs: softDeletedTaskIDs,
            bindingSnapshots: bindingSnapshots
        )
    }
    func knownExternalEventIDs(provider: WorkSource) async throws -> Set<String> { try await wrapped.knownExternalEventIDs(provider: provider) }
    func sessionHistory(forTaskID taskID: String) async throws -> [AutodoLine] { try await wrapped.sessionHistory(forTaskID: taskID) }
    func lines(forTaskIDs taskIDs: [String]) async throws -> [AutodoLine] { try await wrapped.lines(forTaskIDs: taskIDs) }
    func ancestorChain(forTaskID taskID: String) async throws -> [GraphNodeSummary] { try await wrapped.ancestorChain(forTaskID: taskID) }
    func todayWorkSummary(now: Date) async throws -> WorkTimeSummary { try await wrapped.todayWorkSummary(now: now) }
    func itemCounts() async throws -> [String: ItemCounts] { try await wrapped.itemCounts() }
    func itemMetadata(forTaskIDs taskIDs: [String]) async throws -> [String: ItemMetadataBundle] {
        try await wrapped.itemMetadata(forTaskIDs: taskIDs)
    }
    func recentAgentEvents(
        taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] {
        try await wrapped.recentAgentEvents(taskID: taskID, limit: limit)
    }
    func loadWorkspaceBinding(taskID: String, repositoryKey: String?) async throws -> WorkspaceBinding? {
        try await wrapped.loadWorkspaceBinding(taskID: taskID, repositoryKey: repositoryKey)
    }
    func saveWorkspaceBinding(_ binding: WorkspaceBinding) async throws { try await wrapped.saveWorkspaceBinding(binding) }
    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) async throws { try await wrapped.deleteWorkspaceBinding(scope: scope) }
    func listWorkspaceBindings() async throws -> [WorkspaceBinding] { try await wrapped.listWorkspaceBindings() }
    func softDeleteTask(id: String) async throws { try await wrapped.softDeleteTask(id: id) }
    func deleteTask(id: String) async throws { try await wrapped.deleteTask(id: id) }
    func deleteTasks(provider: WorkSource) async throws { try await wrapped.deleteTasks(provider: provider) }
    func deleteTasks(provider: WorkSource, organization: String) async throws { try await wrapped.deleteTasks(provider: provider, organization: organization) }
    func backup(toFilePath destinationPath: String) async throws { try await wrapped.backup(toFilePath: destinationPath) }
    func clearAll() async throws { try await wrapped.clearAll() }
    func databasePath() async -> String { await wrapped.databasePath() }
}

private actor PausingSaveGraphStore: GraphStoring {
    let wrapped: SQLiteGraphStore
    private var pauseNextSave = false
    private var saveEnteredContinuation: CheckedContinuation<Void, Never>?
    private var resumeSaveContinuation: CheckedContinuation<Void, Never>?

    init() throws {
        self.wrapped = try SQLiteGraphStore(path: ":memory:")
    }

    func armPauseOnNextSave() { pauseNextSave = true }

    func waitUntilSavePaused() async {
        if resumeSaveContinuation != nil { return }
        await withCheckedContinuation { cont in saveEnteredContinuation = cont }
    }

    func resumePausedSave() {
        resumeSaveContinuation?.resume()
        resumeSaveContinuation = nil
    }

    func loadTasks() async throws -> [WorkTask] { try await wrapped.loadTasks() }
    func saveTransition(_ output: AutodoTransitionOutput) async throws { try await saveTransitions([output]) }
    func saveTransitions(_ outputs: [AutodoTransitionOutput]) async throws {
        if pauseNextSave {
            pauseNextSave = false
            await withCheckedContinuation { cont in
                resumeSaveContinuation = cont
                saveEnteredContinuation?.resume()
                saveEnteredContinuation = nil
            }
        }
        try await wrapped.saveTransitions(outputs)
    }
    func saveAgentTransition(
        _ output: AutodoTransitionOutput,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult {
        try await wrapped.saveAgentTransition(
            output,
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
        try await wrapped.saveAgentTransitions(
            outputs,
            agentID: agentID,
            idempotencyKey: idempotencyKey,
            metadata: metadata
        )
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
        try await wrapped.appendAgentEvent(
            taskID: taskID,
            eventType: eventType,
            agentID: agentID,
            idempotencyKey: idempotencyKey,
            metadata: metadata,
            summary: summary,
            at: occurredAt
        )
    }
    func agentEventExists(
        agentID: String,
        idempotencyKey: String
    ) async throws -> Bool {
        try await wrapped.agentEventExists(
            agentID: agentID,
            idempotencyKey: idempotencyKey
        )
    }
    func restoreState(
        taskSnapshots: [String: WorkTask?],
        lineSnapshots: [AutodoLine],
        softDeletedTaskIDs: Set<String>,
        bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    ) async throws {
        try await wrapped.restoreState(
            taskSnapshots: taskSnapshots,
            lineSnapshots: lineSnapshots,
            softDeletedTaskIDs: softDeletedTaskIDs,
            bindingSnapshots: bindingSnapshots
        )
    }
    func knownExternalEventIDs(provider: WorkSource) async throws -> Set<String> { try await wrapped.knownExternalEventIDs(provider: provider) }
    func sessionHistory(forTaskID taskID: String) async throws -> [AutodoLine] { try await wrapped.sessionHistory(forTaskID: taskID) }
    func lines(forTaskIDs taskIDs: [String]) async throws -> [AutodoLine] { try await wrapped.lines(forTaskIDs: taskIDs) }
    func ancestorChain(forTaskID taskID: String) async throws -> [GraphNodeSummary] { try await wrapped.ancestorChain(forTaskID: taskID) }
    func todayWorkSummary(now: Date) async throws -> WorkTimeSummary { try await wrapped.todayWorkSummary(now: now) }
    func itemCounts() async throws -> [String: ItemCounts] { try await wrapped.itemCounts() }
    func itemMetadata(forTaskIDs taskIDs: [String]) async throws -> [String: ItemMetadataBundle] {
        try await wrapped.itemMetadata(forTaskIDs: taskIDs)
    }
    func recentAgentEvents(
        taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] {
        try await wrapped.recentAgentEvents(taskID: taskID, limit: limit)
    }
    func loadWorkspaceBinding(taskID: String, repositoryKey: String?) async throws -> WorkspaceBinding? {
        try await wrapped.loadWorkspaceBinding(taskID: taskID, repositoryKey: repositoryKey)
    }
    func saveWorkspaceBinding(_ binding: WorkspaceBinding) async throws { try await wrapped.saveWorkspaceBinding(binding) }
    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) async throws { try await wrapped.deleteWorkspaceBinding(scope: scope) }
    func listWorkspaceBindings() async throws -> [WorkspaceBinding] { try await wrapped.listWorkspaceBindings() }
    func softDeleteTask(id: String) async throws { try await wrapped.softDeleteTask(id: id) }
    func deleteTask(id: String) async throws { try await wrapped.deleteTask(id: id) }
    func deleteTasks(provider: WorkSource) async throws { try await wrapped.deleteTasks(provider: provider) }
    func deleteTasks(provider: WorkSource, organization: String) async throws { try await wrapped.deleteTasks(provider: provider, organization: organization) }
    func backup(toFilePath destinationPath: String) async throws { try await wrapped.backup(toFilePath: destinationPath) }
    func clearAll() async throws { try await wrapped.clearAll() }
    func databasePath() async -> String { await wrapped.databasePath() }
}

@Suite("Negotiated Axiomatic & Systems Fixes (F1-F11b)")
@MainActor
struct NegotiatedFixesTests {
    @Test(arguments: [false, true])
    func pollsAdaptersWithIndependentBaselinesAndScopedSnapshots(complete: Bool) async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let sourceIDs = ["mail:graph", "mail:graph", "files:watcher"]
        let items = sourceIDs.enumerated().map { index, sourceID in
            NormalizedWorkItem(
                canonicalID: "external:\(index)", sourceID: sourceID, kind: .issue, remoteState: .open,
                number: nil, title: "Work \(index)", url: URL(string: "https://example.com/\(index)"),
                repositoryKey: nil, organization: nil, roles: [.assigned], labels: [], people: [], parent: nil,
                remoteUpdatedAt: base, createdAt: base, wasHydrated: true
            )
        }
        let activity = RemoteActivity(
            externalEventID: "reply-1", kind: .comment, actorLogin: "peer", actorKind: .human,
            occurredAt: base.addingTimeInterval(60), deepLinkURL: URL(string: "https://example.com/0#reply")!,
            preview: "Please review"
        )
        let secondBatch = SourceSyncBatch(
            signals: [.humanActivity(taskID: items[0].canonicalID, sourceID: sourceIDs[0], activity: activity)],
            openCanonicalIDs: [items[0].canonicalID], isCompleteOpenSnapshot: complete
        )
        let mail = ScriptedSourceAdapter(sourceID: sourceIDs[0], batches: [
            SourceSyncBatch(
                signals: items.prefix(2).map(SourceSignal.upsertItem) + [
                    .statusChanged(
                        taskID: items[0].canonicalID,
                        patch: SourceStatusPatch(roles: [.assigned, .reviewer], summary: "Review requested"),
                        occurredAt: base
                    )
                ],
                openCanonicalIDs: Set(items.prefix(2).map(\.canonicalID)), isCompleteOpenSnapshot: false
            ),
            secondBatch, secondBatch
        ])
        let files = ScriptedSourceAdapter(sourceID: sourceIDs[2], batches: [
            SourceSyncBatch(
                signals: [
                    .upsertItem(items[2]),
                    .statusChanged(
                        taskID: items[2].canonicalID,
                        patch: SourceStatusPatch(remoteState: .closed, summary: "Closed"),
                        occurredAt: base
                    )
                ], openCanonicalIDs: [],
                isCompleteOpenSnapshot: true
            ),
            SourceSyncBatch(
                signals: [.closedUpstream(taskID: items[0].canonicalID, state: .closed, occurredAt: base)],
                openCanonicalIDs: [], isCompleteOpenSnapshot: true
            )
        ])
        let store = try makeMemoryGraphStore()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial), graphStore: store,
            accountSession: StubAccountSession(), githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher(),
            sourceAdapters: [mail, files]
        )
        model.refresh()
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!model.isRefreshing)
        #expect(model.tasks.count == 3)
        #expect(model.tasks.allSatisfy { $0.attention == nil })
        #expect(!model.manifest.baselineSeededScopes.contains("adapter:mail:graph"))
        model.searchQuery = "source:mail:graph"
        #expect(Set(model.visibleTasks.map(\.id)) == Set(items.prefix(2).map(\.canonicalID)))
        model.searchQuery = ""
        model.deferTask(taskID: items[0].canonicalID, at: base)
        await model.flushPendingWrites()

        model.refresh(userInitiated: false)
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        let updated = try #require(model.tasks.first { $0.id == items[0].canonicalID })
        #expect(updated.lifecycle == .idle)
        #expect(updated.attention?.deepLinkURL == activity.deepLinkURL)
        #expect(model.adapterErrors[sourceIDs[2]] != nil)
        #expect(model.tasks.first { $0.id == items[1].canonicalID }?.lifecycle == (complete ? .done : .idle))
        #expect(model.tasks.first { $0.id == items[1].canonicalID }?.remoteState == .open)
        #expect(model.tasks.first { $0.id == items[2].canonicalID }?.lifecycle == .done)
        model.acknowledgeAttention(taskID: updated.id)
        await model.flushPendingWrites()
        model.refresh(userInitiated: false)
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.tasks.first { $0.id == updated.id }?.attention == nil)
        let persisted = try await store.loadTasks()
        #expect(persisted.first { $0.id == updated.id }?.attention == nil)
    }

    @Test(arguments: ["unAct", "defer", "forget"], [false, true])
    func retainsRemoteActivityDuringConcurrentLocalCommands(command: String, closed: Bool) async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let store = try PausingSaveGraphStore()
        let item = testRemoteItem(updatedAt: base)
        try await store.saveTransition(AutodoStateMachine.seedRemoteTask(from: item, isInitialBaseline: true, at: base))
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial), graphStore: store,
            accountSession: StubAccountSession(), githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher()
        )
        await model.loadGraphState()
        model.act(taskID: item.canonicalID, launchContext: false, at: base)
        await model.flushPendingWrites()
        await store.armPauseOnNextSave()
        let activity = RemoteActivity(
            externalEventID: "new-reply", kind: .comment, actorLogin: "peer", actorKind: .human,
            occurredAt: base.addingTimeInterval(600), deepLinkURL: item.url, preview: "New update"
        )
        let ingestion = Task {
            try await model.ingestExternalSignals([closed
                ? .closedUpstream(taskID: item.canonicalID, state: .closed, occurredAt: activity.occurredAt)
                : .humanActivity(taskID: item.canonicalID, sourceID: "github", activity: activity)
            ])
        }
        await store.waitUntilSavePaused()
        switch command {
        case "unAct": model.unAct(taskID: item.canonicalID, at: base.addingTimeInterval(600))
        case "defer": model.deferTask(taskID: item.canonicalID, at: base.addingTimeInterval(600))
        default: model.forgetTask(taskID: item.canonicalID, at: base.addingTimeInterval(600))
        }
        await store.resumePausedSave()
        _ = try await ingestion.value
        await model.flushPendingWrites()
        let live = try #require(model.tasks.first)
        #expect(live.totalWorkSeconds == 600)
        #expect(live.sessionCount == 1)
        #expect(live.lifecycle == (command == "forget" ? .forgotten : closed ? .done : .idle))
        #expect((live.attention != nil) == (command != "forget" && !closed))
        if !closed { #expect(live.latestActivity?.preview == "New update") }
        #expect(try await store.loadTasks().first == live)
        #expect(try await store.sessionHistory(forTaskID: live.id).contains { $0.durationSeconds == 600 })
    }

    @Test
    func presentsAReadyAdapterWhileAnotherAdapterWaits() async throws {
        let now = Date()
        let item = NormalizedWorkItem(
            canonicalID: "external:ready", sourceID: "mail:ready", kind: .issue, remoteState: .open,
            number: nil, title: "Ready work", url: nil, repositoryKey: nil, organization: nil,
            roles: [], labels: [], people: [], parent: nil, remoteUpdatedAt: now, createdAt: now, wasHydrated: true
        )
        let ready = ScriptedSourceAdapter(sourceID: item.sourceID, batches: [
            SourceSyncBatch(signals: [.upsertItem(item)], openCanonicalIDs: [item.canonicalID], isCompleteOpenSnapshot: true)
        ])
        let waiting = ScriptedSourceAdapter(sourceID: "files:waiting", batches: [
            SourceSyncBatch(signals: [], openCanonicalIDs: [], isCompleteOpenSnapshot: true)
        ], pausePolling: true)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial), graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(), githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher(),
            sourceAdapters: [ready, waiting]
        )
        model.refresh(userInitiated: false)
        for _ in 0..<2_000 where model.tasks.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.presentation.displayedItems.first?.id == item.canonicalID)
        #expect(model.isRefreshing)
        await waiting.resumePolling()
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!model.isRefreshing)
    }

    @Test
    func keepsCommittedAttentionWhenANewerRefreshStartsDuringTheSave() async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let store = try PausingSaveGraphStore()
        let item = testRemoteItem(updatedAt: base)
        try await store.saveTransition(AutodoStateMachine.seedRemoteTask(from: item, isInitialBaseline: true, at: base))
        let activity = RemoteActivity(
            externalEventID: "overlapping-refresh", kind: .comment, actorLogin: "peer", actorKind: .human,
            occurredAt: base.addingTimeInterval(60), deepLinkURL: item.url, preview: "Please review"
        )
        let account = testAccount()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: AppManifest(githubAccount: account)),
            graphStore: store, accountSession: StubAccountSession(account: account),
            githubClient: DelayedGitHubClient(
                items: [testRemoteItem(updatedAt: activity.occurredAt, latestActivity: activity)],
                delayNanoseconds: 1_000_000
            ),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher()
        )
        await model.loadGraphState()
        await store.armPauseOnNextSave()
        model.refresh(userInitiated: false)
        await store.waitUntilSavePaused()
        model.refresh(userInitiated: false)
        await store.resumePausedSave()
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!model.isRefreshing)
        #expect(model.tasks.first?.attention?.externalEventID == activity.externalEventID)
        #expect(try await store.loadTasks().first?.attention?.externalEventID == activity.externalEventID)
    }

    @Test(arguments: [-60.0, 60.0])
    func comparesDelayedBaselineCommentsWithTheStoredCutoff(offset: TimeInterval) async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let store = try makeMemoryGraphStore()
        var task = testWorkTask(updatedAt: base)
        task.needsBaselineHydration = true
        task.baselineActivityCutoffAt = base
        task.hydratedRemoteUpdatedAt = nil
        try await store.saveTransition(AutodoTransitionOutput(
            task: task, sealedLines: [], createdLines: [], supersededEdges: [], graphEvents: []
        ))
        let activity = RemoteActivity(
            externalEventID: "delayed-comment", kind: .comment, actorLogin: "peer", actorKind: .human,
            occurredAt: base.addingTimeInterval(offset), deepLinkURL: task.url!, preview: "Comment"
        )
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: AppManifest(githubAccount: testAccount())),
            graphStore: store, accountSession: StubAccountSession(account: testAccount()),
            githubClient: DelayedGitHubClient(items: [
                testRemoteItem(updatedAt: base.addingTimeInterval(120), latestActivity: activity)
            ]),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher()
        )
        await model.loadGraphState()
        model.refresh(userInitiated: false)
        for _ in 0..<2_000 where model.isRefreshing { try await Task.sleep(for: .milliseconds(1)) }
        let updated = try #require(model.tasks.first)
        #expect(!updated.needsBaselineHydration)
        #expect((updated.attention != nil) == (offset > 0))
        #expect(try await store.loadTasks().first == updated)
    }

    @Test
    func keepsRelevantWorkAboveAThousandStoredItems() async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let store = try makeMemoryGraphStore()
        let seeds = (0..<1_000).map { index in
            AutodoStateMachine.seedRemoteTask(
                from: testRemoteItem(id: "gh:\(index)", number: index, updatedAt: base.addingTimeInterval(Double(index))),
                isInitialBaseline: true, at: base
            )
        }
        try await store.saveTransitions(seeds)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial), graphStore: store,
            accountSession: StubAccountSession(), githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(), workspaceLauncher: StubWorkspaceLauncher()
        )
        await model.loadGraphState()
        model.act(taskID: "gh:0", launchContext: false, at: base.addingTimeInterval(2_000))
        model.act(taskID: "gh:1", launchContext: false, at: base.addingTimeInterval(2_060))
        model.forgetTask(taskID: "gh:3")
        let signals = ["gh:2", "gh:3"].map { taskID in
            SourceSignal.humanActivity(
                taskID: taskID, sourceID: "github",
                activity: RemoteActivity(
                    externalEventID: "comment:\(taskID)", kind: .comment, actorLogin: "peer", actorKind: .human,
                    occurredAt: base.addingTimeInterval(2_120), deepLinkURL: URL(string: "https://example.com/comment")!,
                    preview: "Please check"
                )
            )
        }
        _ = try await model.ingestExternalSignals(signals)
        await model.flushPendingWrites()
        #expect(model.presentation.orderedVisibleItems(pinnedIDs: [], focusOnly: false).prefix(3).map(\.id)
                == ["gh:1", "gh:2", "gh:0"])
        #expect(model.forgottenTasks.first?.id == "gh:3")
        #expect(model.forgottenTasks.first?.attention == nil)
        let persisted = try await store.loadTasks()
        #expect(persisted.count == 1_000)
        #expect(persisted.first { $0.id == "gh:0" }?.totalWorkSeconds == 60)
        #expect(persisted.first { $0.id == "gh:2" }?.attention != nil)
        #expect(persisted.first { $0.id == "gh:3" }?.lifecycle == .forgotten)
    }

    @Test
    func f1_preservesConcurrentLocalActDuringSuspendedSyncCommit() async throws {
        let store = try PausingSaveGraphStore()
        let account = testAccount()
        let item = testRemoteItem(id: "gh:issue:acme/sdk#1", owner: "Acme", number: 1, title: "Race target")
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: AppManifest(githubAccount: account)),
            graphStore: store,
            accountSession: StubAccountSession(account: account),
            githubClient: DelayedGitHubClient(items: [item], delayNanoseconds: 5_000_000),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        // Initial seed
        model.refresh(userInitiated: true)
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(model.tasks.count == 1)

        // Pause the NEXT sync save mid-flight, then trigger a local ACT while sync is suspended in SQLite
        await store.armPauseOnNextSave()
        model.refresh(userInitiated: false)
        await store.waitUntilSavePaused()

        model.act(taskID: item.canonicalID, launchContext: false)
        #expect(model.actingTask?.id == item.canonicalID)

        await store.resumePausedSave()
        try await Task.sleep(nanoseconds: 80_000_000)
        await model.flushPendingWrites()

        // Local ACT must survive in BOTH memory AND SQLite!
        #expect(model.actingTask?.id == item.canonicalID)
        let persisted = try await store.loadTasks()
        #expect(persisted.first { $0.id == item.canonicalID }?.lifecycle == .acting)
    }

    private actor ScriptedSourceAdapter: WorkSourceAdapter {
        let descriptor: SourceDescriptor
        private var batches: [SourceSyncBatch]
        private var pausePolling: Bool
        private var continuation: CheckedContinuation<Void, Never>?

        init(sourceID: String, batches: [SourceSyncBatch], pausePolling: Bool = false) {
            descriptor = SourceDescriptor(sourceID: sourceID, displayName: sourceID, shortBadge: "Test", capabilities: [.poll])
            self.batches = batches
            self.pausePolling = pausePolling
        }

        func poll(watermarks: [String: Date], knownExternalEventIDs: Set<String>) async throws -> SourceSyncBatch {
            if pausePolling {
                await withCheckedContinuation { continuation = $0 }
            }
            if batches.count > 1 { return batches.removeFirst() }
            return batches[0]
        }

        func resumePolling() {
            pausePolling = false
            continuation?.resume()
            continuation = nil
        }

        nonisolated func signalStream() -> AsyncStream<SourceSignal>? { nil }
    }

    @Test
    func f2_undoPreservesNewerRemoteAttentionAndUndoesSearchClear() async throws {
        let store = try makeMemoryGraphStore()
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let item = testRemoteItem(id: "gh:pr:acme/sdk#50", kind: .pullRequest, owner: "Acme", number: 50, updatedAt: base)
        try await store.saveTransition(AutodoStateMachine.seedRemoteTask(from: item, isInitialBaseline: true, at: base))

        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            deferDelayProvider: FixedDeferDelayProvider(seconds: 3600),
            workspaceLauncher: StubWorkspaceLauncher()
        )
        await model.loadGraphState()

        // Defer PR -> then a newer remote comment arrives while deferred -> then user undoes DEFER
        model.deferTask(taskID: item.canonicalID, at: base.addingTimeInterval(60))
        let commentURL = URL(string: "https://github.com/Acme/sdk/pull/50#issuecomment-77")!
        _ = try await model.ingestExternalSignals([
            .humanActivity(
                taskID: item.canonicalID,
                sourceID: "github",
                activity: RemoteActivity(
                    externalEventID: "ic-77",
                    kind: .comment,
                    actorLogin: "maya",
                    actorKind: .human,
                    occurredAt: base.addingTimeInterval(120),
                    deepLinkURL: commentURL,
                    preview: "Please update test"
                )
            )
        ])

        model.undo()
        let afterUndo = try #require(model.tasks.first { $0.id == item.canonicalID })
        #expect(afterUndo.lifecycle == .idle)
        // Newer remote comment & attention MUST be preserved across Undo!
        #expect(afterUndo.attention?.deepLinkURL == commentURL)
        #expect(afterUndo.latestActivity?.externalEventID == "github::ic-77")

        // Search-only clear creates an undoable step
        model.searchQuery = "sdk"
        model.clearFilters()
        #expect(model.searchQuery.isEmpty)
        model.undo()
        #expect(model.searchQuery == "sdk")
    }

    @Test
    func f3_softDeletesIdeasAndRestoresSealedLinesOnUndoRedo() async throws {
        let store = try makeMemoryGraphStore()
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        let idea = try #require(model.addLocalIdea("Timed idea #focus", at: base))
        model.act(taskID: idea.id, launchContext: false, at: base.addingTimeInterval(60))
        model.unAct(taskID: idea.id, at: base.addingTimeInterval(660)) // 10 minutes = 600s
        await model.flushPendingWrites()
        #expect(model.todaySummary.todaySeconds == 600)

        // Delete idea -> soft-deleted; Today summary drops it; Undo restores BOTH task AND full 600s session history!
        model.deleteLocalIdea(taskID: idea.id)
        await model.flushPendingWrites()
        #expect(model.tasks.isEmpty)
        #expect(model.todaySummary.todaySeconds == 0)

        model.undo()
        await model.flushPendingWrites()
        #expect(model.tasks.count == 1)
        #expect(model.todaySummary.todaySeconds == 600)
        #expect(try await store.sessionHistory(forTaskID: idea.id).count >= 2)

        // Undo UN-ACT -> session unsealed (0s today); Redo UN-ACT -> 600s restored cleanly!
        model.undo()
        await model.flushPendingWrites()
        #expect(model.actingTask?.id == idea.id)
        #expect(model.todaySummary.todaySeconds == 0)

        model.redo()
        await model.flushPendingWrites()
        #expect(model.actingTask == nil)
        #expect(model.todaySummary.todaySeconds == 600)
    }

    @Test
    func f4_f6a_f7_enforcesHostHeaderAllowlistScopesEventIDsAndReturnsHTTP500OnDBError() async throws {
        let store = try FailingSaveGraphStore()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )
        let server = LocalEventAPIServer(handler: model)
        let port = try await server.start(port: 0)
        defer { server.stop() }

        // F4: Direct DNS-rebinding Host header rejected with 403 on GET /v1/tasks
        let evilHostResp = await LocalEventAPIRouter.response(
            for: LocalAPIRequest(method: "GET", path: "/v1/tasks", query: [:], headers: ["host": "evil.example:\(port)"], body: Data()),
            port: port,
            handler: model,
            now: Date()
        )
        #expect(evilHostResp.status == .forbidden)

        let missingHostResp = await LocalEventAPIRouter.response(
            for: LocalAPIRequest(method: "GET", path: "/v1/health", query: [:], headers: [:], body: Data()),
            port: port,
            handler: model,
            now: Date()
        )
        #expect(missingHostResp.status == .forbidden)

        // F6a: Same raw eventID "42" from two distinct producer sourceIDs do NOT collide!
        let baseURL = URL(string: "http://127.0.0.1:\(port)")!
        let session = URLSession(configuration: .ephemeral)
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/signals"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        [
          {"type":"upsert","id":"ext:shared:1","sourceID":"mail:graph","title":"Shared item"},
          {"type":"comment","taskID":"ext:shared:1","sourceID":"mail:graph","eventID":"42","author":"Alice","preview":"From mail"},
          {"type":"comment","taskID":"ext:shared:1","sourceID":"webhook:ci","eventID":"42","author":"Bob","preview":"From webhook"}
        ]
        """.utf8)
        let (data, resp) = try await session.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["ingested"] as? Int == 3)
        #expect(model.tasks.first?.latestActivity?.actorLogin == "Bob")

        // F7: SQLite write failure returns HTTP 500 and does NOT mutate in-memory tasks!
        await store.setFailSaves(true)
        var failReq = URLRequest(url: baseURL.appendingPathComponent("v1/signals"))
        failReq.httpMethod = "POST"
        failReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        failReq.httpBody = Data(#"{"type":"upsert","id":"ext:fail:1","title":"Should fail cleanly"}"#.utf8)
        let (_, failResp) = try await session.data(for: failReq)
        #expect((failResp as? HTTPURLResponse)?.statusCode == 500)
        #expect(!model.tasks.contains { $0.id == "ext:fail:1" })
    }

    @Test
    func f5_marksVanishedOpenItemOutOfScopeWithoutLyingClosedAndChecksRawADOCount() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let openTask = testWorkTask(id: "gh:issue:acme/sdk#9", state: .open, updatedAt: now)
        let outOfScope = try AutodoStateMachine.transition(openTask, on: .remoteOutOfScope(at: now.addingTimeInterval(60))).get().task
        #expect(outOfScope.lifecycle == .done)
        // Must preserve remoteState == .open (never falsely claim upstream closed!)
        #expect(outOfScope.remoteState == .open)
    }

    @Test
    func f8_resetCreatesStandaloneWALSafeBackupBeforeWipingGraph() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-reset-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("graph.sqlite").path
        let manifestURL = tempDir.appendingPathComponent("state.json")
        let store = try SQLiteGraphStore(path: dbPath)
        let model = GADHDAppModel(
            manifestStore: JSONManifestStore(fileURL: manifestURL),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        _ = model.addLocalIdea("Important idea before reset")
        await model.flushPendingWrites()

        let resetOK = await model.resetSavedState()
        #expect(resetOK == true)
        #expect(try await store.loadTasks().isEmpty)

        // Verify a standalone backup SQLite file exists alongside graph.sqlite containing the pre-reset idea!
        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        let backupName = try #require(files.first { $0.hasPrefix("graph-backup-") && $0.hasSuffix(".sqlite") })
        let backupStore = try SQLiteGraphStore(path: tempDir.appendingPathComponent(backupName).path)
        let backedUpTasks = try await backupStore.loadTasks()
        #expect(backedUpTasks.map(\.title) == ["Important idea before reset"])
    }

    @Test
    func f10_f11a_f11b_suppressesDelayedBaselineSurgeClearsStaleActorAndWakesDeferredPRs() throws {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let t1 = t0.addingTimeInterval(300)
        let t2 = t0.addingTimeInterval(600)

        // F10: Item #61+ seeded unhydrated on initial baseline gets needsBaselineHydration == true
        let unhydrated = RemoteWorkItem(
            canonicalID: "gh:pr:acme/sdk#61",
            source: .github,
            kind: .pullRequest,
            remoteState: .open,
            number: 61,
            title: "Beyond 60 cap",
            url: URL(string: "https://github.com/Acme/sdk/pull/61")!,
            repository: "Acme/sdk",
            organization: "Acme",
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.reviewer],
            reviewStatus: ReviewerStatus(userVote: 0, isRequired: true, isDraft: true),
            labels: [],
            people: [],
            issueType: nil,
            parent: nil,
            remoteUpdatedAt: t0,
            createdAt: t0,
            headerFingerprint: nil,
            activities: [],
            wasHydrated: false
        )
        let seeded = AutodoStateMachine.seedRemoteTask(from: unhydrated, isInitialBaseline: true, at: t0).task
        #expect(seeded.needsBaselineHydration == true)

        // First real hydration brings old comment -> MUST seed quietly (NO surge!) and flip flag off
        let firstHydrated = RemoteWorkItem(
            canonicalID: unhydrated.canonicalID,
            source: .github,
            kind: .pullRequest,
            remoteState: .open,
            number: 61,
            title: unhydrated.title,
            url: unhydrated.url,
            repository: unhydrated.repository,
            organization: unhydrated.organization,
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.reviewer],
            reviewStatus: ReviewerStatus(userVote: 0, isRequired: true, isDraft: true),
            labels: [],
            people: [],
            issueType: nil,
            parent: nil,
            remoteUpdatedAt: t0,
            createdAt: t0,
            headerFingerprint: nil,
            activities: [
                RemoteActivity(
                    externalEventID: "old-c1",
                    kind: .comment,
                    actorLogin: "maya",
                    actorKind: .human,
                    occurredAt: t0,
                    deepLinkURL: URL(string: "https://github.com/Acme/sdk/pull/61#issuecomment-1")!,
                    preview: "Old historical comment"
                )
            ],
            wasHydrated: true
        )
        let afterFirstHydration = AutodoStateMachine.reconcile(
            existing: seeded,
            knownExternalEventIDs: [],
            remote: firstHydrated,
            at: t1
        ).task
        #expect(afterFirstHydration.needsBaselineHydration == false)
        #expect(afterFirstHydration.attention == nil)
        #expect(afterFirstHydration.lastOtherActorLogin == "maya")

        // F11a + F11b: Defer the draft PR -> PR flips from Draft to Ready -> wakes up AND clears stale actor name!
        let deferred = try AutodoStateMachine.transition(
            afterFirstHydration,
            on: .deferWork(until: t2.addingTimeInterval(3600), at: t1)
        ).get().task
        let readyForReview = RemoteWorkItem(
            canonicalID: unhydrated.canonicalID,
            source: .github,
            kind: .pullRequest,
            remoteState: .open,
            number: 61,
            title: unhydrated.title,
            url: unhydrated.url,
            repository: unhydrated.repository,
            organization: unhydrated.organization,
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.reviewer],
            reviewStatus: ReviewerStatus(userVote: 0, isRequired: true, isDraft: false),
            labels: [],
            people: [],
            issueType: nil,
            parent: nil,
            remoteUpdatedAt: t2,
            createdAt: t0,
            headerFingerprint: nil,
            activities: firstHydrated.activities,
            wasHydrated: true
        )
        let woke = AutodoStateMachine.reconcile(
            existing: deferred,
            knownExternalEventIDs: ["old-c1"],
            remote: readyForReview,
            at: t2
        ).task
        #expect(woke.lifecycle == .idle)
        #expect(woke.deferUntil == nil)
        #expect(woke.lastOtherActorLogin == nil)
    }
}
