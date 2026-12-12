import Foundation
import SQLite3
import Testing
@testable import GADHD

@Suite("SQLite3 graph store & scale harness")
struct SQLiteGraphStoreTests {
    @Test
    func persistsTasksLinesTouchesAndTimeRollupsAcrossReloads() async throws {
        let store = try makeMemoryGraphStore()
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let startAt = base.addingTimeInterval(60)
        let endAt = startAt.addingTimeInterval(1200) // 20 minutes

        let idea = AutodoStateMachine.createLocalIdea(
            title: "Review architecture #graph with @alex",
            at: base
        )
        try await store.saveTransition(idea)

        let started = try AutodoStateMachine.transition(idea.task, on: .act(at: startAt)).get()
        try await store.saveTransition(started)

        let unActed = try AutodoStateMachine.transition(started.task, on: .unAct(at: endAt)).get()
        try await store.saveTransition(unActed)

        let loaded = try await store.loadTasks()
        #expect(loaded.count == 1)
        #expect(loaded[0].id == idea.task.id)
        #expect(loaded[0].sessionCount == 1)
        #expect(loaded[0].totalWorkSeconds == 1200)

        let history = try await store.sessionHistory(forTaskID: idea.task.id)
        #expect(history.count == 3)
        #expect(history[0].origin == .workReentry)
        #expect(history[1].passedOn == true)
        #expect(history[1].durationSeconds == 1200)
        #expect(history[2].origin == .created)

        let summary = try await store.todayWorkSummary(now: endAt.addingTimeInterval(60))
        #expect(summary.todaySessionCount == 1)
        #expect(summary.todaySeconds == 1200)
        #expect(summary.todayTouchCount == 2) // act + un_act
        #expect(summary.touchBreakdown["act"] == 1)
        #expect(summary.touchBreakdown["un_act"] == 1)
        #expect(summary.topTags.first?.name == "graph")
        #expect(summary.topPeople.first?.name == "alex")
    }

    @Test
    func persistsWorkspaceBindingsWithItemOverRepositoryPrecedence() async throws {
        let store = try makeMemoryGraphStore()
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let repoBinding = WorkspaceBinding(
            scope: .repository(canonicalKey: "github:acme/sdk"),
            webpageURL: nil,
            workspaceFolderURL: URL(fileURLWithPath: "/tmp/azure-sdk"),
            folderBookmarkData: nil,
            terminalCommand: "swift test",
            confirmedAt: now
        )
        let itemBinding = WorkspaceBinding(
            scope: .item(taskID: "gh:pr:acme/sdk#42"),
            webpageURL: nil,
            workspaceFolderURL: URL(fileURLWithPath: "/tmp/azure-sdk-worktree"),
            folderBookmarkData: nil,
            terminalCommand: nil,
            confirmedAt: now.addingTimeInterval(60)
        )

        try await store.saveWorkspaceBinding(repoBinding)
        try await store.saveWorkspaceBinding(itemBinding)

        // Item binding wins over repository binding for matching item
        let forPR42 = try await store.loadWorkspaceBinding(
            taskID: "gh:pr:acme/sdk#42",
            repositoryKey: "github:acme/sdk"
        )
        #expect(forPR42?.workspaceFolderURL?.path == "/tmp/azure-sdk-worktree")

        // Other items in same repo fall back to repository binding
        let forPR99 = try await store.loadWorkspaceBinding(
            taskID: "gh:pr:acme/sdk#99",
            repositoryKey: "github:acme/sdk"
        )
        #expect(forPR99?.workspaceFolderURL?.path == "/tmp/azure-sdk")
        #expect(forPR99?.terminalCommand == "swift test")

        try await store.deleteWorkspaceBinding(scope: itemBinding.scope)
        #expect(try await store.listWorkspaceBindings().count == 1)
    }

    @Test
    func scalesCleanlyTo2500TasksAcrossExchangeableSQLiteFileReopen() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("scale-2500.sqlite").path
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let totalCount = 2_500

        var outputs: [AutodoTransitionOutput] = []
        outputs.reserveCapacity(totalCount)
        for index in 0..<totalCount {
            let updatedAt = base.addingTimeInterval(TimeInterval(index * 10))
            let remote = testRemoteItem(
                id: "gh:issue:acme/scale#\(index)",
                owner: "Acme",
                repoName: "scale",
                number: index,
                title: "Scale task \(index) #perf",
                updatedAt: updatedAt
            )
            var output = AutodoStateMachine.seedRemoteTask(from: remote, isInitialBaseline: true, at: updatedAt)
            if index < 500 {
                // Defer 500 items with staggered wake-ups (250 already due, 250 future)
                let wakeAt = index < 250
                    ? base.addingTimeInterval(TimeInterval(index))
                    : base.addingTimeInterval(100_000 + TimeInterval(index))
                output = try AutodoStateMachine.transition(output.task, on: .deferWork(until: wakeAt, at: updatedAt)).get()
            } else if index < 600 {
                output = try AutodoStateMachine.transition(output.task, on: .forget(at: updatedAt)).get()
            }
            outputs.append(output)
        }

        let startWrite = Date()
        do {
            let store = try SQLiteGraphStore(path: dbPath)
            #expect(await store.databasePath() == dbPath)
            try await store.saveTransitions(outputs)
        }
        let writeElapsed = Date().timeIntervalSince(startWrite)
        #expect(writeElapsed < 5.0)

        // Reopen the EXACT same exchangeable DB file from scratch
        let reopened = try SQLiteGraphStore(path: dbPath)
        let startRead = Date()
        let loaded = try await reopened.loadTasks()
        let sorted = AutodoStateMachine.sortTasks(loaded)
        let swept = AutodoStateMachine.sweepExpiredDefers(tasks: sorted, at: base.addingTimeInterval(500))
        let readElapsed = Date().timeIntervalSince(startRead)

        #expect(loaded.count == totalCount)
        #expect(swept.count == 250)
        #expect(loaded.filter { $0.lifecycle == .forgotten }.count == 100)
        #expect(readElapsed < 2.0)
    }

    @Test
    func deduplicatesExternalEventsAtDatabaseLevel() async throws {
        let store = try makeMemoryGraphStore()
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let commentURL = URL(string: "https://dev.azure.com/example-org/One/_git/repo/pullrequest/9?_a=overview&discussionId=11&commentId=2")!

        let remote = testRemoteItem(
            id: "ado:example-org/repo/pr/9",
            source: .azureDevOps,
            kind: .pullRequest,
            owner: "example-org",
            number: 9,
            updatedAt: t0,
            latestActivity: RemoteActivity(
                externalEventID: "ado:thread:11:comment:2",
                kind: .comment,
                actorLogin: "Peer",
                actorKind: .human,
                occurredAt: t0,
                deepLinkURL: commentURL,
                preview: "Looks good"
            )
        )

        let seeded = AutodoStateMachine.seedRemoteTask(from: remote, isInitialBaseline: false, at: t0)
        try await store.saveTransition(seeded)
        try await store.saveTransition(seeded)

        let known = try await store.knownExternalEventIDs(provider: .azureDevOps)
        #expect(known == ["ado:thread:11:comment:2"])
    }

    @Test
    func traversesParentAncestorsWithRecursiveCTE() async throws {
        let store = try makeMemoryGraphStore()
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let epic = testRemoteItem(id: "gh:issue:acme/repo#1", number: 1, title: "Epic Goal", updatedAt: now)
        let epicSeeded = AutodoStateMachine.seedRemoteTask(from: epic, isInitialBaseline: true, at: now)

        var feature = testRemoteItem(id: "gh:issue:acme/repo#2", number: 2, title: "Feature Slice", updatedAt: now)
        feature = RemoteWorkItem(
            canonicalID: feature.canonicalID,
            source: .github,
            kind: .issue,
            remoteState: .open,
            number: 2,
            title: "Feature Slice",
            url: feature.url,
            repository: feature.repository,
            organization: feature.organization,
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
            labels: [],
            people: [],
            issueType: nil,
            parent: ParentIssueReference(
                id: "node-epic-1",
                canonicalID: "gh:issue:acme/repo#1",
                number: 1,
                title: "Epic Goal",
                url: epic.url,
                repository: epic.repository
            ),
            remoteUpdatedAt: now,
            createdAt: now,
            headerFingerprint: nil,
            activities: []
        )
        let featureSeeded = AutodoStateMachine.seedRemoteTask(from: feature, isInitialBaseline: true, at: now)

        var child = testRemoteItem(id: "gh:issue:acme/repo#3", number: 3, title: "Leaf Task", updatedAt: now)
        child = RemoteWorkItem(
            canonicalID: child.canonicalID,
            source: .github,
            kind: .issue,
            remoteState: .open,
            number: 3,
            title: "Leaf Task",
            url: child.url,
            repository: child.repository,
            organization: child.organization,
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
            labels: [],
            people: [],
            issueType: nil,
            parent: ParentIssueReference(
                id: "node-feature-2",
                canonicalID: "gh:issue:acme/repo#2",
                number: 2,
                title: "Feature Slice",
                url: feature.url,
                repository: feature.repository
            ),
            remoteUpdatedAt: now,
            createdAt: now,
            headerFingerprint: nil,
            activities: []
        )
        let childSeeded = AutodoStateMachine.seedRemoteTask(from: child, isInitialBaseline: true, at: now)

        try await store.saveTransitions([epicSeeded, featureSeeded, childSeeded])

        let ancestors = try await store.ancestorChain(forTaskID: "gh:issue:acme/repo#3")
        #expect(ancestors.map(\.id) == ["gh:issue:acme/repo#2", "gh:issue:acme/repo#1", "gh:issue:acme/repo#10"])
        #expect(ancestors.map(\.depth) == [1, 2, 3])
    }

    @Test
    func promotesParentStubToTaskWhenChildIsSavedFirstAndClearAllWipesBindings() async throws {
        let store = try makeMemoryGraphStore()
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let child = RemoteWorkItem(
            canonicalID: "gh:issue:acme/sdk#20",
            source: .github,
            kind: .issue,
            remoteState: .open,
            number: 20,
            title: "Child issue",
            url: URL(string: "https://github.com/Acme/sdk/issues/20")!,
            repository: "Acme/sdk",
            organization: "Acme",
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
            labels: [],
            people: [],
            issueType: nil,
            parent: ParentIssueReference(
                id: "node-parent-10",
                number: 10,
                title: "Parent issue",
                url: URL(string: "https://github.com/Acme/sdk/issues/10")!,
                repository: "Acme/sdk"
            ),
            remoteUpdatedAt: now,
            createdAt: now,
            headerFingerprint: nil,
            activities: []
        )
        let parent = RemoteWorkItem(
            canonicalID: "gh:issue:acme/sdk#10",
            source: .github,
            kind: .issue,
            remoteState: .open,
            number: 10,
            title: "Parent issue",
            url: URL(string: "https://github.com/Acme/sdk/issues/10")!,
            repository: "Acme/sdk",
            organization: "Acme",
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
            labels: [],
            people: [],
            issueType: nil,
            parent: nil,
            remoteUpdatedAt: now,
            createdAt: now,
            headerFingerprint: nil,
            activities: []
        )

        try await store.saveTransitions([
            AutodoStateMachine.seedRemoteTask(from: child, isInitialBaseline: true, at: now),
            AutodoStateMachine.seedRemoteTask(from: parent, isInitialBaseline: true, at: now)
        ])
        try await store.saveWorkspaceBinding(
            WorkspaceBinding(
                scope: .repository(canonicalKey: "github:acme/sdk"),
                webpageURL: nil,
                workspaceFolderURL: URL(fileURLWithPath: "/tmp"),
                folderBookmarkData: nil,
                terminalCommand: nil,
                confirmedAt: now
            )
        )

        let tasks = try await store.loadTasks()
        #expect(Set(tasks.map(\.id)) == ["gh:issue:acme/sdk#20", "gh:issue:acme/sdk#10"])
        let ancestors = try await store.ancestorChain(forTaskID: "gh:issue:acme/sdk#20")
        #expect(ancestors.map(\.id) == ["gh:issue:acme/sdk#10"])

        try await store.clearAll()
        #expect(try await store.loadTasks().isEmpty)
        #expect(try await store.listWorkspaceBindings().isEmpty)
    }

    @Test
    func persistsMergeStateAcrossReloadAndRemoteReconciliation() async throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("gadhd-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let databasePath = directory.appendingPathComponent("graph.sqlite").path
        let store = try SQLiteGraphStore(path: databasePath)
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let lead = AutodoStateMachine.seedRemoteTask(
            from: testRemoteItem(id: "gh:lead", number: 1, updatedAt: base),
            isInitialBaseline: true,
            at: base
        )
        let seededMember = AutodoStateMachine.seedRemoteTask(
            from: testRemoteItem(id: "gh:member", number: 2, updatedAt: base),
            isInitialBaseline: true,
            at: base
        )
        var memberTask = seededMember.task
        memberTask.mergedInto = lead.task.id
        let member = AutodoTransitionOutput(
            task: memberTask,
            sealedLines: seededMember.sealedLines,
            createdLines: seededMember.createdLines,
            supersededEdges: seededMember.supersededEdges,
            graphEvents: seededMember.graphEvents
        )
        try await store.saveTransitions([member, lead])
        #expect(
            sqliteInteger(
                path: databasePath,
                query: """
                SELECT COUNT(*)
                FROM edges
                WHERE edge_type = 'merged_into'
                  AND from_id = 'gh:member'
                  AND to_id = 'gh:lead';
                """
            ) == 1
        )

        let loadedMember = try #require(
            try await store.loadTasks().first { $0.id == member.task.id }
        )
        #expect(loadedMember.mergedInto == lead.task.id)

        let refreshed = testRemoteItem(
            id: member.task.id,
            number: 2,
            title: "Refreshed remote title",
            updatedAt: base.addingTimeInterval(60)
        )
        let reconciled = AutodoStateMachine.reconcile(
            existing: loadedMember,
            knownExternalEventIDs: [],
            remote: refreshed,
            at: base.addingTimeInterval(60)
        )
        #expect(reconciled.task.mergedInto == lead.task.id)
        try await store.saveTransition(reconciled)
        #expect(
            try await store.loadTasks().first { $0.id == member.task.id }?.mergedInto
                == lead.task.id
        )

        var released = reconciled.task
        released.mergedInto = nil
        let releasedOutput = AutodoTransitionOutput(
            task: released,
            sealedLines: [],
            createdLines: [],
            supersededEdges: [],
            graphEvents: []
        )
        try await store.saveTransition(releasedOutput)
        #expect(try await store.loadTasks().first { $0.id == member.task.id }?.mergedInto == nil)
        #expect(
            sqliteInteger(
                path: databasePath,
                query: "SELECT COUNT(*) FROM edges WHERE edge_type = 'merged_into';"
            ) == 0
        )
    }

    @Test
    func appendsAgentEventsIdempotentlyAndKeepsUserDailyTouchesSeparate() async throws {
        let store = try makeMemoryGraphStore()
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let agentTask = AutodoStateMachine.createLocalIdea(title: "Agent task", at: now)
        let userTask = AutodoStateMachine.createLocalIdea(title: "User task", at: now)
        try await store.saveTransitions([agentTask, userTask])

        let agentAct = try AutodoStateMachine.transition(
            agentTask.task,
            on: .act(at: now.addingTimeInterval(60)),
            actor: .agent(id: "agent-1")
        ).get()
        #expect(
            try await store.saveAgentTransition(
                agentAct,
                agentID: "agent-1",
                idempotencyKey: "act-1",
                metadata: ItemMetadataBundle(
                    sessionId: "session-1",
                    tags: ["swift", "graph"],
                    folder: "/work/one",
                    tokens: ["input": 10, "reasoning": 3],
                    fields: ["branch": "first"],
                    summary: "Started"
                )
            ) == .appended
        )
        #expect(
            try await store.saveAgentTransition(
                agentAct,
                agentID: "agent-1",
                idempotencyKey: "act-1",
                metadata: ItemMetadataBundle(summary: "Different retry")
            ) == .duplicate
        )

        #expect(
            try await store.appendAgentEvent(
                taskID: agentTask.task.id,
                eventType: .work,
                agentID: "agent-1",
                idempotencyKey: "work-1",
                metadata: ItemMetadataBundle(
                    sessionId: "session-2",
                    tags: ["graph", "sqlite"],
                    folder: "/work/two",
                    tokens: ["input": 4, "output": 5, "cacheRead": 2],
                    fields: ["branch": "second", "commit": "abc"],
                    summary: "Worked"
                ),
                summary: "Agent recorded work",
                at: now.addingTimeInterval(90)
            ) == .appended
        )
        #expect(
            try await store.appendAgentEvent(
                taskID: agentTask.task.id,
                eventType: .attach,
                agentID: "agent-1",
                idempotencyKey: "attach-1",
                metadata: ItemMetadataBundle(
                    sessionId: "session-2",
                    tags: ["metadata"],
                    folder: "/work/two",
                    tokens: ["cacheWrite": 7],
                    fields: ["commit": "def"],
                    summary: "Attached"
                ),
                summary: "Agent attached metadata",
                at: now.addingTimeInterval(120)
            ) == .appended
        )
        #expect(
            try await store.appendAgentEvent(
                taskID: agentTask.task.id,
                eventType: .work,
                agentID: "agent-1",
                idempotencyKey: "work-1",
                metadata: ItemMetadataBundle(summary: "Different retry"),
                summary: "Agent recorded work",
                at: now.addingTimeInterval(150)
            ) == .duplicate
        )

        let userAct = try AutodoStateMachine.transition(
            userTask.task,
            on: .act(at: now.addingTimeInterval(180))
        ).get()
        try await store.saveTransition(userAct)

        let counts = try await store.itemCounts()
        #expect(counts[agentTask.task.id]?.act == 0)
        #expect(counts[agentTask.task.id]?.agent == 2)
        #expect(counts[userTask.task.id]?.act == 1)
        #expect(counts[userTask.task.id]?.agent == 0)

        let summary = try await store.todayWorkSummary(
            now: now.addingTimeInterval(300)
        )
        #expect(summary.todayTouchCount == 1)
        #expect(summary.touchBreakdown == ["act": 1])

        let projection = try #require(
            try await store.itemMetadata(forTaskIDs: [agentTask.task.id])[agentTask.task.id]
        )
        #expect(projection.sessionIDs == ["session-1", "session-2"])
        #expect(projection.folders == ["/work/one", "/work/two"])
        #expect(projection.tags == ["swift", "graph", "sqlite", "metadata"])
        #expect(projection.tokens == [
            "input": 14,
            "output": 5,
            "cacheRead": 2,
            "cacheWrite": 7,
            "reasoning": 3
        ])
        #expect(projection.fields == ["branch": "second", "commit": "def"])
        #expect(projection.summary == "Attached")

        let localIDs = try await store.knownExternalEventIDs(provider: .local)
        #expect(localIDs.contains("agent:agent-1:act-1"))
        #expect(localIDs.contains("agent:agent-1:work-1"))
        #expect(localIDs.contains("agent:agent-1:attach-1"))
    }

    @Test
    func savesAgentPromoteAsOneAtomicIdempotentOperation() async throws {
        let store = try makeMemoryGraphStore()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let leadSeed = AutodoStateMachine.createLocalIdea(title: "Lead", at: now)
        let memberSeed = AutodoStateMachine.createLocalIdea(
            title: "Member",
            at: now.addingTimeInterval(1)
        )
        var memberBefore = memberSeed.task
        memberBefore.mergedInto = leadSeed.task.id
        try await store.saveTransitions([
            leadSeed,
            AutodoTransitionOutput(
                task: memberBefore,
                sealedLines: memberSeed.sealedLines,
                createdLines: memberSeed.createdLines,
                supersededEdges: memberSeed.supersededEdges,
                graphEvents: memberSeed.graphEvents
            )
        ])

        var member = memberBefore
        member.mergedInto = nil
        var lead = leadSeed.task
        lead.mergedInto = member.id
        let event = AutodoGraphEventRecord(
            taskID: member.id,
            provider: .local,
            externalEventID: nil,
            eventType: AgentEventType.promote.rawValue,
            actorLogin: nil,
            actorKind: .system,
            deepLinkURL: nil,
            summary: "Made item the lead",
            occurredAt: now.addingTimeInterval(2),
            agentID: "agent-2"
        )
        let outputs = [
            AutodoTransitionOutput(
                task: member,
                sealedLines: [],
                createdLines: [],
                supersededEdges: [],
                graphEvents: [event]
            ),
            AutodoTransitionOutput(
                task: lead,
                sealedLines: [],
                createdLines: [],
                supersededEdges: [],
                graphEvents: []
            )
        ]

        #expect(
            try await store.saveAgentTransitions(
                outputs,
                agentID: "agent-2",
                idempotencyKey: "promote-1",
                metadata: nil
            ) == .appended
        )
        #expect(
            try await store.saveAgentTransitions(
                outputs,
                agentID: "agent-2",
                idempotencyKey: "promote-1",
                metadata: nil
            ) == .duplicate
        )

        let loaded = Dictionary(
            uniqueKeysWithValues: try await store.loadTasks().map { ($0.id, $0) }
        )
        #expect(loaded[member.id]?.mergedInto == nil)
        #expect(loaded[lead.id]?.mergedInto == member.id)
        #expect(try await store.itemCounts()[member.id]?.agent == 1)
    }

    @Test
    func migratesV4EventsInPlaceAndKeepsExistingRows() async throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("gadhd-v4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("graph.sqlite").path
        let task = testWorkTask(id: "gh:v4", title: "Legacy task")
        let occurredAt = task.createdAt
        try createV4Database(
            at: path,
            task: task,
            eventType: "touch_act",
            occurredAt: occurredAt
        )

        let store = try SQLiteGraphStore(path: path)
        #expect(try await store.loadTasks().map(\.id) == [task.id])
        #expect(try await store.itemCounts()[task.id]?.act == 1)
        #expect(
            try await store.appendAgentEvent(
                taskID: task.id,
                eventType: .agentWork,
                agentID: "migration-agent",
                idempotencyKey: "first",
                metadata: ItemMetadataBundle(tokens: ["others": 1]),
                summary: "Agent work after migration",
                at: occurredAt
            ) == .appended
        )
        #expect(try await store.itemCounts()[task.id]?.agent == 1)
        #expect(sqliteInteger(path: path, query: "PRAGMA user_version;") == 5)
        #expect(
            sqliteInteger(
                path: path,
                query: """
                SELECT COUNT(*)
                FROM pragma_table_info('events')
                WHERE name IN ('agent_id', 'meta_json');
                """
            ) == 2
        )
        #expect(
            sqliteInteger(
                path: path,
                query: """
                SELECT COUNT(*)
                FROM sqlite_master
                WHERE type = 'index' AND name = 'idx_events_task_agent';
                """
            ) == 1
        )
    }
}

private func createV4Database(
    at path: String,
    task: WorkTask,
    eventType: String,
    occurredAt: Date
) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(
        path,
        &db,
        SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE,
        nil
    ) == SQLITE_OK,
          let db
    else {
        throw GraphStoreError.openFailed(path)
    }
    defer { sqlite3_close(db) }

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let payload = String(data: try encoder.encode(task), encoding: .utf8)!
        .replacingOccurrences(of: "'", with: "''")
    let title = task.title.replacingOccurrences(of: "'", with: "''")
    let createdAt = task.createdAt.timeIntervalSince1970
    let schema = """
    CREATE TABLE nodes (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        provider TEXT NOT NULL,
        state TEXT NOT NULL,
        title TEXT NOT NULL,
        web_url TEXT,
        rank_ts REAL NOT NULL DEFAULT 0,
        ended_at REAL,
        payload_json TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        defer_until REAL,
        deleted_at REAL
    ) STRICT;
    CREATE TABLE edges (
        edge_type TEXT NOT NULL,
        from_id TEXT NOT NULL,
        to_id TEXT NOT NULL,
        created_at REAL NOT NULL,
        PRIMARY KEY(edge_type, from_id, to_id)
    ) STRICT;
    CREATE TABLE events (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL,
        provider TEXT NOT NULL,
        external_event_id TEXT,
        event_type TEXT NOT NULL,
        actor_login TEXT,
        actor_kind TEXT NOT NULL,
        deeplink_url TEXT,
        summary TEXT NOT NULL,
        occurred_at REAL NOT NULL,
        ingested_at REAL NOT NULL
    );
    CREATE UNIQUE INDEX idx_events_external_unique
        ON events(provider, external_event_id)
        WHERE external_event_id IS NOT NULL;
    CREATE TABLE workspace_bindings (
        scope_key TEXT PRIMARY KEY,
        scope_kind TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        updated_at REAL NOT NULL
    ) STRICT;
    INSERT INTO nodes(
        id, kind, provider, state, title, web_url, rank_ts, payload_json,
        created_at, updated_at, deleted_at
    ) VALUES(
        '\(task.id)', 'task', '\(task.source.rawValue)', '\(task.lifecycle.rawValue)',
        '\(title)', NULL, \(task.rankTimestamp.timeIntervalSince1970), '\(payload)',
        \(createdAt), \(createdAt), NULL
    );
    INSERT INTO events(
        task_id, provider, external_event_id, event_type, actor_login,
        actor_kind, deeplink_url, summary, occurred_at, ingested_at
    ) VALUES(
        '\(task.id)', '\(task.source.rawValue)', 'legacy-touch',
        '\(eventType)', NULL, 'viewer', NULL, 'Legacy touch',
        \(occurredAt.timeIntervalSince1970), \(occurredAt.timeIntervalSince1970)
    );
    PRAGMA user_version = 4;
    """
    try executeSQLite(sql: schema, in: db)
}

private func sqliteInteger(path: String, query: String) -> Int {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let db
    else {
        return -1
    }
    defer { sqlite3_close(db) }

    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK,
          let stmt
    else {
        return -1
    }
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW
        ? Int(sqlite3_column_int64(stmt, 0))
        : -1
}

private func executeSQLite(sql: String, in db: OpaquePointer) throws {
    var message: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
        let detail = message.map { String(cString: $0) } ?? "SQLite command failed"
        sqlite3_free(message)
        throw GraphStoreError.migrationFailed(detail)
    }
}
