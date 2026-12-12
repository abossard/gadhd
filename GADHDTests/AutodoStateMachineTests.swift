import Foundation
import Testing
@testable import GADHD

@Suite("Autodo v2 finite state machine")
struct AutodoStateMachineTests {
    // MARK: - Exhaustive 55-Cell (5 States x 11 Events) Parametrized Matrix

    @Test(arguments: StateMatrixCase.allCases)
    func enforcesEveryCellInTheFiveByElevenStateMatrix(_ testCase: StateMatrixCase) {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let now = base.addingTimeInterval(600)
        let task = testCase.makeInitialTask(at: base)
        let event = testCase.makeEvent(at: now)

        let result = AutodoStateMachine.transition(task, on: event)
        if testCase.expectsIllegal {
            guard case .failure(.illegalTransition(let from, _)) = result else {
                Issue.record("Expected illegalTransition for \(testCase.label), got \(result)")
                return
            }
            #expect(from == testCase.state)
        } else {
            guard case .success(let output) = result else {
                Issue.record("Expected success for \(testCase.label), got \(result)")
                return
            }
            #expect(output.task.lifecycle == testCase.expectedNextState)
            if let expectedTouch = testCase.expectedTouchEvent {
                #expect(output.graphEvents.contains { $0.eventType == expectedTouch })
            }
            if testCase.state == .forgotten && testCase.eventKind == .remoteHumanActivity {
                #expect(output.task.attention == nil)
                #expect(output.createdLines.isEmpty)
            }
            if testCase.state == .deferred && (testCase.eventKind == .remoteHumanActivity || testCase.eventKind == .remoteStatusChange) {
                #expect(output.task.deferUntil == nil)
                #expect(output.task.attention != nil)
            }
        }
    }

    @Test
    func implicitUnActSealsPriorSessionAndBumpsPriorTaskToTopOfStream() throws {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let t1 = t0.addingTimeInterval(300)
        let t2 = t0.addingTimeInterval(600)
        let t3 = t0.addingTimeInterval(1500)

        var olderTask = testWorkTask(id: "gh:older", title: "Older issue", updatedAt: t0)
        let newerTask = testWorkTask(id: "gh:newer", title: "Newer issue", updatedAt: t1)
        let thirdTask = testWorkTask(id: "gh:third", title: "Third issue", updatedAt: t1.addingTimeInterval(60))

        #expect(AutodoStateMachine.sortTasks([olderTask, newerTask]).map(\.id) == ["gh:newer", "gh:older"])

        // ACT on olderTask -> Acting
        let firstAct = try AutodoStateMachine.act(on: olderTask.id, allTasks: [olderTask, newerTask, thirdTask], at: t2).get()
        #expect(firstAct.count == 1)
        olderTask = firstAct[0].task
        #expect(olderTask.lifecycle == .acting)
        #expect(olderTask.currentLine?.startAt == t2)

        // ACT on thirdTask -> implicit UN-ACT on olderTask (900s logged, NOT deferred, bumped above newerTask!)
        let secondAct = try AutodoStateMachine.act(on: thirdTask.id, allTasks: [olderTask, newerTask, thirdTask], at: t3).get()
        #expect(secondAct.count == 2)
        let unActed = secondAct[0]
        let nowActing = secondAct[1]

        #expect(unActed.task.id == olderTask.id)
        #expect(unActed.task.lifecycle == .idle)
        #expect(unActed.task.deferUntil == nil)
        #expect(unActed.task.sessionCount == 1)
        #expect(unActed.task.totalWorkSeconds == 900)
        #expect(unActed.sealedLines.first?.durationSeconds == 900)
        #expect(unActed.createdLines.first?.origin == .workReentry)
        #expect(!unActed.supersededEdges.isEmpty)
        #expect(unActed.graphEvents.contains { $0.eventType == "touch_un_act" })

        #expect(nowActing.task.id == thirdTask.id)
        #expect(nowActing.task.lifecycle == .acting)
        #expect(nowActing.graphEvents.contains { $0.eventType == "touch_act" })

        // In the open stream, olderTask now ranks above newerTask
        let sorted = AutodoStateMachine.sortTasks([newerTask, unActed.task, nowActing.task])
        #expect(sorted.map(\.id) == [thirdTask.id, olderTask.id, newerTask.id])
    }

    @Test
    func deterministicDeferNeverRerollsAndSweepsCleanlyWhenExpired() throws {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let wakeAt = t0.addingTimeInterval(24 * 3600)
        let task = testWorkTask(id: "gh:defer-1", updatedAt: t0)

        let deferred = try AutodoStateMachine.transition(task, on: .deferWork(until: wakeAt, at: t0)).get().task
        #expect(deferred.lifecycle == .deferred)
        #expect(deferred.deferUntil == wakeAt)

        // Calling DEFER again while already deferred is a no-op that preserves the stored deferUntil
        let secondDefer = try AutodoStateMachine.transition(
            deferred,
            on: .deferWork(until: wakeAt.addingTimeInterval(99999), at: t0.addingTimeInterval(60))
        ).get().task
        #expect(secondDefer.deferUntil == wakeAt)

        // Before wakeAt -> sweep returns nothing
        #expect(AutodoStateMachine.sweepExpiredDefers(tasks: [secondDefer], at: wakeAt.addingTimeInterval(-1)).isEmpty)

        // At wakeAt -> sweep wakes cleanly to Idle without red attention banner
        let woke = AutodoStateMachine.sweepExpiredDefers(tasks: [secondDefer], at: wakeAt)
        #expect(woke.count == 1)
        #expect(woke[0].task.lifecycle == .idle)
        #expect(woke[0].task.deferUntil == nil)
        #expect(woke[0].task.attention == nil)
        #expect(woke[0].createdLines.first?.origin == .deferExpired)
    }

    @Test
    func decodesLegacyWorkingAndWaitingLifecyclesCleanly() throws {
        let decoder = JSONDecoder()
        let working = try decoder.decode(AutodoLifecycleState.self, from: Data(#""working""#.utf8))
        let waiting = try decoder.decode(AutodoLifecycleState.self, from: Data(#""waiting""#.utf8))
        #expect(working == .acting)
        #expect(waiting == .deferred)
    }

    @Test
    func keepsSingleAuthoritativeLaneAndDecouplesHydrationWatermark() {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        var deferredTask = testWorkTask(id: "gh:def", updatedAt: t0)
        deferredTask.lifecycle = .deferred

        var forgottenTask = testWorkTask(id: "gh:fgt", updatedAt: t0)
        forgottenTask.lifecycle = .forgotten

        var doneTaskWithStaleAttention = testWorkTask(id: "gh:done", updatedAt: t0)
        doneTaskWithStaleAttention.lifecycle = .done
        doneTaskWithStaleAttention.attention = AttentionSignal(
            externalEventID: "e1",
            kind: .newComment,
            actorLogin: "peer",
            preview: "old",
            deepLinkURL: URL(string: "https://github.com/a/b/issues/1")!,
            occurredAt: t0
        )

        #expect(AutodoStateMachine.lane(for: deferredTask, isPinned: true) == .deferred)
        #expect(AutodoStateMachine.lane(for: forgottenTask, isPinned: true) == .forgotten)
        #expect(AutodoStateMachine.lane(for: doneTaskWithStaleAttention, isPinned: true) == .done)

        let unhydratedRemote = RemoteWorkItem(
            canonicalID: "gh:issue:acme/repo#61",
            source: .github,
            kind: .issue,
            remoteState: .open,
            number: 61,
            title: "Beyond 60 cap",
            url: URL(string: "https://github.com/acme/repo/issues/61")!,
            repository: "acme/repo",
            organization: "acme",
            project: nil,
            repositoryOwnerKind: .organization,
            roles: [.assigned],
            reviewStatus: nil,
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
        let seeded = AutodoStateMachine.seedRemoteTask(from: unhydratedRemote, isInitialBaseline: true, at: t0)
        #expect(seeded.task.remoteUpdatedAt == t0)
        #expect(seeded.task.hydratedRemoteUpdatedAt == nil)
    }

    @Test
    func surgesPRToTopOnNewExternalCommentAndIsIdempotentOnRepeatSync() throws {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let t1 = t0.addingTimeInterval(120)
        let t2 = t0.addingTimeInterval(240)
        let commentURL = URL(string: "https://github.com/Acme/sdk/pull/42#discussion_r9001")!

        let baseTask = testWorkTask(id: "gh:pr-42", kind: .pullRequest, number: 42, updatedAt: t0)
        let otherTask = testWorkTask(id: "gh:issue-99", number: 99, updatedAt: t1)

        let incomingActivity = RemoteActivity(
            externalEventID: "discussion_r9001",
            kind: .reviewComment,
            actorLogin: "reviewer",
            actorKind: .human,
            occurredAt: t2,
            deepLinkURL: commentURL,
            preview: "Please guard against nil tenant ID"
        )
        let remote = testRemoteItem(
            id: "gh:pr-42",
            kind: .pullRequest,
            number: 42,
            updatedAt: t2,
            latestActivity: incomingActivity
        )

        let firstSync = AutodoStateMachine.reconcile(
            existing: baseTask,
            knownExternalEventIDs: [],
            remote: remote,
            at: t2
        )
        #expect(firstSync.task.attention?.deepLinkURL == commentURL)
        #expect(firstSync.task.directCommentURL == commentURL)
        #expect(firstSync.createdLines.first?.origin == .externalSurge)
        #expect(AutodoStateMachine.sortTasks([otherTask, firstSync.task]).map(\.id) == ["gh:pr-42", "gh:issue-99"])

        let acked = try AutodoStateMachine.transition(firstSync.task, on: .acknowledgeAttention(at: t2.addingTimeInterval(30))).get()
        #expect(acked.task.attention == nil)
        #expect(acked.task.directCommentURL == commentURL)

        let secondSync = AutodoStateMachine.reconcile(
            existing: acked.task,
            knownExternalEventIDs: ["discussion_r9001"],
            remote: remote,
            at: t2.addingTimeInterval(60)
        )
        #expect(secondSync.task.attention == nil)
        #expect(secondSync.createdLines.isEmpty)
    }

    @Test(arguments: IgnoredActorCase.allCases)
    func doesNotSurgeForViewerOrBotOrSystemComments(_ testCase: IgnoredActorCase) {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let t1 = t0.addingTimeInterval(60)
        let existing = testWorkTask(id: "gh:pr-1", kind: .pullRequest, updatedAt: t0)
        let remote = testRemoteItem(
            id: "gh:pr-1",
            kind: .pullRequest,
            updatedAt: t1,
            latestActivity: RemoteActivity(
                externalEventID: "evt-\(testCase.actorKind.rawValue)",
                kind: .comment,
                actorLogin: "actor",
                actorKind: testCase.actorKind,
                occurredAt: t1,
                deepLinkURL: URL(string: "https://github.com/acme/repo/pull/1#issuecomment-1")!,
                preview: "Automated check passed"
            )
        )

        let result = AutodoStateMachine.reconcile(
            existing: existing,
            knownExternalEventIDs: [],
            remote: remote,
            at: t1
        )
        #expect(result.task.attention == nil)
    }

    @Test
    func ingestsPluggableExternalSignalsWithoutTouchingCoreEngine() {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let item = NormalizedWorkItem(
            canonicalID: "ext:mail:msg-42",
            sourceID: "mail:graph",
            kind: .idea,
            remoteState: .open,
            number: nil,
            title: "Reply to Q4 architecture thread #arch with @dana",
            url: URL(string: "https://outlook.office.com/mail/id/msg-42"),
            repositoryKey: nil,
            organization: "ExampleOrg",
            roles: [.assigned],
            labels: ["mail"],
            people: ["dana"],
            parent: nil,
            remoteUpdatedAt: t0,
            createdAt: t0,
            wasHydrated: true
        )

        let created = AutodoStateMachine.ingestSignal(
            .upsertItem(item),
            existing: nil,
            knownExternalEventIDs: [],
            isInitialBaseline: false,
            at: t0
        )
        #expect(created?.task.id == "ext:mail:msg-42")
        #expect(created?.task.source == .external)
        #expect(created?.task.sourceID == "mail:graph")
        #expect(created?.task.lifecycle == .idle)
    }

    @Test
    func parsesTagsAndPeopleFromLocalIdeas() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let created = AutodoStateMachine.createLocalIdea(
            title: "Draft RFC for #GraphStore with @alice and @bob #adhd",
            at: now
        )
        #expect(created.task.source == .local)
        #expect(created.task.kind == .idea)
        #expect(created.task.labels == ["GraphStore", "adhd"])
        #expect(created.task.people == ["alice", "bob"])
        #expect(created.createdLines.count == 1)
        #expect(created.task.lastMyActivityAt == now)
        #expect(created.task.lastOtherActivityAt == nil)
    }

    @Test
    func tracksSeparateMineAndThemActivityTimestampsAcrossRemoteAndLocalEvents() throws {
        let tCreated = Date(timeIntervalSince1970: 1_780_000_000)
        let tOtherComment = tCreated.addingTimeInterval(2 * 86_400)
        let tMyAct = tCreated.addingTimeInterval(3 * 86_400)

        let remote = testRemoteItem(
            id: "gh:pr:acme/sdk#77",
            kind: .pullRequest,
            number: 77,
            roles: [.authored],
            updatedAt: tOtherComment,
            latestActivity: RemoteActivity(
                externalEventID: "c-1",
                kind: .comment,
                actorLogin: "maya",
                actorKind: .human,
                occurredAt: tOtherComment,
                deepLinkURL: URL(string: "https://github.com/Acme/sdk/pull/77#issuecomment-1")!,
                preview: "Looks great"
            )
        )

        let seeded = AutodoStateMachine.seedRemoteTask(from: remote, isInitialBaseline: true, at: tOtherComment).task
        #expect(seeded.lastMyActivityAt == remote.createdAt)
        #expect(seeded.lastOtherActivityAt == tOtherComment)
        #expect(seeded.lastOtherActorLogin == "maya")

        let acted = try AutodoStateMachine.transition(seeded, on: .act(at: tMyAct)).get().task
        #expect(acted.lastMyActivityAt == tMyAct)
        #expect(acted.lastOtherActivityAt == tOtherComment)
    }

    @Test(arguments: CommandActorCase.allCases)
    func attributesAgentTouchesWithoutChangingTransitionBehavior(
        _ testCase: CommandActorCase
    ) throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let task = testWorkTask(id: "gh:actor", updatedAt: now)
        let user = try AutodoStateMachine.transition(
            task,
            on: .act(at: now.addingTimeInterval(60))
        ).get()
        let attributed = try AutodoStateMachine.transition(
            task,
            on: .act(at: now.addingTimeInterval(60)),
            actor: testCase.actor
        ).get()

        #expect(attributed.task.lifecycle == user.task.lifecycle)
        #expect(attributed.task.rankTimestamp == user.task.rankTimestamp)
        #expect(attributed.task.currentLine?.origin == user.task.currentLine?.origin)
        #expect(attributed.task.currentLine?.startAt == user.task.currentLine?.startAt)
        #expect(attributed.sealedLines == user.sealedLines)
        #expect(attributed.createdLines.map(\.origin) == user.createdLines.map(\.origin))
        #expect(attributed.createdLines.map(\.startAt) == user.createdLines.map(\.startAt))
        let event = try #require(
            attributed.graphEvents.first {
                $0.eventType == "touch_act"
            }
        )
        #expect(event.agentID == testCase.expectedAgentID)
        #expect(event.provider == (testCase.expectedAgentID == nil ? task.source : .local))
    }

    @Test(arguments: [nil, "lead-id"])
    func encodesMergeStateOnlyWhenPresent(_ mergedInto: String?) throws {
        var task = testWorkTask(id: "gh:encoded")
        task.mergedInto = mergedInto
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(task)
        let object = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        if let mergedInto {
            #expect(object["mergedInto"] as? String == mergedInto)
        } else {
            #expect(object["mergedInto"] == nil)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(WorkTask.self, from: data).mergedInto == mergedInto)
    }
}

struct CommandActorCase: Sendable, CustomTestStringConvertible {
    let actor: CommandActor
    let expectedAgentID: String?

    var testDescription: String { expectedAgentID ?? "user" }

    static var allCases: [CommandActorCase] {
        [
            CommandActorCase(actor: .user, expectedAgentID: nil),
            CommandActorCase(actor: .agent(id: "agent-1"), expectedAgentID: "agent-1")
        ]
    }
}

enum IgnoredActorCase: CaseIterable, Sendable {
    case viewer
    case bot
    case system

    var actorKind: ActorKind {
        switch self {
        case .viewer: return .viewer
        case .bot: return .bot
        case .system: return .system
        }
    }
}

enum MatrixEventKind: String, CaseIterable, Sendable {
    case act
    case unAct
    case deferWork
    case forget
    case unforget
    case done
    case reopen
    case remoteHumanActivity
    case remoteStatusChange
    case remoteClosed
    case deferTimerExpired
}

struct StateMatrixCase: Sendable, CustomTestStringConvertible {
    let state: AutodoLifecycleState
    let eventKind: MatrixEventKind

    var label: String { "\(state.rawValue) + \(eventKind.rawValue)" }
    var testDescription: String { label }

    static var allCases: [StateMatrixCase] {
        AutodoLifecycleState.allCases.flatMap { state in
            MatrixEventKind.allCases.map { event in
                StateMatrixCase(state: state, eventKind: event)
            }
        }
    }

    var expectsIllegal: Bool {
        switch (state, eventKind) {
        case (.deferred, .reopen),
             (.forgotten, .act), (.forgotten, .deferWork), (.forgotten, .done), (.forgotten, .reopen),
             (.done, .act), (.done, .deferWork):
            return true
        default:
            return false
        }
    }

    var expectedNextState: AutodoLifecycleState {
        switch (state, eventKind) {
        case (.idle, .act): return .acting
        case (.idle, .deferWork): return .deferred
        case (.idle, .forget): return .forgotten
        case (.idle, .done), (.idle, .remoteClosed): return .done
        case (.idle, _): return .idle

        case (.acting, .unAct): return .idle
        case (.acting, .deferWork): return .deferred
        case (.acting, .forget): return .forgotten
        case (.acting, .done), (.acting, .remoteClosed): return .done
        case (.acting, _): return .acting

        case (.deferred, .act): return .acting
        case (.deferred, .forget): return .forgotten
        case (.deferred, .done), (.deferred, .remoteClosed): return .done
        case (.deferred, .remoteHumanActivity), (.deferred, .remoteStatusChange), (.deferred, .deferTimerExpired):
            return .idle
        case (.deferred, _): return .deferred

        case (.forgotten, .unforget): return .idle
        case (.forgotten, _): return .forgotten

        case (.done, .forget): return .forgotten
        case (.done, .reopen): return .idle
        case (.done, _): return .done
        }
    }

    var expectedTouchEvent: String? {
        switch (state, eventKind) {
        case (.idle, .act), (.deferred, .act): return "touch_act"
        case (.acting, .unAct): return "touch_un_act"
        case (.idle, .deferWork), (.acting, .deferWork): return "touch_defer"
        case (.idle, .forget), (.acting, .forget), (.deferred, .forget), (.done, .forget): return "touch_forget"
        case (.forgotten, .unforget): return "touch_unforget"
        case (.idle, .done), (.acting, .done), (.deferred, .done): return "touch_done"
        case (.done, .reopen): return "touch_reopen"
        default: return nil
        }
    }

    func makeInitialTask(at base: Date) -> WorkTask {
        var task = testWorkTask(id: "gh:matrix:\(state.rawValue)", updatedAt: base)
        task.lifecycle = state
        switch state {
        case .idle:
            task.currentLine = AutodoLine(taskID: task.id, origin: .created, createdAt: base)
        case .acting:
            task.currentLine = AutodoLine(taskID: task.id, origin: .workReentry, createdAt: base, startAt: base)
        case .deferred:
            task.currentLine = AutodoLine(taskID: task.id, origin: .workReentry, createdAt: base)
            task.deferUntil = base.addingTimeInterval(3600)
        case .forgotten:
            task.currentLine = nil
        case .done:
            task.currentLine = nil
            task.remoteState = .closed
        }
        return task
    }

    func makeEvent(at now: Date) -> AutodoEvent {
        switch eventKind {
        case .act:
            return .act(at: now)
        case .unAct:
            return .unAct(at: now)
        case .deferWork:
            return .deferWork(until: now.addingTimeInterval(72_000), at: now)
        case .forget:
            return .forget(at: now)
        case .unforget:
            return .unforget(at: now)
        case .done:
            return .done(at: now)
        case .reopen:
            return .reopen(at: now)
        case .remoteHumanActivity:
            return .remoteHumanActivity(
                RemoteActivity(
                    externalEventID: "evt-matrix-1",
                    kind: .comment,
                    actorLogin: "alice",
                    actorKind: .human,
                    occurredAt: now,
                    deepLinkURL: URL(string: "https://github.com/acme/repo/issues/1#issuecomment-1")!,
                    preview: "New comment"
                )
            )
        case .remoteStatusChange:
            return .remoteStatusChange(SourceStatusPatch(summary: "Reviewer added"), at: now)
        case .remoteClosed:
            return .remoteClosed(state: .closed, at: now)
        case .deferTimerExpired:
            return .deferTimerExpired(at: now)
        }
    }
}
