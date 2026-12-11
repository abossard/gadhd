import Foundation

// MARK: - Command Undo History (DP16 CommandUndoHistory)

/// The exact before and after images of one user command.
/// A task ID or a binding scope is present only when the command can change it.
/// A `nil` image means that the task or the binding did not exist.
struct UndoDelta: Equatable, Sendable {
    let tasksBefore: [String: WorkTask?]
    let tasksAfter: [String: WorkTask?]
    let pinnedIDsBefore: [String]
    let pinnedIDsAfter: [String]
    let filtersBefore: AssignedItemFilters
    let filtersAfter: AssignedItemFilters
    let focusOnlyBefore: Bool
    let focusOnlyAfter: Bool
    let bindingsBefore: [WorkspaceBindingScope: WorkspaceBinding?]
    let bindingsAfter: [WorkspaceBindingScope: WorkspaceBinding?]
    let searchQueryBefore: String
    let searchQueryAfter: String
    /// The lines that the command sealed, as they were before. Undo writes them back.
    let linesBefore: [AutodoLine]
    /// The lines that the command sealed or created, as they are after. Redo writes them back.
    let linesAfter: [AutodoLine]
    /// The local ideas that the command hides in the store but does not delete.
    let softDeletedIDsBefore: Set<String>
    let softDeletedIDsAfter: Set<String>
    /// `true` when the command itself clears `attention`, as `ACT` and a dismissal do.
    /// An undo then restores the earlier `attention`. Any other undo keeps a newer remote alert.
    let ownsAttentionChange: Bool

    init(
        tasksBefore: [String: WorkTask?],
        tasksAfter: [String: WorkTask?],
        pinnedIDsBefore: [String],
        pinnedIDsAfter: [String],
        filtersBefore: AssignedItemFilters,
        filtersAfter: AssignedItemFilters,
        focusOnlyBefore: Bool,
        focusOnlyAfter: Bool,
        bindingsBefore: [WorkspaceBindingScope: WorkspaceBinding?],
        bindingsAfter: [WorkspaceBindingScope: WorkspaceBinding?],
        searchQueryBefore: String = "",
        searchQueryAfter: String = "",
        linesBefore: [AutodoLine] = [],
        linesAfter: [AutodoLine] = [],
        softDeletedIDsBefore: Set<String> = [],
        softDeletedIDsAfter: Set<String> = [],
        ownsAttentionChange: Bool = false
    ) {
        self.tasksBefore = tasksBefore
        self.tasksAfter = tasksAfter
        self.pinnedIDsBefore = pinnedIDsBefore
        self.pinnedIDsAfter = pinnedIDsAfter
        self.filtersBefore = filtersBefore
        self.filtersAfter = filtersAfter
        self.focusOnlyBefore = focusOnlyBefore
        self.focusOnlyAfter = focusOnlyAfter
        self.bindingsBefore = bindingsBefore
        self.bindingsAfter = bindingsAfter
        self.searchQueryBefore = searchQueryBefore
        self.searchQueryAfter = searchQueryAfter
        self.linesBefore = linesBefore
        self.linesAfter = linesAfter
        self.softDeletedIDsBefore = softDeletedIDsBefore
        self.softDeletedIDsAfter = softDeletedIDsAfter
        self.ownsAttentionChange = ownsAttentionChange
    }

    /// The line images follow the task images, so they never make a step on their own.
    var isNoOp: Bool {
        tasksBefore == tasksAfter
            && pinnedIDsBefore == pinnedIDsAfter
            && filtersBefore == filtersAfter
            && focusOnlyBefore == focusOnlyAfter
            && bindingsBefore == bindingsAfter
            && searchQueryBefore == searchQueryAfter
    }

    /// The tasks whose `attention` this command changed itself.
    fileprivate var attentionOwnedTaskIDs: Set<String> {
        guard ownsAttentionChange else { return [] }
        return Set(tasksBefore.keys).union(tasksAfter.keys).filter { taskID in
            (tasksBefore[taskID] ?? nil)?.attention != (tasksAfter[taskID] ?? nil)?.attention
        }
    }
}

struct UndoHistoryEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    /// One action in short words, such as `Act: Fix token refresh`.
    let summary: String
    let delta: UndoDelta
}

/// The net change of one step or of a jump over many steps.
/// A `nil` task snapshot deletes the task, or hides it when `softDeletedTaskIDs` names it.
/// A `nil` binding snapshot deletes the binding.
struct UndoStepPatch: Equatable, Sendable {
    let taskSnapshots: [String: WorkTask?]
    /// The latest image of each line that the steps touched.
    let lineSnapshots: [AutodoLine]
    let softDeletedTaskIDs: Set<String>
    let pinnedIDs: [String]
    let filters: AssignedItemFilters
    let searchQuery: String
    let focusOnlyMode: Bool
    let bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    /// The tasks whose `attention` one of the steps changed itself. For these, the snapshot decides `attention`.
    let attentionOwnedTaskIDs: Set<String>
    let description: String

    /// The task images to write over `liveTasks`.
    /// A remote task that got newer remote data after the step keeps that data, so no undo hides a newer comment.
    func restoredTaskSnapshots(over liveTasks: [String: WorkTask]) -> [String: WorkTask?] {
        var restored: [String: WorkTask?] = [:]
        for (taskID, snapshot) in taskSnapshots {
            restored.updateValue(snapshot.map { restoredTask($0, over: liveTasks[taskID]) }, forKey: taskID)
        }
        return restored
    }

    private func restoredTask(_ snapshot: WorkTask, over live: WorkTask?) -> WorkTask {
        guard let live, snapshot.source != .local, live.hasNewerRemoteData(than: snapshot) else {
            return snapshot
        }
        var restored = snapshot
        restored.latestActivity = live.latestActivity
        restored.remoteUpdatedAt = live.remoteUpdatedAt
        restored.hydratedRemoteUpdatedAt = live.hydratedRemoteUpdatedAt
        restored.lastOtherActivityAt = live.lastOtherActivityAt
        restored.lastOtherActorLogin = live.lastOtherActorLogin
        restored.needsBaselineHydration = live.needsBaselineHydration
        restored.baselineActivityCutoffAt = live.baselineActivityCutoffAt
        restored.roles = live.roles
        restored.reviewStatus = live.reviewStatus
        restored.labels = live.labels
        restored.title = live.title
        restored.parent = live.parent
        // A done or forgotten task shows no alert. A command that cleared `attention` gets its own snapshot back.
        if let liveAttention = live.attention,
           liveAttention.externalEventID != snapshot.attention?.externalEventID,
           !attentionOwnedTaskIDs.contains(snapshot.id),
           snapshot.lifecycle != .done,
           snapshot.lifecycle != .forgotten {
            restored.attention = liveAttention
        }
        return restored
    }
}

private extension WorkTask {
    func hasNewerRemoteData(than snapshot: WorkTask) -> Bool {
        remoteUpdatedAt > snapshot.remoteUpdatedAt
            || hydratedRemoteUpdatedAt != snapshot.hydratedRemoteUpdatedAt
            || latestActivity?.externalEventID != snapshot.latestActivity?.externalEventID
    }
}

/// Linear command history with a cursor. `entries[0..<cursor]` are the steps to undo.
/// `entries[cursor...]` are the steps to redo. A new command removes the steps to redo.
struct UndoHistoryEngine: Equatable, Sendable {
    static let defaultCapacity = 100

    let capacity: Int
    private(set) var entries: [UndoHistoryEntry] = []
    private(set) var cursor: Int = 0

    init(capacity: Int = UndoHistoryEngine.defaultCapacity) {
        self.capacity = max(0, capacity)
    }

    var canUndo: Bool { cursor > 0 }
    var canRedo: Bool { cursor < entries.count }
    var undoCount: Int { cursor }
    var redoCount: Int { entries.count - cursor }
    var nextUndoSummary: String? { canUndo ? entries[cursor - 1].summary : nil }
    var nextRedoSummary: String? { canRedo ? entries[cursor].summary : nil }

    mutating func record(summary: String, delta: UndoDelta, at now: Date = Date()) {
        guard !delta.isNoOp else { return }
        if cursor < entries.count {
            entries.removeSubrange(cursor..<entries.count)
        }
        entries.append(UndoHistoryEntry(id: UUID(), timestamp: now, summary: summary, delta: delta))
        if entries.count > capacity {
            entries.removeFirst()
        }
        cursor = entries.count
    }

    mutating func stepBackward() -> UndoStepPatch? {
        jump(toCursor: cursor - 1)
    }

    mutating func stepForward() -> UndoStepPatch? {
        jump(toCursor: cursor + 1)
    }

    /// Moves the cursor and returns ONE patch for all steps on the way, so a long jump is one write.
    mutating func jump(toCursor targetCursor: Int) -> UndoStepPatch? {
        let target = min(max(targetCursor, 0), entries.count)
        guard target != cursor else { return nil }
        let movePatch = composedPatch(to: target)
        cursor = target
        return movePatch
    }

    mutating func clear() {
        entries.removeAll()
        cursor = 0
    }

    private func composedPatch(to target: Int) -> UndoStepPatch {
        let isUndo = target < cursor
        // Steps in the order in which they apply: newest first for undo, oldest first for redo.
        let steps = isUndo ? Array(entries[target..<cursor].reversed()) : Array(entries[cursor..<target])

        var taskSnapshots: [String: WorkTask?] = [:]
        var bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?] = [:]
        var lineSnapshots: [AutodoLine] = []
        var softDeletedTaskIDs: Set<String> = []
        var attentionOwnedTaskIDs: Set<String> = []
        for step in steps {
            let delta = step.delta
            taskSnapshots.merge(isUndo ? delta.tasksBefore : delta.tasksAfter) { _, later in later }
            bindingSnapshots.merge(isUndo ? delta.bindingsBefore : delta.bindingsAfter) { _, later in later }
            softDeletedTaskIDs.formUnion(isUndo ? delta.softDeletedIDsBefore : delta.softDeletedIDsAfter)
            attentionOwnedTaskIDs.formUnion(delta.attentionOwnedTaskIDs)
            // The line that applies last wins, so the patch keeps one image for each line.
            for line in isUndo ? delta.linesBefore : delta.linesAfter {
                if let index = lineSnapshots.firstIndex(where: { $0.id == line.id }) {
                    lineSnapshots[index] = line
                } else {
                    lineSnapshots.append(line)
                }
            }
        }

        // Pins, filters, search, and Focus-only mode are whole values. The last step to apply decides them.
        let last = steps[steps.count - 1]
        let verb = isUndo ? "Undo" : "Redo"
        return UndoStepPatch(
            taskSnapshots: taskSnapshots,
            lineSnapshots: lineSnapshots,
            softDeletedTaskIDs: softDeletedTaskIDs,
            pinnedIDs: isUndo ? last.delta.pinnedIDsBefore : last.delta.pinnedIDsAfter,
            filters: isUndo ? last.delta.filtersBefore : last.delta.filtersAfter,
            searchQuery: isUndo ? last.delta.searchQueryBefore : last.delta.searchQueryAfter,
            focusOnlyMode: isUndo ? last.delta.focusOnlyBefore : last.delta.focusOnlyAfter,
            bindingSnapshots: bindingSnapshots,
            attentionOwnedTaskIDs: attentionOwnedTaskIDs,
            description: steps.count == 1 ? "\(verb) \(last.summary)" : "\(verb) \(steps.count) steps"
        )
    }
}
