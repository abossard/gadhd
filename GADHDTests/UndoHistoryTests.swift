import Foundation
import Testing
@testable import GADHD

@Suite("100-step Undo/Redo & History engine")
struct UndoHistoryTests {
    @Test
    func enforces100StepCapacityAndRewindsAndFastForwardsAll100Steps() {
        var engine = UndoHistoryEngine(capacity: 100)
        let base = Date(timeIntervalSince1970: 1_780_000_000)

        var previousTask: WorkTask? = nil
        for step in 1...115 {
            let now = base.addingTimeInterval(TimeInterval(step * 10))
            let nextTask = testWorkTask(id: "local:seq", source: .local, kind: .idea, title: "Step \(step)", updatedAt: now)
            let delta = UndoDelta(
                tasksBefore: ["local:seq": previousTask],
                tasksAfter: ["local:seq": nextTask],
                pinnedIDsBefore: [],
                pinnedIDsAfter: [],
                filtersBefore: .initial,
                filtersAfter: .initial,
                focusOnlyBefore: false,
                focusOnlyAfter: false,
                bindingsBefore: [:],
                bindingsAfter: [:]
            )
            engine.record(summary: "Edit step \(step)", delta: delta, at: now)
            previousTask = nextTask
        }

        // Strict 100-step cap: oldest 15 dropped, entries hold steps 16...115
        #expect(engine.entries.count == 100)
        #expect(engine.cursor == 100)
        #expect(engine.undoCount == 100)
        #expect(engine.redoCount == 0)
        #expect(engine.entries.first?.summary == "Edit step 16")
        #expect(engine.entries.last?.summary == "Edit step 115")

        // Jump all 100 steps backward in ONE composed patch -> restores step 15 pre-image!
        let rewindPatch = engine.jump(toCursor: 0)
        #expect(engine.cursor == 0)
        #expect(engine.canUndo == false)
        #expect(engine.canRedo == true)
        #expect(engine.redoCount == 100)
        #expect(rewindPatch?.taskSnapshots["local:seq"]??.title == "Step 15")

        // Jump all 100 steps forward -> restores step 115 post-image!
        let forwardPatch = engine.jump(toCursor: 100)
        #expect(engine.cursor == 100)
        #expect(engine.canRedo == false)
        #expect(forwardPatch?.taskSnapshots["local:seq"]??.title == "Step 115")

        // Step backward 3 times then record a new action -> truncates redo branch cleanly!
        _ = engine.stepBackward()
        _ = engine.stepBackward()
        _ = engine.stepBackward()
        #expect(engine.cursor == 97)
        #expect(engine.redoCount == 3)

        let branchTask = testWorkTask(id: "local:seq", source: .local, kind: .idea, title: "Branch", updatedAt: base)
        let branchDelta = UndoDelta(
            tasksBefore: ["local:seq": previousTask],
            tasksAfter: ["local:seq": branchTask],
            pinnedIDsBefore: [],
            pinnedIDsAfter: [],
            filtersBefore: .initial,
            filtersAfter: .initial,
            focusOnlyBefore: false,
            focusOnlyAfter: false,
            bindingsBefore: [:],
            bindingsAfter: [:]
        )
        engine.record(summary: "Branch edit", delta: branchDelta, at: base)
        #expect(engine.cursor == 98)
        #expect(engine.entries.count == 98)
        #expect(engine.canRedo == false)
    }

    @Test
    @MainActor
    func undoesAndRedoesEveryAppActionPersistsToSQLiteAndNeverRelaunchesWorkspace() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-undo-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("undo-e2e.sqlite").path
        let graphStore = try SQLiteGraphStore(path: dbPath)
        let launcher = StubWorkspaceLauncher()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: graphStore,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            deferDelayProvider: FixedDeferDelayProvider(seconds: 7200),
            workspaceLauncher: launcher
        )

        let t0 = Date(timeIntervalSince1970: 1_780_000_000)

        // 1. Add two ideas
        let idea1 = try #require(model.addLocalIdea("Idea alpha", at: t0))
        let idea2 = try #require(model.addLocalIdea("Idea beta", at: t0.addingTimeInterval(10)))
        // 2. Act on idea1, then Act on idea2 (implicit UN-ACT on idea1!)
        model.act(taskID: idea1.id, launchContext: true, at: t0.addingTimeInterval(20))
        model.act(taskID: idea2.id, launchContext: true, at: t0.addingTimeInterval(120))
        // 3. Defer idea1, Forget idea2, Pin, Filter, WorkspaceBinding
        model.deferTask(taskID: idea1.id, at: t0.addingTimeInterval(130))
        model.forgetTask(taskID: idea2.id, at: t0.addingTimeInterval(140))
        model.setSourceFilter(.local)
        model.saveWorkspaceBinding(
            WorkspaceBinding(
                scope: .item(taskID: idea1.id),
                webpageURL: nil,
                workspaceFolderURL: URL(fileURLWithPath: "/tmp"),
                folderBookmarkData: nil,
                terminalCommand: nil,
                confirmedAt: t0.addingTimeInterval(150)
            )
        )
        await model.flushPendingWrites()

        let launchCountBeforeUndo = await launcher.recordedCalls().count
        #expect(launchCountBeforeUndo == 2)
        #expect(model.undoHistory.cursor == 8)

        // Undo binding -> binding removed
        model.undo()
        #expect(model.workspaceBindings.isEmpty)

        // Undo filter -> filter restored to .all
        model.undo()
        #expect(model.manifest.filters.source == .all)

        // Undo forget idea2 -> idea2 returns to Acting!
        model.undo()
        #expect(model.actingTask?.id == idea2.id)
        #expect(model.forgottenTasks.isEmpty)

        // Undo defer idea1 -> idea1 returns to Idle!
        model.undo()
        #expect(model.deferredTasks.isEmpty)
        #expect(model.tasks.first { $0.id == idea1.id }?.lifecycle == .idle)

        // Undo Act on idea2 -> idea1 is Acting again and idea2 is Idle!
        model.undo()
        #expect(model.actingTask?.id == idea1.id)
        #expect(model.tasks.first { $0.id == idea2.id }?.lifecycle == .idle)

        // Jump all the way back to cursor 0 -> BOTH ideas removed from memory and SQLite!
        model.jumpToHistoryCursor(0)
        await model.flushPendingWrites()
        #expect(model.tasks.isEmpty)
        let reopenedEmpty = try SQLiteGraphStore(path: dbPath)
        #expect(try await reopenedEmpty.loadTasks().isEmpty)

        // Jump forward all the way to cursor 8 -> EVERY task, state, filter, and binding restored!
        model.jumpToHistoryCursor(8)
        await model.flushPendingWrites()
        #expect(model.deferredTasks.map(\.id) == [idea1.id])
        #expect(model.forgottenTasks.map(\.id) == [idea2.id])
        #expect(model.manifest.filters.source == .local)
        #expect(model.workspaceBindings.count == 1)

        // Reopen SQLite from disk to prove undo/redo persisted cleanly
        let reopenedFinal = try SQLiteGraphStore(path: dbPath)
        let persistedTasks = try await reopenedFinal.loadTasks()
        #expect(persistedTasks.first { $0.id == idea1.id }?.lifecycle == .deferred)
        #expect(persistedTasks.first { $0.id == idea2.id }?.lifecycle == .forgotten)
        #expect(try await reopenedFinal.listWorkspaceBindings().count == 1)

        // Undo and Redo MUST NEVER trigger external workspace launches!
        #expect(await launcher.recordedCalls().count == launchCountBeforeUndo)
    }

    @Test
    @MainActor
    func undoRestoresAMergeAcrossMemoryAndSQLite() async throws {
        let store = try makeMemoryGraphStore()
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession()
        )
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let lead = try #require(model.addLocalIdea("Lead item", at: now))
        let member = try #require(model.addLocalIdea("Member item", at: now.addingTimeInterval(1)))

        model.merge(taskID: member.id, into: lead.id, at: now.addingTimeInterval(2))
        #expect(model.tasks.first { $0.id == member.id }?.mergedInto == lead.id)
        #expect(model.visibleTasks.map(\.id) == [lead.id])

        model.undo()
        await model.flushPendingWrites()
        #expect(model.tasks.first { $0.id == member.id }?.mergedInto == nil)
        #expect(Set(model.visibleTasks.map(\.id)) == [lead.id, member.id])
        #expect(
            try await store.loadTasks().first { $0.id == member.id }?.mergedInto == nil
        )

        model.redo()
        await model.flushPendingWrites()
        #expect(model.tasks.first { $0.id == member.id }?.mergedInto == lead.id)
        #expect(
            try await store.loadTasks().first { $0.id == member.id }?.mergedInto == lead.id
        )
    }
}
