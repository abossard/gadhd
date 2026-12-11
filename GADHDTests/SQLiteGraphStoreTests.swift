import Foundation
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
}
