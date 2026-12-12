import Foundation
import os
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

protocol GraphStoring: Sendable {
    func loadTasks() async throws -> [WorkTask]
    func saveTransition(_ output: AutodoTransitionOutput) async throws
    func saveTransitions(_ outputs: [AutodoTransitionOutput]) async throws
    func saveAgentTransition(
        _ output: AutodoTransitionOutput,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult
    func agentEventExists(
        agentID: String,
        idempotencyKey: String
    ) async throws -> Bool
    func saveAgentTransitions(
        _ outputs: [AutodoTransitionOutput],
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) async throws -> GraphEventAppendResult
    func appendAgentEvent(
        taskID: String,
        eventType: AgentEventType,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?,
        summary: String,
        at occurredAt: Date
    ) async throws -> GraphEventAppendResult
    func knownExternalEventIDs(provider: WorkSource) async throws -> Set<String>
    func sessionHistory(forTaskID taskID: String) async throws -> [AutodoLine]
    /// Every line of the tasks, also the lines of a task that `softDeleteTask(id:)` hides.
    func lines(forTaskIDs taskIDs: [String]) async throws -> [AutodoLine]
    func ancestorChain(forTaskID taskID: String) async throws -> [GraphNodeSummary]
    func todayWorkSummary(now: Date) async throws -> WorkTimeSummary
    func itemCounts() async throws -> [String: ItemCounts]
    func itemMetadata(forTaskIDs taskIDs: [String]) async throws -> [String: ItemMetadataBundle]
    func recentAgentEvents(
        taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent]
    /// Hides one task from `loadTasks()` and from the daily summary. Its lines and events stay, so `restoreState` can bring it back whole.
    func softDeleteTask(id: String) async throws
    /// Removes one task with its lines and events for good.
    func deleteTask(id: String) async throws
    func deleteTasks(provider: WorkSource) async throws
    func deleteTasks(provider: WorkSource, organization: String) async throws
    func clearAll() async throws
    /// Writes exact task, line, and binding images in one transaction.
    /// A task image shows the task again. A `nil` task image hides the task when `softDeletedTaskIDs` has its ID, and deletes it for good if not.
    /// A line image replaces the stored line. A line of a missing task is skipped. A `nil` binding image deletes the binding.
    func restoreState(
        taskSnapshots: [String: WorkTask?],
        lineSnapshots: [AutodoLine],
        softDeletedTaskIDs: Set<String>,
        bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    ) async throws
    /// Looks for an item binding first, then for a repository binding.
    func loadWorkspaceBinding(taskID: String, repositoryKey: String?) async throws -> WorkspaceBinding?
    func saveWorkspaceBinding(_ binding: WorkspaceBinding) async throws
    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) async throws
    func listWorkspaceBindings() async throws -> [WorkspaceBinding]
    func databasePath() async -> String
    /// Writes a consistent copy of the database, with all committed WAL data, and replaces any file at `destinationPath`.
    func backup(toFilePath destinationPath: String) async throws
}

/// Deep module wrapping macOS's built-in SQLite3 (`libsqlite3`) as an actor-isolated local graph store.
/// Enforces WAL mode, foreign keys, `STRICT` tables, `WITH RECURSIVE` parent traversal,
/// DB-level external event deduplication (`UNIQUE(provider, external_event_id)`), and explicit `ended_at`
/// indexing for work-session rollups.
actor SQLiteGraphStore: GraphStoring {
    private static let logger = Logger(
        subsystem: "com.abossard.GADHD",
        category: "graph-store"
    )

    nonisolated(unsafe) private var db: OpaquePointer?
    private let path: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// `:memory:` opens a private in-memory database. Any other path opens or creates that file.
    init(path: String = SQLiteGraphStore.defaultDatabasePath()) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.encoder = encoder
        self.decoder = decoder

        let resolvedPath = path == ":memory:" ? path : (path as NSString).expandingTildeInPath
        self.path = resolvedPath

        if resolvedPath != ":memory:" {
            let directory = URL(fileURLWithPath: resolvedPath).deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw GraphStoreError.openFailed(error.localizedDescription)
            }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(resolvedPath, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(result)"
            if let handle { sqlite3_close(handle) }
            throw GraphStoreError.openFailed(message)
        }
        self.db = handle

        try Self.bootstrap(handle)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    static func defaultDatabasePath() -> String {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
        return appSupport
            .appendingPathComponent("com.abossard.GADHD", isDirectory: true)
            .appendingPathComponent("graph.sqlite")
            .path
    }

    // MARK: - GraphStoring API

    func loadTasks() throws -> [WorkTask] {
        let sql = """
        SELECT payload_json FROM nodes
        WHERE kind = 'task' AND deleted_at IS NULL
        ORDER BY rank_ts DESC, id ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var tasks: [WorkTask] = []
        var corruptCount = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cString = sqlite3_column_text(stmt, 0) else { continue }
            let data = Data(String(cString: cString).utf8)
            do {
                tasks.append(try decoder.decode(WorkTask.self, from: data))
            } catch {
                corruptCount += 1
                Self.logger.error("Skipped unreadable task row in graph.sqlite: \(error.localizedDescription, privacy: .public)")
            }
        }
        if corruptCount > 0 && tasks.isEmpty {
            throw GraphStoreError.executionFailed("Saved task records could not be decoded (\(corruptCount) unreadable rows).")
        }
        return tasks
    }

    func saveTransition(_ output: AutodoTransitionOutput) throws {
        try saveTransitions([output])
    }

    func saveTransitions(_ outputs: [AutodoTransitionOutput]) throws {
        guard !outputs.isEmpty else { return }
        try inTransaction {
            for output in outputs {
                try persistOutput(output)
            }
            let nowTS = Date().timeIntervalSince1970
            for output in outputs {
                try persistMergedIntoEdge(for: output.task, nowTS: nowTS)
            }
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
    ) throws -> GraphEventAppendResult {
        guard try taskProvider(id: taskID) != nil else {
            throw GraphStoreError.executionFailed("The item does not exist.")
        }
        let metadataJSON = try metadata.map { try encodeString($0) }
        let event = AutodoGraphEventRecord(
            taskID: taskID,
            provider: .local,
            externalEventID: Self.agentExternalEventID(
                agentID: agentID,
                idempotencyKey: idempotencyKey
            ),
            eventType: eventType.rawValue,
            actorLogin: nil,
            actorKind: .system,
            deepLinkURL: nil,
            summary: summary,
            occurredAt: occurredAt,
            agentID: agentID,
            metaJSON: metadataJSON
        )
        var result = GraphEventAppendResult.duplicate
        try inTransaction {
            result = try persistEvent(event, nowTS: Date().timeIntervalSince1970)
                ? .appended
                : .duplicate
        }
        return result
    }

    func saveAgentTransition(
        _ output: AutodoTransitionOutput,
        agentID: String,
        idempotencyKey: String,
        metadata: ItemMetadataBundle?
    ) throws -> GraphEventAppendResult {
        try saveAgentTransitions(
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
    ) throws -> GraphEventAppendResult {
        guard !outputs.isEmpty,
              let eventOutput = outputs.last(where: { !$0.graphEvents.isEmpty }),
              let event = eventOutput.graphEvents.last,
              event.taskID == eventOutput.task.id
        else {
            throw GraphStoreError.executionFailed("An agent operation must hold an event.")
        }
        let externalEventID = Self.agentExternalEventID(
            agentID: agentID,
            idempotencyKey: idempotencyKey
        )
        let metadataJSON = try metadata.map { try encodeString($0) }
        var result = GraphEventAppendResult.duplicate
        try inTransaction {
            if try hasExternalEventID(provider: .local, externalEventID: externalEventID) {
                result = .duplicate
                return
            }
            let attributed = AutodoGraphEventRecord(
                taskID: event.taskID,
                provider: .local,
                externalEventID: externalEventID,
                eventType: event.eventType,
                actorLogin: event.actorLogin,
                actorKind: event.actorKind,
                deepLinkURL: event.deepLinkURL,
                summary: event.summary,
                occurredAt: event.occurredAt,
                agentID: agentID,
                metaJSON: metadataJSON ?? event.metaJSON
            )
            for output in outputs {
                let graphEvents = output.graphEvents.map { outputEvent in
                    guard outputEvent == event else { return outputEvent }
                    return attributed
                }
                try persistOutput(
                    AutodoTransitionOutput(
                        task: output.task,
                        sealedLines: output.sealedLines,
                        createdLines: output.createdLines,
                        supersededEdges: output.supersededEdges,
                        graphEvents: graphEvents
                    )
                )
            }
            let nowTS = Date().timeIntervalSince1970
            for output in outputs {
                try persistMergedIntoEdge(for: output.task, nowTS: nowTS)
            }
            result = .appended
        }
        return result
    }

    func agentEventExists(
        agentID: String,
        idempotencyKey: String
    ) throws -> Bool {
        try hasExternalEventID(
            provider: .local,
            externalEventID: Self.agentExternalEventID(
                agentID: agentID,
                idempotencyKey: idempotencyKey
            )
        )
    }

    func knownExternalEventIDs(provider: WorkSource) throws -> Set<String> {
        let sql = """
        SELECT external_event_id FROM events
        WHERE provider = ? AND external_event_id IS NOT NULL;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        bindText(provider.rawValue, at: 1, to: stmt)
        var ids = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 0) {
                ids.insert(String(cString: cString))
            }
        }
        return ids
    }

    func sessionHistory(forTaskID taskID: String) throws -> [AutodoLine] {
        let sql = """
        SELECT n.payload_json
        FROM edges e
        JOIN nodes n ON n.id = e.from_id
        WHERE e.edge_type = 'for_task' AND e.to_id = ? AND n.kind = 'line'
        ORDER BY n.created_at DESC, n.rowid DESC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        bindText(taskID, at: 1, to: stmt)
        var lines: [AutodoLine] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 0) {
                let data = Data(String(cString: cString).utf8)
                do {
                    lines.append(try decoder.decode(AutodoLine.self, from: data))
                } catch {
                    Self.logger.error("Skipped unreadable line row: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        return lines
    }

    func lines(forTaskIDs taskIDs: [String]) throws -> [AutodoLine] {
        try taskIDs.flatMap { try sessionHistory(forTaskID: $0) }
    }

    func ancestorChain(forTaskID taskID: String) throws -> [GraphNodeSummary] {
        let sql = """
        WITH RECURSIVE ancestors(node_id, depth, path) AS (
            SELECT e.to_id, 1, ',' || ? || ',' || e.to_id || ','
            FROM edges e
            WHERE e.edge_type = 'child_of' AND e.from_id = ?
            UNION ALL
            SELECT e.to_id, a.depth + 1, a.path || e.to_id || ','
            FROM edges e
            JOIN ancestors a ON e.from_id = a.node_id
            WHERE e.edge_type = 'child_of'
              AND a.depth < 8
              AND instr(a.path, ',' || e.to_id || ',') = 0
        )
        SELECT n.id, n.title, n.web_url, a.depth
        FROM ancestors a
        JOIN nodes n ON n.id = a.node_id
        ORDER BY a.depth ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        bindText(taskID, at: 1, to: stmt)
        bindText(taskID, at: 2, to: stmt)
        var chain: [GraphNodeSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0) ?? ""
            let title = columnText(stmt, 1) ?? ""
            let url = columnText(stmt, 2).flatMap(URL.init(string:))
            let depth = Int(sqlite3_column_int(stmt, 3))
            chain.append(GraphNodeSummary(id: id, title: title, url: url, depth: depth))
        }
        return chain
    }

    func todayWorkSummary(now: Date) throws -> WorkTimeSummary {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now).timeIntervalSince1970
        let endOfDay = (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now)
            .timeIntervalSince1970

        let sql = """
        SELECT n.payload_json, t.payload_json
        FROM nodes n
        JOIN edges e ON e.from_id = n.id AND e.edge_type = 'for_task'
        JOIN nodes t ON t.id = e.to_id AND t.kind = 'task' AND t.deleted_at IS NULL
        WHERE n.kind = 'line'
          AND n.ended_at IS NOT NULL
          AND n.ended_at >= ? AND n.ended_at < ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startOfDay)
        sqlite3_bind_double(stmt, 2, endOfDay)

        var totalSeconds: TimeInterval = 0
        var sessionCount = 0
        var tagTotals: [String: TimeInterval] = [:]
        var personTotals: [String: TimeInterval] = [:]

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let lineJSON = columnText(stmt, 0),
                  let taskJSON = columnText(stmt, 1),
                  let line = try? decoder.decode(AutodoLine.self, from: Data(lineJSON.utf8)),
                  let duration = line.durationSeconds,
                  duration > 0
            else {
                continue
            }

            totalSeconds += duration
            sessionCount += 1

            if let task = try? decoder.decode(WorkTask.self, from: Data(taskJSON.utf8)) {
                for label in task.labels {
                    tagTotals[label, default: 0] += duration
                }
                for person in task.people {
                    personTotals[person, default: 0] += duration
                }
            }
        }

        let topTags = tagTotals
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { (name: $0.key, seconds: $0.value) }
        let topPeople = personTotals
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { (name: $0.key, seconds: $0.value) }

        let touchBreakdown = try touchCounts(from: startOfDay, to: endOfDay)

        return WorkTimeSummary(
            todaySeconds: totalSeconds,
            todaySessionCount: sessionCount,
            topTags: topTags,
            topPeople: topPeople,
            todayTouchCount: touchBreakdown.values.reduce(0, +),
            touchBreakdown: touchBreakdown
        )
    }

    func itemCounts() throws -> [String: ItemCounts] {
        let tasksStmt = try prepare("SELECT id FROM nodes WHERE kind = 'task';")
        defer { sqlite3_finalize(tasksStmt) }

        var result: [String: ItemCounts] = [:]
        while sqlite3_step(tasksStmt) == SQLITE_ROW {
            if let taskID = columnText(tasksStmt, 0) {
                result[taskID] = .zero
            }
        }

        let eventsStmt = try prepare("""
        SELECT task_id, event_type, agent_id, COUNT(*)
        FROM events
        GROUP BY task_id, event_type, agent_id;
        """)
        defer { sqlite3_finalize(eventsStmt) }

        while sqlite3_step(eventsStmt) == SQLITE_ROW {
            guard let taskID = columnText(eventsStmt, 0),
                  let eventType = columnText(eventsStmt, 1)
            else {
                continue
            }
            let agentID = columnText(eventsStmt, 2)
            let count = Int(sqlite3_column_int64(eventsStmt, 3))
            var addition = ItemCounts.zero

            if agentID != nil {
                if eventType != AgentEventType.attach.rawValue {
                    addition = ItemCounts(agent: count)
                }
            } else {
                switch eventType {
                case "touch_act":
                    addition = ItemCounts(act: count)
                case "touch_un_act":
                    addition = ItemCounts(unAct: count)
                case "touch_defer":
                    addition = ItemCounts(defer: count)
                case "touch_forget":
                    addition = ItemCounts(forget: count)
                case "touch_unforget":
                    addition = ItemCounts(unforget: count)
                case "touch_done":
                    addition = ItemCounts(done: count)
                case "touch_reopen":
                    addition = ItemCounts(reopen: count)
                default:
                    continue
                }
            }
            result[taskID] = (result[taskID] ?? .zero).adding(addition)
        }
        return result
    }

    func itemMetadata(
        forTaskIDs taskIDs: [String]
    ) throws -> [String: ItemMetadataBundle] {
        var result: [String: ItemMetadataBundle] = [:]
        var seen = Set<String>()
        for taskID in taskIDs where seen.insert(taskID).inserted {
            let stmt = try prepare("""
            SELECT meta_json
            FROM events
            WHERE task_id = ? AND meta_json IS NOT NULL
            ORDER BY occurred_at ASC, seq ASC;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(taskID, at: 1, to: stmt)

            var bundles: [ItemMetadataBundle] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let json = columnText(stmt, 0),
                      let bundle = try? decoder.decode(
                        ItemMetadataBundle.self,
                        from: Data(json.utf8)
                      )
                else {
                    continue
                }
                bundles.append(bundle)
            }
            result[taskID] = ItemMetadataBundle.project(bundles)
        }
        return result
    }

    func recentAgentEvents(
        taskID: String,
        limit: Int
    ) throws -> [AgentRecentEvent] {
        let boundedLimit = max(0, min(limit, 100))
        guard boundedLimit > 0 else { return [] }
        let stmt = try prepare("""
        SELECT event_type, agent_id, summary, occurred_at
        FROM events
        WHERE task_id = ? AND agent_id IS NOT NULL
        ORDER BY occurred_at DESC, seq DESC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(taskID, at: 1, to: stmt)
        sqlite3_bind_int64(stmt, 2, Int64(boundedLimit))

        var result: [AgentRecentEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let type = columnText(stmt, 0),
                  let agentID = columnText(stmt, 1),
                  let summary = columnText(stmt, 2)
            else {
                continue
            }
            result.append(
                AgentRecentEvent(
                    type: type,
                    agentID: agentID,
                    summary: summary,
                    at: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                )
            )
        }
        return result
    }

    /// Counts today's explicit user choices (`InteractionLedger`) by kind, without the `touch_` prefix.
    /// A hidden task (`softDeleteTask(id:)`) adds no touch.
    private func touchCounts(from startOfDay: Double, to endOfDay: Double) throws -> [String: Int] {
        // `_` is a LIKE wildcard, so the pattern escapes it.
        let sql = """
        SELECT e.event_type, COUNT(*) FROM events e
        LEFT JOIN nodes t ON t.id = e.task_id AND t.kind = 'task'
        WHERE e.event_type LIKE 'touch\\_%' ESCAPE '\\'
          AND e.agent_id IS NULL
          AND e.occurred_at >= ? AND e.occurred_at < ?
          AND t.deleted_at IS NULL
        GROUP BY e.event_type;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startOfDay)
        sqlite3_bind_double(stmt, 2, endOfDay)

        var counts: [String: Int] = [:]
        let prefixLength = AutodoGraphEventRecord.touchEventPrefix.count
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let eventType = columnText(stmt, 0) else { continue }
            counts[String(eventType.dropFirst(prefixLength))] = Int(sqlite3_column_int64(stmt, 1))
        }
        return counts
    }

    func softDeleteTask(id: String) throws {
        try markTaskDeleted(id: id, at: Date().timeIntervalSince1970)
    }

    func deleteTask(id: String) throws {
        try inTransaction {
            try deleteTaskRows(id: id)
        }
    }

    func deleteTasks(provider: WorkSource) throws {
        try inTransaction {
            try executeParameterized(
                "DELETE FROM nodes WHERE provider = ?;",
                bindings: [.text(provider.rawValue)]
            )
            try executeParameterized(
                "DELETE FROM events WHERE provider = ?;",
                bindings: [.text(provider.rawValue)]
            )
        }
    }

    func deleteTasks(provider: WorkSource, organization: String) throws {
        let targetOrg = organization.lowercased()
        let tasks = try loadTasks().filter {
            $0.source == provider && ($0.organization?.lowercased() == targetOrg)
        }
        try inTransaction {
            for task in tasks {
                try deleteTaskRows(id: task.id)
            }
        }
    }

    func clearAll() throws {
        try inTransaction {
            try executeSimple("DELETE FROM edges;")
            try executeSimple("DELETE FROM events;")
            try executeSimple("DELETE FROM nodes;")
            try executeSimple("DELETE FROM workspace_bindings;")
        }
    }

    func restoreState(
        taskSnapshots: [String: WorkTask?],
        lineSnapshots: [AutodoLine],
        softDeletedTaskIDs: Set<String>,
        bindingSnapshots: [WorkspaceBindingScope: WorkspaceBinding?]
    ) throws {
        guard !taskSnapshots.isEmpty || !lineSnapshots.isEmpty || !bindingSnapshots.isEmpty else { return }
        try inTransaction {
            let nowTS = Date().timeIntervalSince1970
            for (taskID, snapshot) in taskSnapshots {
                if let task = snapshot {
                    try persistOutput(AutodoTransitionOutput(
                        task: task,
                        sealedLines: [],
                        createdLines: [],
                        supersededEdges: [],
                        graphEvents: []
                    ))
                    try executeParameterized(
                        "UPDATE nodes SET deleted_at = NULL WHERE id = ?;",
                        bindings: [.text(task.id)]
                    )
                } else if softDeletedTaskIDs.contains(taskID) {
                    try markTaskDeleted(id: taskID, at: nowTS)
                } else {
                    try deleteTaskRows(id: taskID)
                }
            }
            for snapshot in taskSnapshots.values {
                if let task = snapshot {
                    try persistMergedIntoEdge(for: task, nowTS: nowTS)
                }
            }
            // Lines come after tasks, so every line finds its task row. The exact line image keeps the daily rollup right.
            for line in lineSnapshots {
                guard let provider = try taskProvider(id: line.taskID) else { continue }
                try persistLine(line, provider: provider, nowTS: nowTS)
            }
            for (scope, snapshot) in bindingSnapshots {
                if let binding = snapshot {
                    try saveWorkspaceBinding(binding)
                } else {
                    try deleteWorkspaceBinding(scope: scope)
                }
            }
        }
    }

    // MARK: - Workspace Bindings

    func loadWorkspaceBinding(taskID: String, repositoryKey: String?) throws -> WorkspaceBinding? {
        var scopes: [WorkspaceBindingScope] = [.item(taskID: taskID)]
        if let repositoryKey {
            scopes.append(.repository(canonicalKey: repositoryKey))
        }
        for scope in scopes {
            if let binding = try workspaceBinding(for: scope) {
                return binding
            }
        }
        return nil
    }

    func saveWorkspaceBinding(_ binding: WorkspaceBinding) throws {
        try executeParameterized(
            """
            INSERT INTO workspace_bindings(scope_key, scope_kind, payload_json, updated_at)
            VALUES(?, ?, ?, ?)
            ON CONFLICT(scope_key) DO UPDATE SET
                scope_kind = excluded.scope_kind,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(binding.scope.storageKey),
                .text(binding.scope.storageKind),
                .text(try encodeString(binding)),
                .double(binding.confirmedAt.timeIntervalSince1970)
            ]
        )
    }

    func deleteWorkspaceBinding(scope: WorkspaceBindingScope) throws {
        try executeParameterized(
            "DELETE FROM workspace_bindings WHERE scope_key = ?;",
            bindings: [.text(scope.storageKey)]
        )
    }

    func listWorkspaceBindings() throws -> [WorkspaceBinding] {
        let stmt = try prepare("""
        SELECT payload_json FROM workspace_bindings
        ORDER BY updated_at DESC, scope_key ASC;
        """)
        defer { sqlite3_finalize(stmt) }

        var bindings: [WorkspaceBinding] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let json = columnText(stmt, 0), let binding = decodeWorkspaceBinding(json) {
                bindings.append(binding)
            }
        }
        return bindings
    }

    func databasePath() -> String {
        path
    }

    func backup(toFilePath destinationPath: String) throws {
        guard path != ":memory:" else {
            throw GraphStoreError.executionFailed("A database in memory cannot be backed up.")
        }
        let fileManager = FileManager.default
        let destination = URL(fileURLWithPath: (destinationPath as NSString).expandingTildeInPath).standardizedFileURL

        // The old file goes away before the new one moves in, so the destination must never be a live file or a folder.
        // A file that does not exist cannot resolve its own symlinks, so the folder resolves and the name stays.
        func canonicalPath(_ url: URL) -> String {
            url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
        }
        let liveFiles = [path, "\(path)-wal", "\(path)-shm"].map { canonicalPath(URL(fileURLWithPath: $0)) }
        guard !liveFiles.contains(canonicalPath(destination)) else {
            throw GraphStoreError.executionFailed("The backup cannot replace the open database.")
        }
        var isFolder: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isFolder), isFolder.boolValue {
            throw GraphStoreError.executionFailed("The backup path is a folder.")
        }

        // `VACUUM INTO` needs a destination that does not exist. It writes to a staging file first,
        // so a failed backup keeps the previous one.
        let folder = destination.deletingLastPathComponent()
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try executeParameterized("VACUUM INTO ?;", bindings: [.text(staging.path)])
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            try? fileManager.removeItem(at: staging)
            if let storeError = error as? GraphStoreError {
                throw storeError
            }
            throw GraphStoreError.executionFailed("Cannot write the backup. \(error.localizedDescription)")
        }
    }

    private func workspaceBinding(for scope: WorkspaceBindingScope) throws -> WorkspaceBinding? {
        let stmt = try prepare("SELECT payload_json FROM workspace_bindings WHERE scope_key = ?;")
        defer { sqlite3_finalize(stmt) }

        bindText(scope.storageKey, at: 1, to: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW, let json = columnText(stmt, 0) else {
            return nil
        }
        return decodeWorkspaceBinding(json)
    }

    private func decodeWorkspaceBinding(_ json: String) -> WorkspaceBinding? {
        do {
            return try decoder.decode(WorkspaceBinding.self, from: Data(json.utf8))
        } catch {
            Self.logger.error("Skipped unreadable workspace binding: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Internal Persistence Helpers

    /// Removes the task row, its line rows, and its events. The caller owns the transaction.
    private func deleteTaskRows(id: String) throws {
        let deleteLinesSQL = """
        DELETE FROM nodes
        WHERE kind = 'line' AND id IN (
            SELECT from_id FROM edges WHERE edge_type = 'for_task' AND to_id = ?
        );
        """
        try executeParameterized(deleteLinesSQL, bindings: [.text(id)])
        try executeParameterized("DELETE FROM nodes WHERE id = ?;", bindings: [.text(id)])
        try executeParameterized("DELETE FROM events WHERE task_id = ?;", bindings: [.text(id)])
    }

    /// Hides the task row. Its lines and events stay. One statement is atomic, so the caller needs no transaction.
    private func markTaskDeleted(id: String, at timestamp: Double) throws {
        try executeParameterized(
            "UPDATE nodes SET deleted_at = ?, updated_at = ? WHERE id = ? AND kind = 'task';",
            bindings: [.double(timestamp), .double(timestamp), .text(id)]
        )
    }

    /// The provider of a stored task row, hidden or not. `nil` when the task has no row.
    private func taskProvider(id: String) throws -> WorkSource? {
        let stmt = try prepare("SELECT provider FROM nodes WHERE id = ? AND kind = 'task';")
        defer { sqlite3_finalize(stmt) }

        bindText(id, at: 1, to: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW, let raw = columnText(stmt, 0) else {
            return nil
        }
        return WorkSource(rawValue: raw)
    }

    private static func agentExternalEventID(
        agentID: String,
        idempotencyKey: String
    ) -> String {
        "agent:\(agentID):\(idempotencyKey)"
    }

    private func hasExternalEventID(
        provider: WorkSource,
        externalEventID: String
    ) throws -> Bool {
        let stmt = try prepare("""
        SELECT 1
        FROM events
        WHERE provider = ? AND external_event_id = ?
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(provider.rawValue, at: 1, to: stmt)
        bindText(externalEventID, at: 2, to: stmt)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func persistOutput(_ output: AutodoTransitionOutput) throws {
        let task = output.task
        let nowTS = Date().timeIntervalSince1970
        let taskJSON = try encodeString(task)

        try upsertNode(
            id: task.id,
            kind: "task",
            provider: task.source.rawValue,
            state: task.lifecycle.rawValue,
            title: task.title,
            webURL: task.url?.absoluteString,
            rankTS: task.rankTimestamp.timeIntervalSince1970,
            endedAt: nil,
            deferUntil: task.deferUntil?.timeIntervalSince1970,
            payloadJSON: taskJSON,
            createdAt: task.createdAt.timeIntervalSince1970,
            updatedAt: nowTS
        )

        // A multi-event output can create a line and seal it again. Sealed snapshots go last so they win.
        var persistedLineIDs = Set<String>()
        for line in output.createdLines + output.sealedLines {
            persistedLineIDs.insert(line.id)
            try persistLine(line, provider: task.source, nowTS: nowTS)
        }

        if let currentLine = task.currentLine, !persistedLineIDs.contains(currentLine.id) {
            try persistLine(currentLine, provider: task.source, nowTS: nowTS)
        }

        for edge in output.supersededEdges {
            try upsertEdge(
                type: "supersedes",
                fromID: edge.fromLineID,
                toID: edge.toLineID,
                createdAt: nowTS
            )
        }

        // Update current_line pointer edge
        try executeParameterized(
            "DELETE FROM edges WHERE edge_type = 'current_line' AND from_id = ?;",
            bindings: [.text(task.id)]
        )
        if let currentLine = task.currentLine {
            try upsertEdge(type: "current_line", fromID: task.id, toID: currentLine.id, createdAt: nowTS)
        }

        // Native parent edge (`child_of`) — always clean stale parent link first and refresh stub title/URL without clobbering task rows
        try executeParameterized(
            "DELETE FROM edges WHERE edge_type = 'child_of' AND from_id = ?;",
            bindings: [.text(task.id)]
        )
        if let parent = task.parent {
            let parentID = parent.canonicalID
            let parentSQL = """
            INSERT INTO nodes(
                id, kind, provider, state, title, web_url,
                rank_ts, ended_at, payload_json, created_at, updated_at
            ) VALUES (?, 'parent', ?, 'open', ?, ?, 0, NULL, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = CASE WHEN nodes.kind = 'task' THEN nodes.title ELSE excluded.title END,
                web_url = CASE WHEN nodes.kind = 'task' THEN nodes.web_url ELSE excluded.web_url END,
                updated_at = excluded.updated_at;
            """
            try executeParameterized(
                parentSQL,
                bindings: [
                    .text(parentID),
                    .text(task.source.rawValue),
                    .text(parent.title),
                    .text(parent.url.absoluteString),
                    .text(try encodeString(parent)),
                    .double(nowTS),
                    .double(nowTS)
                ]
            )
            try upsertEdge(type: "child_of", fromID: task.id, toID: parentID, createdAt: nowTS)
        }

        try persistMergedIntoEdge(for: task, nowTS: nowTS)

        for event in output.graphEvents {
            _ = try persistEvent(event, nowTS: nowTS)
        }
    }

    private func persistMergedIntoEdge(for task: WorkTask, nowTS: Double) throws {
        try executeParameterized(
            "DELETE FROM edges WHERE edge_type = 'merged_into' AND from_id = ?;",
            bindings: [.text(task.id)]
        )
        if let leadID = task.mergedInto {
            if try taskProvider(id: leadID) == nil {
                try upsertNode(
                    id: leadID,
                    kind: "merge_stub",
                    provider: task.source.rawValue,
                    state: "open",
                    title: leadID,
                    webURL: nil,
                    rankTS: 0,
                    endedAt: nil,
                    deferUntil: nil,
                    payloadJSON: "{}",
                    createdAt: nowTS,
                    updatedAt: nowTS
                )
            }
            try executeParameterized(
                """
                INSERT OR IGNORE INTO edges(edge_type, from_id, to_id, created_at)
                VALUES('merged_into', ?, ?, ?);
                """,
                bindings: [.text(task.id), .text(leadID), .double(nowTS)]
            )
        }
    }

    private func persistEvent(
        _ event: AutodoGraphEventRecord,
        nowTS: Double
    ) throws -> Bool {
        try executeParameterized(
            """
            INSERT OR IGNORE INTO events(
                task_id, provider, external_event_id, event_type,
                actor_login, actor_kind, deeplink_url, summary,
                occurred_at, ingested_at, agent_id, meta_json
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(event.taskID),
                .text(event.provider.rawValue),
                event.externalEventID.map(SQLBinding.text) ?? .null,
                .text(event.eventType),
                event.actorLogin.map(SQLBinding.text) ?? .null,
                .text(event.actorKind.rawValue),
                event.deepLinkURL.map { .text($0.absoluteString) } ?? .null,
                .text(event.summary),
                .double(event.occurredAt.timeIntervalSince1970),
                .double(nowTS),
                event.agentID.map(SQLBinding.text) ?? .null,
                event.metaJSON.map(SQLBinding.text) ?? .null
            ]
        )
        return db.map { sqlite3_changes($0) > 0 } ?? false
    }

    private func persistLine(_ line: AutodoLine, provider: WorkSource, nowTS: Double) throws {
        let lineJSON = try encodeString(line)
        try upsertNode(
            id: line.id,
            kind: "line",
            provider: provider.rawValue,
            state: line.passedOn ? "passed_on" : "open",
            title: line.summary ?? line.origin.rawValue,
            webURL: nil,
            rankTS: line.createdAt.timeIntervalSince1970,
            endedAt: line.endAt?.timeIntervalSince1970,
            deferUntil: nil,
            payloadJSON: lineJSON,
            createdAt: line.createdAt.timeIntervalSince1970,
            updatedAt: nowTS
        )
        try upsertEdge(type: "for_task", fromID: line.id, toID: line.taskID, createdAt: nowTS)
    }

    private func upsertNode(
        id: String,
        kind: String,
        provider: String,
        state: String,
        title: String,
        webURL: String?,
        rankTS: Double,
        endedAt: Double?,
        deferUntil: Double?,
        payloadJSON: String,
        createdAt: Double,
        updatedAt: Double
    ) throws {
        try executeParameterized(
            """
            INSERT INTO nodes(
                id, kind, provider, state, title, web_url,
                rank_ts, ended_at, defer_until, payload_json, created_at, updated_at
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                state = excluded.state,
                title = excluded.title,
                web_url = excluded.web_url,
                rank_ts = excluded.rank_ts,
                ended_at = excluded.ended_at,
                defer_until = excluded.defer_until,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(id),
                .text(kind),
                .text(provider),
                .text(state),
                .text(title),
                webURL.map(SQLBinding.text) ?? .null,
                .double(rankTS),
                endedAt.map(SQLBinding.double) ?? .null,
                deferUntil.map(SQLBinding.double) ?? .null,
                .text(payloadJSON),
                .double(createdAt),
                .double(updatedAt)
            ]
        )
    }

    private func upsertEdge(
        type: String,
        fromID: String,
        toID: String,
        createdAt: Double
    ) throws {
        guard fromID != toID else { return }
        try executeParameterized(
            """
            INSERT OR IGNORE INTO edges(edge_type, from_id, to_id, created_at)
            VALUES(?, ?, ?, ?);
            """,
            bindings: [.text(type), .text(fromID), .text(toID), .double(createdAt)]
        )
    }

    // MARK: - Schema & Migration

    private static let deferUntilIndexSQL = """
    CREATE INDEX IF NOT EXISTS idx_nodes_defer_until
        ON nodes(defer_until) WHERE defer_until IS NOT NULL;
    """

    private static let activeTasksIndexSQL = """
    CREATE INDEX IF NOT EXISTS idx_nodes_active_tasks
        ON nodes(kind, deleted_at, rank_ts DESC, id ASC);
    """

    private static let agentEventIndexSQL = """
    CREATE INDEX IF NOT EXISTS idx_events_task_agent
        ON events(task_id, agent_id);
    """

    private static let workspaceBindingsSQL = """
    CREATE TABLE IF NOT EXISTS workspace_bindings (
        scope_key     TEXT PRIMARY KEY,
        scope_kind    TEXT NOT NULL,
        payload_json  TEXT NOT NULL,
        updated_at    REAL NOT NULL
    ) STRICT;
    """

    private static let freshSchemaSQL = """
    CREATE TABLE IF NOT EXISTS nodes (
        id            TEXT PRIMARY KEY,
        kind          TEXT NOT NULL,
        provider      TEXT NOT NULL,
        state         TEXT NOT NULL,
        title         TEXT NOT NULL,
        web_url       TEXT,
        rank_ts       REAL NOT NULL DEFAULT 0,
        ended_at      REAL,
        payload_json  TEXT NOT NULL,
        created_at    REAL NOT NULL,
        updated_at    REAL NOT NULL,
        defer_until   REAL,
        deleted_at    REAL
    ) STRICT;

    CREATE INDEX IF NOT EXISTS idx_nodes_task_rank
        ON nodes(kind, rank_ts DESC, id ASC);

    CREATE INDEX IF NOT EXISTS idx_nodes_line_ended
        ON nodes(kind, ended_at) WHERE ended_at IS NOT NULL;

    \(deferUntilIndexSQL)

    \(activeTasksIndexSQL)

    CREATE TABLE IF NOT EXISTS edges (
        edge_type   TEXT NOT NULL,
        from_id     TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
        to_id       TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
        created_at  REAL NOT NULL,
        PRIMARY KEY (edge_type, from_id, to_id)
    ) STRICT;

    CREATE INDEX IF NOT EXISTS idx_edges_to
        ON edges(edge_type, to_id, from_id);

    CREATE TABLE IF NOT EXISTS events (
        seq               INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id           TEXT NOT NULL,
        provider          TEXT NOT NULL,
        external_event_id TEXT,
        event_type        TEXT NOT NULL,
        actor_login       TEXT,
        actor_kind        TEXT NOT NULL,
        deeplink_url      TEXT,
        summary           TEXT NOT NULL,
        occurred_at       REAL NOT NULL,
        ingested_at       REAL NOT NULL,
        agent_id          TEXT,
        meta_json         TEXT
    );

    CREATE UNIQUE INDEX IF NOT EXISTS idx_events_external_unique
        ON events(provider, external_event_id)
        WHERE external_event_id IS NOT NULL;

    CREATE INDEX IF NOT EXISTS idx_events_task_time
        ON events(task_id, occurred_at DESC);

    \(agentEventIndexSQL)

    \(workspaceBindingsSQL)

    PRAGMA user_version = 5;
    """

    private static func bootstrap(_ db: OpaquePointer) throws {
        try execRaw(db, "PRAGMA journal_mode = WAL;")
        try execRaw(db, "PRAGMA synchronous = NORMAL;")
        try execRaw(db, "PRAGMA foreign_keys = ON;")
        try execRaw(db, "PRAGMA busy_timeout = 5000;")

        let currentVersion = try queryUserVersion(db)
        if currentVersion < 2 {
            // Migrate cleanly from v1 (if present) or initialize the fresh schema without excess dead mirror columns
            if currentVersion == 1 {
                try execRaw(db, "DROP TABLE IF EXISTS kv_meta;")
                try execRaw(db, "DROP TABLE IF EXISTS edges;")
                try execRaw(db, "DROP TABLE IF EXISTS events;")
                try execRaw(db, "DROP TABLE IF EXISTS nodes;")
            }
            try inMigrationTransaction(db) {
                try execRaw(db, freshSchemaSQL)
            }
            return
        }
        if currentVersion == 2 {
            try inMigrationTransaction(db) {
                try migrateV2ToV3(db)
            }
        }
        if currentVersion <= 3 {
            try inMigrationTransaction(db) {
                try migrateV3ToV4(db)
            }
        }
        if currentVersion <= 4 {
            try inMigrationTransaction(db) {
                try migrateV4ToV5(db)
            }
        }
    }

    /// Keeps every v2 row. Rows that Autodo v1 saved as `working` or `waiting` move to `acting` and `deferred`.
    private static func migrateV2ToV3(_ db: OpaquePointer) throws {
        if try !hasColumn(db, table: "nodes", column: "defer_until") {
            try execRaw(db, "ALTER TABLE nodes ADD COLUMN defer_until REAL;")
        }
        try execRaw(db, """
        \(deferUntilIndexSQL)

        \(workspaceBindingsSQL)

        UPDATE nodes SET state = 'acting' WHERE kind = 'task' AND state = 'working';
        UPDATE nodes SET state = 'deferred' WHERE kind = 'task' AND state = 'waiting';

        PRAGMA user_version = 3;
        """)
    }

    /// Keeps every v3 row. All tasks stay visible, because `deleted_at` is `NULL` for them.
    private static func migrateV3ToV4(_ db: OpaquePointer) throws {
        if try !hasColumn(db, table: "nodes", column: "deleted_at") {
            try execRaw(db, "ALTER TABLE nodes ADD COLUMN deleted_at REAL;")
        }
        try execRaw(db, """
        \(activeTasksIndexSQL)

        PRAGMA user_version = 4;
        """)
    }

    private static func migrateV4ToV5(_ db: OpaquePointer) throws {
        if try !hasColumn(db, table: "events", column: "agent_id") {
            try execRaw(db, "ALTER TABLE events ADD COLUMN agent_id TEXT;")
        }
        if try !hasColumn(db, table: "events", column: "meta_json") {
            try execRaw(db, "ALTER TABLE events ADD COLUMN meta_json TEXT;")
        }
        try execRaw(db, """
        \(agentEventIndexSQL)

        PRAGMA user_version = 5;
        """)
    }

    private static func inMigrationTransaction(_ db: OpaquePointer, _ body: () throws -> Void) throws {
        try execRaw(db, "BEGIN IMMEDIATE;")
        do {
            try body()
            try execRaw(db, "COMMIT;")
        } catch {
            try? execRaw(db, "ROLLBACK;")
            if case GraphStoreError.executionFailed(let detail) = error {
                throw GraphStoreError.migrationFailed(detail)
            }
            throw error
        }
    }

    private static func hasColumn(_ db: OpaquePointer, table: String, column: String) throws -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw GraphStoreError.migrationFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1), String(cString: name) == column {
                return true
            }
        }
        return false
    }

    private static func queryUserVersion(_ db: OpaquePointer) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw GraphStoreError.migrationFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    private static func execRaw(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let detail = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw GraphStoreError.executionFailed(detail)
        }
    }

    // MARK: - Low-Level SQLite Helpers

    private enum SQLBinding {
        case text(String)
        case double(Double)
        case null
    }

    private func inTransaction(_ body: () throws -> Void) throws {
        try executeSimple("BEGIN IMMEDIATE;")
        do {
            try body()
            try executeSimple("COMMIT;")
        } catch {
            try? executeSimple("ROLLBACK;")
            throw error
        }
    }

    private func executeSimple(_ sql: String) throws {
        guard let db else { throw GraphStoreError.openFailed("Database handle is closed.") }
        try Self.execRaw(db, sql)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw GraphStoreError.openFailed("Database handle is closed.") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw GraphStoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func executeParameterized(_ sql: String, bindings: [SQLBinding]) throws {
        let stmt = try prepare(sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_finalize(stmt)
        }

        for (index, binding) in bindings.enumerated() {
            let pos = Int32(index + 1)
            switch binding {
            case .text(let value):
                bindText(value, at: pos, to: stmt)
            case .double(let value):
                sqlite3_bind_double(stmt, pos, value)
            case .null:
                sqlite3_bind_null(stmt, pos)
            }
        }

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite error \(rc)"
            throw GraphStoreError.executionFailed(message)
        }
    }

    private func bindText(_ value: String, at index: Int32, to stmt: OpaquePointer) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func encodeString<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw GraphStoreError.executionFailed("UTF-8 encoding failed.")
        }
        return string
    }
}
