import Foundation

struct AgentRateLimit: Sendable {
    let maxCalls: Int
    let windowSeconds: TimeInterval

    static let standard = AgentRateLimit(maxCalls: 30, windowSeconds: 60)
}

@MainActor
protocol AgentCommandPort: AnyObject {
    var agentTasks: [WorkTask] { get }
    var agentCounts: [String: ItemCounts] { get }

    func agentMetadata(forTaskIDs taskIDs: [String]) async throws -> [String: ItemMetadataBundle]
    func agentLines(forTaskID taskID: String) async throws -> [AutodoLine]
    func agentRecentEvents(forTaskID taskID: String, limit: Int) async throws -> [AgentRecentEvent]
    func agentEventExists(agentID: String, key: String) async throws -> Bool
    func executeAgentOperation(
        _ operation: AgentOperation,
        agentID: String,
        at now: Date
    ) async throws -> GraphEventAppendResult
    func agentPendingAction(
        agentID: String,
        operation: AgentOperation,
        at now: Date
    ) -> PendingAgentAction?
    func queueAgentPendingAction(_ action: PendingAgentAction) -> PendingAgentAction
}

@MainActor
final class AgentOperations {
    static let pendingLifetime: TimeInterval = 10 * 60

    private weak var port: (any AgentCommandPort)?
    private let clock: @MainActor () -> Date
    private let rateLimit: AgentRateLimit
    private var writeTimesByAgentID: [String: [Date]] = [:]

    init(
        port: any AgentCommandPort,
        clock: @escaping @MainActor () -> Date = Date.init,
        rateLimit: AgentRateLimit = .standard
    ) {
        self.port = port
        self.clock = clock
        self.rateLimit = rateLimit
    }

    func perform(
        _ operation: AgentOperation,
        as grant: AgentGrant,
        skipConfirmation: Bool = false
    ) async throws -> AgentOutcome {
        guard !grant.isRevoked else {
            throw AgentOperationError.grantRevoked
        }
        guard grant.scopes.contains(operation.scope) else {
            throw AgentOperationError.scopeDenied(operation.scope)
        }
        let port = try commandPort()

        if !operation.isKeyedWrite {
            try validateExistence(operation, in: port.agentTasks)
            return try await readResult(for: operation, port: port)
        }

        try validateExistence(operation, in: port.agentTasks)
        guard let key = operation.idempotencyKey else {
            throw AgentOperationError.invalidArgument(
                "This operation needs an idempotency key."
            )
        }
        if try await port.agentEventExists(agentID: grant.id, key: key) {
            return .duplicate(mutationResult(for: operation))
        }
        try validateGuards(operation, in: port.agentTasks)
        if !skipConfirmation,
           grant.confirmScopes.contains(operation.scope),
           let pending = port.agentPendingAction(
                agentID: grant.id,
                operation: operation,
                at: clock()
           ) {
            return .pending(pending.id)
        }
        if !skipConfirmation && grant.confirmScopes.contains(operation.scope) {
            let pending = port.queueAgentPendingAction(
                PendingAgentAction(
                    id: UUID().uuidString,
                    agentID: grant.id,
                    agentName: grant.name,
                    operation: operation,
                    summary: pendingSummary(for: operation, grant: grant, tasks: port.agentTasks),
                    createdAt: clock()
                )
            )
            return .pending(pending.id)
        }

        try consumeRateLimit(for: operation, agentID: grant.id)
        let now = clock()
        let appendResult = try await port.executeAgentOperation(
            operation,
            agentID: grant.id,
            at: now
        )
        let result = mutationResult(for: operation)
        return appendResult == .appended
            ? .done(result)
            : .duplicate(result)
    }

    private func commandPort() throws -> any AgentCommandPort {
        guard let port else {
            throw AgentOperationError.unavailable("The app command service is not available.")
        }
        return port
    }

    private func validateExistence(
        _ operation: AgentOperation,
        in tasks: [WorkTask]
    ) throws {
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        switch operation {
        case .listItems, .readCounts(nil), .undo, .redo:
            return
        case .getItem(let id):
            guard tasksByID[id] != nil else {
                throw AgentOperationError.itemNotFound(id)
            }
        case .readCounts(let id?):
            guard tasksByID[id] != nil else {
                throw AgentOperationError.itemNotFound(id)
            }
        case .recordWork(let itemId, _, _),
             .attachMetadata(let itemId, _, _):
            guard tasksByID[itemId] != nil else {
                throw AgentOperationError.itemNotFound(itemId)
            }
        case .act(let itemId, _),
             .unAct(let itemId, _),
             .defer(let itemId, _),
             .forget(let itemId, _),
             .done(let itemId, _),
             .pin(let itemId, _),
             .unpin(let itemId, _):
            _ = try task(itemId, in: tasksByID)
        case .unforget(let itemId, _), .reopen(let itemId, _):
            _ = try task(itemId, in: tasksByID)
        case .release(let itemId, _):
            _ = try task(itemId, in: tasksByID)
        case .merge(let itemId, let leadId, _):
            _ = try task(itemId, in: tasksByID)
            _ = try task(leadId, in: tasksByID)
        case .makeLead(let itemId, _):
            _ = try task(itemId, in: tasksByID)
        }
    }

    private func validateGuards(
        _ operation: AgentOperation,
        in tasks: [WorkTask]
    ) throws {
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        switch operation {
        case .listItems, .getItem, .readCounts, .recordWork,
             .attachMetadata, .undo, .redo, .unforget, .reopen:
            return
        case .act(let itemId, _),
             .unAct(let itemId, _),
             .defer(let itemId, _),
             .forget(let itemId, _),
             .done(let itemId, _),
             .pin(let itemId, _),
             .unpin(let itemId, _):
            let forest = MergeForest(tasks: tasks)
            if forest.isHidden(itemId) {
                throw AgentOperationError.hiddenMember(forest.root(of: itemId))
            }
        case .release(let itemId, _):
            do {
                _ = try MergeForest(tasks: tasks).release(lower: itemId)
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
        case .merge(let itemId, let leadId, _):
            let lower = tasksByID[itemId]!
            if lower.lifecycle == .acting {
                throw AgentOperationError.mergeWhileActing
            }
            do {
                _ = try MergeForest(tasks: tasks).merge(
                    lower: itemId,
                    lead: leadId
                )
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
        case .makeLead(let itemId, _):
            let member = tasksByID[itemId]!
            guard let leadID = member.mergedInto,
                  let lead = tasksByID[leadID]
            else {
                throw AgentOperationError.mergeRejected(.notAMember)
            }
            if lead.lifecycle == .acting {
                throw AgentOperationError.mergeWhileActing
            }
            do {
                _ = try MergeForest(tasks: tasks).promote(
                    member: member.id,
                    lead: lead.id
                )
            } catch let error as MergeError {
                throw AgentOperationError.mergeRejected(error)
            }
        }
    }

    private func task(
        _ itemID: String,
        in tasksByID: [String: WorkTask]
    ) throws -> WorkTask {
        guard let task = tasksByID[itemID] else {
            throw AgentOperationError.itemNotFound(itemID)
        }
        return task
    }

    private func consumeRateLimit(
        for operation: AgentOperation,
        agentID: String
    ) throws {
        guard [.lifecycle, .merge, .undo].contains(operation.scope) else {
            return
        }
        let now = clock()
        let cutoff = now.addingTimeInterval(-rateLimit.windowSeconds)
        let recent = (writeTimesByAgentID[agentID] ?? []).filter { $0 >= cutoff }
        guard recent.count < rateLimit.maxCalls else {
            throw AgentOperationError.rateLimited
        }
        writeTimesByAgentID[agentID] = recent + [now]
    }

    private func readResult(
        for operation: AgentOperation,
        port: any AgentCommandPort
    ) async throws -> AgentOutcome {
        switch operation {
        case .listItems(
            let query,
            let state,
            let source,
            let tag,
            let folder,
            let limit
        ):
            let items = try await listItems(
                query: query,
                state: state,
                source: source,
                tag: tag,
                folder: folder,
                limit: limit,
                port: port
            )
            return .done(.items(items))
        case .getItem(let id):
            return .done(.item(try await itemDetail(id: id, port: port)))
        case .readCounts(let id):
            return .done(.counts(countsResult(id: id, port: port)))
        case .recordWork, .attachMetadata, .act, .unAct, .defer, .forget,
             .unforget, .done, .reopen, .pin, .unpin, .merge, .release,
             .makeLead, .undo, .redo:
            throw AgentOperationError.invalidArgument(
                "A write operation cannot be read."
            )
        }
    }

    private func listItems(
        query: String?,
        state: AgentItemStateFilter,
        source: AgentItemSourceFilter,
        tag: String?,
        folder: String?,
        limit: Int,
        port: any AgentCommandPort
    ) async throws -> [AgentItemSummary] {
        let tasks = port.agentTasks
        let metadata = try await port.agentMetadata(
            forTaskIDs: tasks.map(\.id)
        )
        let forest = MergeForest(tasks: tasks)

        let matching = tasks.filter { task in
            let sourceMatches: Bool
            switch source {
            case .all: sourceMatches = true
            case .github: sourceMatches = task.source == .github
            case .azureDevOps: sourceMatches = task.source == .azureDevOps
            case .local: sourceMatches = task.source == .local
            case .external: sourceMatches = task.source == .external
            }
            guard sourceMatches,
                  stateAllows(state, task),
                  AssignedItemFilters.matchesSearch(task, query: query ?? "")
            else {
                return false
            }
            let projected = metadata[task.id] ?? .empty
            if let tag {
                let allTags = task.labels + projected.tags
                guard allTags.contains(where: {
                    $0.caseInsensitiveCompare(tag) == .orderedSame
                }) else {
                    return false
                }
            }
            if let folder {
                guard projected.folder?.caseInsensitiveCompare(folder) == .orderedSame
                        || projected.folders.contains(where: {
                            $0.caseInsensitiveCompare(folder) == .orderedSame
                        })
                else {
                    return false
                }
            }
            return true
        }
        let rootIDs = Set(matching.map { forest.root(of: $0.id) })
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let roots = rootIDs
            .compactMap { tasksByID[$0] }
            .sorted { AutodoStateMachine.rankKey(for: $0, isPinned: false)
                < AutodoStateMachine.rankKey(for: $1, isPinned: false) }
        return roots.prefix(limit).map { task in
            summary(
                for: task,
                tasks: tasks,
                metadata: metadata,
                port: port
            )
        }
    }

    private func itemDetail(
        id: String,
        port: any AgentCommandPort
    ) async throws -> AgentItemDetail {
        let tasks = port.agentTasks
        guard tasks.contains(where: { $0.id == id }) else {
            throw AgentOperationError.itemNotFound(id)
        }
        let forest = MergeForest(tasks: tasks)
        let memberIDs = forest.members(of: id)
        let metadata = try await port.agentMetadata(
            forTaskIDs: [id] + memberIDs
        )
        let lines = try await port.agentLines(forTaskID: id)
        let events = try await port.agentRecentEvents(forTaskID: id, limit: 10)
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let members = memberIDs
            .compactMap { tasksByID[$0] }
            .map {
                summary(
                    for: $0,
                    tasks: tasks,
                    metadata: metadata,
                    port: port
                )
            }
        let intervals = lines
            .compactMap { line -> AgentActiveInterval? in
                guard let start = line.startAt else { return nil }
                let end = line.endAt
                let seconds = line.durationSeconds
                    ?? max(0, (end ?? clock()).timeIntervalSince(start))
                return AgentActiveInterval(
                    start: start,
                    end: end,
                    seconds: seconds
                )
            }
            .sorted { $0.start > $1.start }

        return AgentItemDetail(
            summary: summary(
                for: tasks.first { $0.id == id }!,
                tasks: tasks,
                metadata: metadata,
                port: port
            ),
            activeIntervals: intervals,
            metadata: metadata[id] ?? .empty,
            members: members,
            recentAgentEvents: events
        )
    }

    private func countsResult(
        id: String?,
        port: any AgentCommandPort
    ) -> AgentCountsResult {
        let tasks = port.agentTasks
        let forest = MergeForest(tasks: tasks)
        let rolled = QueuePresentation.rolledUpCounts(port.agentCounts, in: forest)
        let ids: [String]
        if let id {
            ids = [id]
        } else {
            ids = tasks
                .map(\.id)
                .sorted()
        }
        return AgentCountsResult(
            items: ids.map { taskID in
                let rootID = forest.root(of: taskID)
                return AgentItemCounts(
                    id: taskID,
                    counts: rolled[rootID] ?? port.agentCounts[taskID] ?? .zero,
                    ownCounts: port.agentCounts[taskID] ?? .zero
                )
            }
        )
    }

    private func summary(
        for task: WorkTask,
        tasks: [WorkTask],
        metadata: [String: ItemMetadataBundle],
        port: any AgentCommandPort
    ) -> AgentItemSummary {
        let forest = MergeForest(tasks: tasks)
        let rootID = forest.root(of: task.id)
        let rolled = QueuePresentation.rolledUpCounts(port.agentCounts, in: forest)
        return AgentItemSummary(
            id: task.id,
            title: task.title,
            url: task.url,
            source: task.source,
            repository: task.repository,
            number: task.number,
            kind: task.kind,
            remoteState: task.remoteState,
            lifecycle: task.lifecycle,
            mergedInto: task.mergedInto,
            memberIDs: forest.members(of: task.id),
            counts: rolled[rootID] ?? port.agentCounts[task.id] ?? .zero,
            ownCounts: port.agentCounts[task.id] ?? .zero,
            metadata: metadata[task.id] ?? .empty
        )
    }

    private func mutationResult(
        for operation: AgentOperation
    ) -> AgentOperationResult {
        .mutation(
            AgentMutationResult(
                tool: operation.toolName,
                itemID: operation.itemID
            )
        )
    }

    private func pendingSummary(
        for operation: AgentOperation,
        grant: AgentGrant,
        tasks: [WorkTask]
    ) -> String {
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        func label(_ id: String) -> String {
            if let number = tasksByID[id]?.number {
                return "#\(number)"
            }
            return tasksByID[id]?.title ?? id
        }

        switch operation {
        case .merge(let itemId, let leadId, _):
            return "\(grant.name) wants to merge \(label(itemId)) into \(label(leadId))."
        case .release(let itemId, _):
            return "\(grant.name) wants to release \(label(itemId))."
        case .makeLead(let itemId, _):
            return "\(grant.name) wants to make \(label(itemId)) the lead."
        case .act(let itemId, _):
            return "\(grant.name) wants to act on \(label(itemId))."
        case .unAct(let itemId, _):
            return "\(grant.name) wants to stop \(label(itemId))."
        case .defer(let itemId, _):
            return "\(grant.name) wants to defer \(label(itemId))."
        case .forget(let itemId, _):
            return "\(grant.name) wants to forget \(label(itemId))."
        case .unforget(let itemId, _):
            return "\(grant.name) wants to restore \(label(itemId))."
        case .done(let itemId, _):
            return "\(grant.name) wants to finish \(label(itemId))."
        case .reopen(let itemId, _):
            return "\(grant.name) wants to reopen \(label(itemId))."
        case .pin(let itemId, _):
            return "\(grant.name) wants to pin \(label(itemId))."
        case .unpin(let itemId, _):
            return "\(grant.name) wants to unpin \(label(itemId))."
        case .undo:
            return "\(grant.name) wants to undo the last action."
        case .redo:
            return "\(grant.name) wants to redo the last action."
        case .listItems, .getItem, .readCounts, .recordWork, .attachMetadata:
            return "\(grant.name) wants to run an agent action."
        }
    }

    private func stateAllows(
        _ filter: AgentItemStateFilter,
        _ task: WorkTask
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .open:
            return AssignedItemState.open.allows(
                task.remoteState,
                lifecycle: task.lifecycle
            )
        case .closed:
            return AssignedItemState.closed.allows(
                task.remoteState,
                lifecycle: task.lifecycle
            )
        }
    }
}
