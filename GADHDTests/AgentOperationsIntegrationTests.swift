import Foundation
import Testing
@testable import GADHD

@Suite("Agent operations integration")
@MainActor
struct AgentOperationsIntegrationTests {
    @Test
    func lifecycleWritesAreIdempotentAndUndoAsOneStep() async throws {
        let store = try makeMemoryGraphStore()
        let model = makeAgentModel(graphStore: store)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let item = try #require(model.addLocalIdea("Agent lifecycle", at: now))
        await model.flushPendingWrites()
        let minted = try model.mintAgent(
            name: "Claude",
            scopes: [.lifecycle, .undo],
            confirmScopes: []
        )

        let operation = AgentOperation.act(
            itemId: item.id,
            key: "act-once"
        )
        #expect(
            try await model.performAgentOperation(
                operation,
                token: minted.token
            ).isDone
        )
        #expect(
            try await model.performAgentOperation(
                operation,
                token: minted.token
            ).isDuplicate
        )
        await model.flushPendingWrites()

        #expect(model.tasks.first { $0.id == item.id }?.lifecycle == .acting)
        #expect(model.itemCounts[item.id]?.agent == 1)
        #expect(model.itemCounts[item.id]?.act == 0)
        #expect(model.todaySummary.todayTouchCount == 0)
        #expect(
            try await store.recentAgentEvents(
                taskID: item.id,
                limit: 10
            ).count == 1
        )

        #expect(
            try await model.performAgentOperation(
                .undo(key: "undo-act"),
                token: minted.token
            ).isDone
        )
        await model.flushPendingWrites()
        #expect(model.tasks.first { $0.id == item.id }?.lifecycle == .idle)
        #expect(model.undoHistory.redoCount == 1)
        #expect(model.itemCounts[item.id]?.agent == 2)
        #expect(model.itemCounts[item.id]?.act == 0)
        #expect(model.todaySummary.todayTouchCount == 0)
        #expect(model.agentAuditLog.count == 3)
    }

    @Test
    func mergeWritesAreIdempotentAndKeepCountsRolledUp() async throws {
        let store = try makeMemoryGraphStore()
        let model = makeAgentModel(graphStore: store)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let lead = try #require(model.addLocalIdea("Lead", at: now))
        let lower = try #require(
            model.addLocalIdea("Lower", at: now.addingTimeInterval(1))
        )
        await model.flushPendingWrites()
        let minted = try model.mintAgent(
            name: "Merge agent",
            scopes: [.merge, .read],
            confirmScopes: []
        )
        let operation = AgentOperation.merge(
            itemId: lower.id,
            leadId: lead.id,
            key: "merge-once"
        )

        #expect(
            try await model.performAgentOperation(
                operation,
                token: minted.token
            ).isDone
        )
        #expect(
            try await model.performAgentOperation(
                operation,
                token: minted.token
            ).isDuplicate
        )
        await model.flushPendingWrites()

        #expect(model.tasks.first { $0.id == lower.id }?.mergedInto == lead.id)
        #expect(model.visibleTasks.map(\.id) == [lead.id])
        #expect(model.itemCounts[lower.id]?.agent == 1)
        #expect(model.rolledUpItemCounts[lead.id]?.agent == 1)
        #expect(
            try await store.recentAgentEvents(
                taskID: lower.id,
                limit: 10
            ).map(\.type) == [AgentEventType.merge.rawValue]
        )
        let detailOutcome = try await model.performAgentOperation(
            .getItem(id: lead.id),
            token: minted.token
        )
        guard case .done(.item(let detail)) = detailOutcome else {
            Issue.record("Expected a lead detail.")
            return
        }
        #expect(detail.summary.memberIDs == [lower.id])
        #expect(detail.summary.counts.agent == 1)
        #expect(detail.members.map(\.id) == [lower.id])

        let makeLead = AgentOperation.makeLead(
            itemId: lower.id,
            key: "make-lead-once"
        )
        #expect(
            try await model.performAgentOperation(
                makeLead,
                token: minted.token
            ).isDone
        )
        #expect(
            try await model.performAgentOperation(
                makeLead,
                token: minted.token
            ).isDuplicate
        )
        await model.flushPendingWrites()
        #expect(model.tasks.first { $0.id == lead.id }?.mergedInto == lower.id)
        #expect(model.rolledUpItemCounts[lower.id]?.agent == 2)
    }

    @Test
    func recordWorkCreatesOneEventPerItemWithoutChangingIntervals() async throws {
        let store = try makeMemoryGraphStore()
        let model = makeAgentModel(graphStore: store)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let items = (0..<3).compactMap { index in
            model.addLocalIdea(
                "Work \(index)",
                at: now.addingTimeInterval(TimeInterval(index))
            )
        }
        await model.flushPendingWrites()
        let beforeLines = try await store.lines(forTaskIDs: items.map(\.id))
        let minted = try model.mintAgent(
            name: "Work agent",
            scopes: [.work, .read],
            confirmScopes: []
        )

        for (index, item) in items.enumerated() {
            let operation = AgentOperation.recordWork(
                itemId: item.id,
                key: "work-\(index)",
                bundle: ItemMetadataBundle(
                    sessionId: "session-\(index)",
                    tags: ["swift"],
                    folder: "/work",
                    tokens: ["input": index + 1],
                    summary: "Worked on item \(index)"
                )
            )
            #expect(
                try await model.performAgentOperation(
                    operation,
                    token: minted.token
                ).isDone
            )
            if index == 0 {
                #expect(
                    try await model.performAgentOperation(
                        operation,
                        token: minted.token
                    ).isDuplicate
                )
            }
        }
        await model.flushPendingWrites()

        #expect(items.allSatisfy {
            model.itemCounts[$0.id]?.agent == 1
                && model.itemCounts[$0.id]?.act == 0
        })
        #expect(
            try await store.lines(forTaskIDs: items.map(\.id)) == beforeLines
        )
        #expect(model.tasks.allSatisfy { $0.lifecycle == .idle })
        #expect(model.todaySummary.todayTouchCount == 0)
        #expect(
            try await store.knownExternalEventIDs(provider: .local)
                .filter { $0.hasPrefix("agent:\(minted.grant.id):work-") }
                .count == 3
        )

        let detail = try await model.performAgentOperation(
            .getItem(id: items[0].id),
            token: minted.token
        )
        guard case .done(.item(let itemDetail)) = detail else {
            Issue.record("Expected an item detail.")
            return
        }
        #expect(itemDetail.activeIntervals.isEmpty)
        #expect(itemDetail.metadata.summary == "Worked on item 0")
        #expect(itemDetail.recentAgentEvents.count == 1)

        let listed = try await model.performAgentOperation(
            .listItems(
                query: nil,
                state: .all,
                source: .local,
                tag: "swift",
                folder: "/work",
                limit: 10
            ),
            token: minted.token
        )
        guard case .done(.items(let listedItems)) = listed else {
            Issue.record("Expected an item list.")
            return
        }
        #expect(listedItems.count == 3)
        #expect(listedItems.allSatisfy { $0.ownCounts.agent == 1 })

        let countsRead = try await model.performAgentOperation(
            .readCounts(id: items[0].id),
            token: minted.token
        )
        guard case .done(.counts(let countsResult)) = countsRead,
              let firstCounts = countsResult.items.first
        else {
            Issue.record("Expected item counts.")
            return
        }
        #expect(firstCounts.counts.agent == 1)
        #expect(firstCounts.ownCounts.agent == 1)

        #expect(
            model.updateAgent(
                id: minted.grant.id,
                scopes: [.work, .read, .meta],
                confirmScopes: []
            )
        )
        _ = try await model.performAgentOperation(
            .attachMetadata(
                itemId: items[0].id,
                key: "attach-1",
                bundle: ItemMetadataBundle(
                    tags: ["metadata"],
                    fields: ["branch": "main"]
                )
            ),
            token: minted.token
        )
        await model.flushPendingWrites()
        #expect(model.itemCounts[items[0].id]?.agent == 1)
    }

    @Test
    func rejectsHiddenMembersAndActingMergeMembers() async throws {
        let model = makeAgentModel(graphStore: try makeMemoryGraphStore())
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let lead = try #require(model.addLocalIdea("Lead", at: now))
        let member = try #require(
            model.addLocalIdea("Member", at: now.addingTimeInterval(1))
        )
        model.merge(taskID: member.id, into: lead.id, at: now.addingTimeInterval(2))
        await model.flushPendingWrites()
        let minted = try model.mintAgent(
            name: "Lifecycle agent",
            scopes: [.lifecycle, .merge],
            confirmScopes: []
        )

        await expectAgentError(.hiddenMember(lead.id)) {
            try await model.performAgentOperation(
                .act(itemId: member.id, key: "hidden-act"),
                token: minted.token
            )
        }

        model.release(taskID: member.id, at: now.addingTimeInterval(3))
        model.act(
            taskID: member.id,
            launchContext: false,
            at: now.addingTimeInterval(4)
        )
        await model.flushPendingWrites()
        await expectAgentError(.mergeWhileActing) {
            try await model.performAgentOperation(
                .merge(
                    itemId: member.id,
                    leadId: lead.id,
                    key: "acting-merge"
                ),
                token: minted.token
            )
        }
    }

    @Test
    func confirmationApprovesDismissesAndExpiresPendingActions() async throws {
        var clock = Date(timeIntervalSince1970: 1_780_000_000)
        let model = makeAgentModel(
            graphStore: try makeMemoryGraphStore(),
            clock: { clock }
        )
        let approveItem = try #require(
            model.addLocalIdea("Approve", at: clock)
        )
        let dismissItem = try #require(
            model.addLocalIdea("Dismiss", at: clock.addingTimeInterval(1))
        )
        let expireItem = try #require(
            model.addLocalIdea("Expire", at: clock.addingTimeInterval(2))
        )
        let minted = try model.mintAgent(
            name: "Claude",
            scopes: [.lifecycle],
            confirmScopes: [.lifecycle]
        )

        let approveOutcome = try await model.performAgentOperation(
            .act(itemId: approveItem.id, key: "approve-act"),
            token: minted.token
        )
        guard case .pending(let approveID) = approveOutcome else {
            Issue.record("Expected a pending action.")
            return
        }
        #expect(model.tasks.first { $0.id == approveItem.id }?.lifecycle == .idle)
        #expect(try await model.approvePendingAgentAction(id: approveID).isDone)
        #expect(model.tasks.first { $0.id == approveItem.id }?.lifecycle == .acting)

        let dismissOutcome = try await model.performAgentOperation(
            .defer(itemId: dismissItem.id, key: "dismiss-defer"),
            token: minted.token
        )
        guard case .pending(let dismissID) = dismissOutcome else {
            Issue.record("Expected a pending action.")
            return
        }
        #expect(model.dismissPendingAgentAction(id: dismissID))
        #expect(model.pendingAgentActions.isEmpty)

        let expireOutcome = try await model.performAgentOperation(
            .forget(itemId: expireItem.id, key: "expire-forget"),
            token: minted.token
        )
        guard case .pending(let expireID) = expireOutcome else {
            Issue.record("Expected a pending action.")
            return
        }
        clock += AgentOperations.pendingLifetime + 1
        await expectAgentError(
            .unavailable("This pending action expired or was removed.")
        ) {
            try await model.approvePendingAgentAction(id: expireID)
        }
        #expect(model.tasks.first { $0.id == expireItem.id }?.lifecycle == .idle)
        #expect(model.pendingAgentActions.isEmpty)
    }

    @Test
    func rateLimitUsesOneSlidingWindowPerGrant() async throws {
        let port = RateLimitCommandPort()
        var now = Date(timeIntervalSince1970: 1_780_000_000)
        let operations = AgentOperations(
            port: port,
            clock: { now },
            rateLimit: AgentRateLimit(maxCalls: 2, windowSeconds: 60)
        )
        let grant = AgentGrant(
            id: "rate-agent",
            name: "Rate agent",
            tokenHash: String(repeating: "a", count: 64),
            scopes: [.lifecycle],
            createdAt: now
        )

        #expect(
            try await operations.perform(
                .act(itemId: "item-1", key: "key-1"),
                as: grant
            ).isDone
        )
        #expect(
            try await operations.perform(
                .act(itemId: "item-1", key: "key-2"),
                as: grant
            ).isDone
        )
        await expectAgentError(.rateLimited) {
            try await operations.perform(
                .act(itemId: "item-1", key: "key-3"),
                as: grant
            )
        }

        now += 61
        #expect(
            try await operations.perform(
                .act(itemId: "item-1", key: "key-4"),
                as: grant
            ).isDone
        )
    }

    @Test
    func persistsAgentLastUseAtMostOncePerMinute() async throws {
        var now = Date(timeIntervalSince1970: 1_780_000_000)
        let manifestStore = MemoryManifestStore(manifest: .initial)
        let model = GADHDAppModel(
            manifestStore: manifestStore,
            graphStore: try makeMemoryGraphStore(),
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            agentRegistry: AgentRegistry(randomBytes: { count in
                Array(repeating: 5, count: count)
            }),
            agentClock: { now }
        )
        let item = try #require(model.addLocalIdea("Read item", at: now))
        let minted = try model.mintAgent(
            name: "Reader",
            scopes: [.read],
            confirmScopes: []
        )
        #expect(manifestStore.saveCount == 1)

        _ = try await model.performAgentOperation(
            .getItem(id: item.id),
            token: minted.token
        )
        #expect(manifestStore.saveCount == 2)
        now += 30
        _ = try await model.performAgentOperation(
            .getItem(id: item.id),
            token: minted.token
        )
        #expect(manifestStore.saveCount == 2)
        #expect(model.agents.first?.lastUsedAt == now)

        now += 31
        _ = try await model.performAgentOperation(
            .getItem(id: item.id),
            token: minted.token
        )
        #expect(manifestStore.saveCount == 3)
    }

    @Test
    func boundsPendingActionsAndTheAuditRing() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let model = makeAgentModel(
            graphStore: try makeMemoryGraphStore(),
            clock: { now }
        )
        let item = try #require(model.addLocalIdea("Bounded logs", at: now))
        let lifecycle = try model.mintAgent(
            name: "Lifecycle agent",
            scopes: [.lifecycle],
            confirmScopes: [.lifecycle]
        )
        for index in 0..<21 {
            _ = try await model.performAgentOperation(
                .act(itemId: item.id, key: "pending-\(index)"),
                token: lifecycle.token
            )
        }
        #expect(model.pendingAgentActions.count == 20)
        #expect(model.pendingAgentActions.first?.operation.idempotencyKey == "pending-1")

        let readModel = makeAgentModel(
            graphStore: try makeMemoryGraphStore(),
            clock: { now }
        )
        let readItem = try #require(readModel.addLocalIdea("Audit item", at: now))
        let reader = try readModel.mintAgent(
            name: "Reader",
            scopes: [.read],
            confirmScopes: []
        )
        for _ in 0..<205 {
            _ = try await readModel.performAgentOperation(
                .getItem(id: readItem.id),
                token: reader.token
            )
        }
        #expect(readModel.agentAuditLog.count == 200)
    }
}

@MainActor
private func makeAgentModel(
    graphStore: any GraphStoring,
    clock: @escaping @MainActor () -> Date = Date.init
) -> GADHDAppModel {
    GADHDAppModel(
        manifestStore: MemoryManifestStore(manifest: .initial),
        graphStore: graphStore,
        accountSession: StubAccountSession(),
        githubClient: DelayedGitHubClient(items: []),
        adoSession: StubAzureDevOpsSession(),
        agentRegistry: AgentRegistry(randomBytes: { count in
            Array(repeating: 9, count: count)
        }),
        agentClock: clock
    )
}

private extension AgentOutcome {
    var isDone: Bool {
        if case .done = self { return true }
        return false
    }

    var isDuplicate: Bool {
        if case .duplicate = self { return true }
        return false
    }
}

@MainActor
private final class RateLimitCommandPort: AgentCommandPort {
    var tasks = [testWorkTask(id: "item-1")]
    var keys = Set<String>()

    var agentTasks: [WorkTask] { tasks }
    var agentCounts: [String: ItemCounts] { [:] }

    func agentMetadata(
        forTaskIDs taskIDs: [String]
    ) async throws -> [String: ItemMetadataBundle] { [:] }

    func agentLines(
        forTaskID taskID: String
    ) async throws -> [AutodoLine] { [] }

    func agentRecentEvents(
        forTaskID taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] { [] }

    func agentEventExists(
        agentID: String,
        key: String
    ) async throws -> Bool {
        keys.contains("\(agentID):\(key)")
    }

    func executeAgentOperation(
        _ operation: AgentOperation,
        agentID: String,
        at now: Date
    ) async throws -> GraphEventAppendResult {
        keys.insert("\(agentID):\(operation.idempotencyKey ?? "")")
        return .appended
    }

    func agentPendingAction(
        agentID: String,
        operation: AgentOperation,
        at now: Date
    ) -> PendingAgentAction? { nil }

    func queueAgentPendingAction(
        _ action: PendingAgentAction
    ) -> PendingAgentAction { action }
}

@MainActor
private func expectAgentError(
    _ expected: AgentOperationError,
    operation: @MainActor () async throws -> AgentOutcome
) async {
    do {
        _ = try await operation()
        Issue.record("Expected \(expected), but the operation succeeded.")
    } catch let error as AgentOperationError {
        #expect(error == expected)
    } catch {
        Issue.record("Expected AgentOperationError, got \(error)")
    }
}
