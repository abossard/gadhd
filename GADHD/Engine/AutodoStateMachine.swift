import Foundation

// MARK: - Pure Finite State Engine (abossard/autodo.us + Multi-Source Event Surges)

enum AutodoEvent: Equatable, Sendable {
    case act(at: Date)
    case unAct(at: Date)
    case deferWork(until: Date, at: Date)
    case forget(at: Date)
    case unforget(at: Date)
    case done(at: Date)
    case reopen(at: Date)
    case acknowledgeAttention(at: Date)
    case remoteHumanActivity(RemoteActivity)
    case remoteSelfActivity(RemoteActivity)
    case remoteStatusChange(SourceStatusPatch, at: Date)
    case remoteClosed(state: WorkItemState, at: Date)
    /// The source no longer lists the item for the user. This does not say that the item closed.
    case remoteOutOfScope(at: Date)
    case deferTimerExpired(at: Date)
}

enum AutodoTransitionError: Error, Equatable, Sendable {
    case illegalTransition(from: AutodoLifecycleState, event: String)
}

struct SupersededEdge: Equatable, Sendable {
    let fromLineID: String
    let toLineID: String
}

struct AutodoGraphEventRecord: Equatable, Sendable {
    /// Event types that record one explicit user choice (`InteractionLedger`) start with this prefix.
    static let touchEventPrefix = "touch_"

    let taskID: String
    let provider: WorkSource
    let externalEventID: String?
    let eventType: String
    let actorLogin: String?
    let actorKind: ActorKind
    let deepLinkURL: URL?
    let summary: String
    let occurredAt: Date
    let agentID: String?
    let metaJSON: String?

    init(
        taskID: String,
        provider: WorkSource,
        externalEventID: String?,
        eventType: String,
        actorLogin: String?,
        actorKind: ActorKind,
        deepLinkURL: URL?,
        summary: String,
        occurredAt: Date,
        agentID: String? = nil,
        metaJSON: String? = nil
    ) {
        self.taskID = taskID
        self.provider = provider
        self.externalEventID = externalEventID
        self.eventType = eventType
        self.actorLogin = actorLogin
        self.actorKind = actorKind
        self.deepLinkURL = deepLinkURL
        self.summary = summary
        self.occurredAt = occurredAt
        self.agentID = agentID
        self.metaJSON = metaJSON
    }
}

struct AutodoTransitionOutput: Equatable, Sendable {
    let task: WorkTask
    let sealedLines: [AutodoLine]
    let createdLines: [AutodoLine]
    let supersededEdges: [SupersededEdge]
    let graphEvents: [AutodoGraphEventRecord]
}

struct AutodoRankKey: Comparable, Equatable, Sendable {
    let lane: AutodoLane
    let rankTimestamp: TimeInterval
    let stableID: String

    static func < (lhs: AutodoRankKey, rhs: AutodoRankKey) -> Bool {
        if lhs.lane != rhs.lane {
            return lhs.lane < rhs.lane
        }
        if lhs.rankTimestamp != rhs.rankTimestamp {
            return lhs.rankTimestamp > rhs.rankTimestamp
        }
        return lhs.stableID < rhs.stableID
    }
}

/// Extracts `#tag` and `@person` tokens from free-form idea titles (`abossard/autodo.us` convention).
enum AutodoTextParser {
    static func extractMetadata(from text: String) -> (tags: [String], people: [String]) {
        let tags = matches(in: text, pattern: #"(?:^|\s)#([A-Za-z][A-Za-z0-9_\-]{0,40})"#)
        let people = matches(in: text, pattern: #"(?:^|\s)@([A-Za-z0-9][A-Za-z0-9_\-]{0,38})"#)
        return (deduplicated(tags), deduplicated(people))
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: text)
            else {
                return nil
            }
            return String(text[capture])
        }
    }

    private static func deduplicated(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let key = value.lowercased()
            if seen.insert(key).inserted {
                result.append(value)
            }
        }
        return result
    }
}

enum AutodoStateMachine {
    // MARK: - Single Source of Lane & Ranking Truth

    static func lane(for task: WorkTask, isPinned: Bool) -> AutodoLane {
        switch task.lifecycle {
        case .acting:
            return .acting
        case .done:
            return .done
        case .forgotten:
            return .forgotten
        case .deferred:
            return .deferred
        case .idle:
            if task.attention != nil {
                return .surged
            }
            return isPinned ? .focus : .stream
        }
    }

    static func rankKey(for task: WorkTask, isPinned: Bool) -> AutodoRankKey {
        let taskLane = lane(for: task, isPinned: isPinned)
        let effectiveTimestamp: Date
        if let attentionAt = task.attention?.occurredAt, taskLane == .surged {
            effectiveTimestamp = max(task.rankTimestamp, attentionAt)
        } else {
            effectiveTimestamp = max(task.rankTimestamp, task.currentLine?.createdAt ?? task.remoteUpdatedAt)
        }
        return AutodoRankKey(
            lane: taskLane,
            rankTimestamp: effectiveTimestamp.timeIntervalSince1970,
            stableID: task.id
        )
    }

    static func sortTasks(_ tasks: [WorkTask], pinnedIDs: Set<String> = []) -> [WorkTask] {
        tasks.sorted {
            rankKey(for: $0, isPinned: pinnedIDs.contains($0.id))
                < rankKey(for: $1, isPinned: pinnedIDs.contains($1.id))
        }
    }

    // MARK: - Task Creation (Local Idea or First-Seen Remote Item)

    static func createLocalIdea(
        title: String,
        at now: Date,
        id: String = "local:\(UUID().uuidString)"
    ) -> AutodoTransitionOutput {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = AutodoTextParser.extractMetadata(from: trimmed)
        let initialLine = AutodoLine(
            taskID: id,
            origin: .created,
            createdAt: now,
            passedOn: false
        )
        let task = WorkTask(
            id: id,
            source: .local,
            kind: .idea,
            remoteState: .open,
            number: nil,
            title: trimmed,
            url: nil,
            repository: nil,
            organization: nil,
            project: nil,
            repositoryOwnerKind: .unknown,
            roles: [.local],
            reviewStatus: nil,
            labels: extracted.tags,
            people: extracted.people,
            issueType: nil,
            parent: nil,
            lifecycle: .idle,
            currentLine: initialLine,
            totalWorkSeconds: 0,
            sessionCount: 0,
            attention: nil,
            latestActivity: nil,
            remoteUpdatedAt: now,
            hydratedRemoteUpdatedAt: nil,
            createdAt: now,
            rankTimestamp: now,
            headerFingerprint: nil,
            lastMyActivityAt: now,
            lastOtherActivityAt: nil,
            lastOtherActorLogin: nil
        )
        let event = AutodoGraphEventRecord(
            taskID: id,
            provider: .local,
            externalEventID: nil,
            eventType: "created",
            actorLogin: nil,
            actorKind: .viewer,
            deepLinkURL: nil,
            summary: "Added idea",
            occurredAt: now
        )
        return AutodoTransitionOutput(
            task: task,
            sealedLines: [],
            createdLines: [initialLine],
            supersededEdges: [],
            graphEvents: [event]
        )
    }

    static func seedRemoteTask(
        from remote: RemoteWorkItem,
        isInitialBaseline: Bool,
        at now: Date
    ) -> AutodoTransitionOutput {
        let isOpen = remote.remoteState == .open
        let latest = latestMeaningfulActivity(in: remote.activities)
        let initialLine: AutodoLine? = isOpen
            ? AutodoLine(
                taskID: remote.canonicalID,
                origin: .created,
                createdAt: remote.remoteUpdatedAt,
                passedOn: false,
                deepLinkURL: latest?.deepLinkURL ?? remote.url,
                summary: latest.map { "@\($0.actorLogin): \($0.preview)" }
            )
            : nil

        // On an initial connect/seed for a scope, keep existing items calm without flooding surge banners.
        var initialAttention: AttentionSignal?
        if !isInitialBaseline && isOpen {
            if let latest, latest.actorKind == .human {
                initialAttention = AttentionSignal(
                    externalEventID: latest.externalEventID,
                    kind: attentionKind(for: latest),
                    actorLogin: latest.actorLogin,
                    preview: latest.preview,
                    deepLinkURL: latest.deepLinkURL,
                    occurredAt: latest.occurredAt
                )
            } else if remote.roles.contains(.reviewer) {
                initialAttention = AttentionSignal(
                    externalEventID: "\(remote.canonicalID):review_requested",
                    kind: .reviewRequested,
                    actorLogin: remote.organization,
                    preview: "Flagged for your review",
                    deepLinkURL: remote.url,
                    occurredAt: remote.remoteUpdatedAt
                )
            }
        }

        let latestViewer = remote.activities
            .filter { $0.actorKind == .viewer }
            .max { $0.occurredAt < $1.occurredAt }
        let latestHuman = remote.activities
            .filter { $0.actorKind == .human }
            .max { $0.occurredAt < $1.occurredAt }

        let seededMyAt: Date? = {
            let authoredAt = remote.roles.contains(.authored) ? remote.createdAt : nil
            switch (latestViewer?.occurredAt, authoredAt) {
            case (let v?, let a?): return max(v, a)
            case (let v?, nil): return v
            case (nil, let a?): return a
            case (nil, nil): return nil
            }
        }()
        let seededOtherAt: Date? = latestHuman?.occurredAt ?? (remote.roles.contains(.authored) ? nil : remote.remoteUpdatedAt)
        let seededOtherActor: String? = latestHuman?.actorLogin

        let rankTS = initialAttention?.occurredAt ?? initialLine?.createdAt ?? remote.remoteUpdatedAt
        let task = WorkTask(
            id: remote.canonicalID,
            source: remote.source,
            kind: remote.kind,
            remoteState: remote.remoteState,
            number: remote.number,
            title: remote.title,
            url: remote.url,
            repository: remote.repository,
            organization: remote.organization,
            project: remote.project,
            repositoryOwnerKind: remote.repositoryOwnerKind,
            roles: remote.roles,
            reviewStatus: remote.reviewStatus,
            labels: remote.labels,
            people: remote.people,
            issueType: remote.issueType,
            parent: remote.parent,
            lifecycle: isOpen ? .idle : .done,
            currentLine: initialLine,
            totalWorkSeconds: 0,
            sessionCount: 0,
            attention: initialAttention,
            latestActivity: latest,
            remoteUpdatedAt: remote.remoteUpdatedAt,
            hydratedRemoteUpdatedAt: remote.wasHydrated ? remote.remoteUpdatedAt : nil,
            createdAt: remote.createdAt,
            rankTimestamp: rankTS,
            headerFingerprint: remote.headerFingerprint,
            lastMyActivityAt: seededMyAt,
            lastOtherActivityAt: seededOtherAt,
            lastOtherActorLogin: seededOtherActor,
            needsBaselineHydration: isInitialBaseline && !remote.wasHydrated,
            baselineActivityCutoffAt: isInitialBaseline ? remote.remoteUpdatedAt : nil
        )

        var seededEvents: [AutodoGraphEventRecord] = remote.activities.map { activity in
            AutodoGraphEventRecord(
                taskID: remote.canonicalID,
                provider: remote.source,
                externalEventID: activity.externalEventID,
                eventType: activity.actorKind == .viewer ? "self_activity" : "incoming_comment",
                actorLogin: activity.actorLogin,
                actorKind: activity.actorKind,
                deepLinkURL: activity.deepLinkURL,
                summary: activity.preview,
                occurredAt: activity.occurredAt
            )
        }
        if seededEvents.isEmpty {
            seededEvents.append(
                AutodoGraphEventRecord(
                    taskID: remote.canonicalID,
                    provider: remote.source,
                    externalEventID: "\(remote.canonicalID):seed",
                    eventType: "ingested",
                    actorLogin: nil,
                    actorKind: .system,
                    deepLinkURL: remote.url,
                    summary: "Synced from \(remote.source.title)",
                    occurredAt: now
                )
            )
        }

        return AutodoTransitionOutput(
            task: task,
            sealedLines: [],
            createdLines: initialLine.map { [$0] } ?? [],
            supersededEdges: [],
            graphEvents: seededEvents
        )
    }

    // MARK: - Core Pure Transition Function (5 states x 14 events)

    /// Every `(lifecycle, event)` pair has one explicit outcome: a changed task, an unchanged task, or an illegal transition.
    static func transition(
        _ task: WorkTask,
        on event: AutodoEvent,
        actor: CommandActor = .user
    ) -> Result<AutodoTransitionOutput, AutodoTransitionError> {
        // Viewer activity never raises attention, so every state treats it as self-activity.
        if case .remoteHumanActivity(let activity) = event, activity.actorKind == .viewer {
            return transition(task, on: .remoteSelfActivity(activity), actor: actor)
        }

        let result: Result<AutodoTransitionOutput, AutodoTransitionError>
        switch task.lifecycle {
        case .idle:
            result = transitionFromIdle(task, on: event)
        case .acting:
            result = transitionFromActing(task, on: event)
        case .deferred:
            result = transitionFromDeferred(task, on: event)
        case .forgotten:
            result = transitionFromForgotten(task, on: event)
        case .done:
            result = transitionFromDone(task, on: event)
        }
        return result
            .map { stampingActivity($0, original: task, event: event) }
            .map { attributing($0, to: actor) }
    }

    /// Stamps `lastMyActivityAt` on user/viewer actions and `lastOtherActivityAt` on external human updates.
    private static func stampingActivity(
        _ output: AutodoTransitionOutput,
        original: WorkTask,
        event: AutodoEvent
    ) -> AutodoTransitionOutput {
        // Leave pure no-op transitions untouched (except remote activities that still carry real timestamps).
        let changed = output.task != original || !output.graphEvents.isEmpty
        var updated = output.task

        switch event {
        case .act(let now),
             .unAct(let now),
             .deferWork(_, let now),
             .forget(let now),
             .unforget(let now),
             .done(let now),
             .reopen(let now),
             .acknowledgeAttention(let now):
            if changed {
                updated.lastMyActivityAt = maxDate(updated.lastMyActivityAt, now)
            }
        case .remoteSelfActivity(let activity):
            updated.lastMyActivityAt = maxDate(updated.lastMyActivityAt, activity.occurredAt)
        case .remoteHumanActivity(let activity):
            if activity.actorKind == .human {
                if updated.lastOtherActivityAt == nil || activity.occurredAt >= updated.lastOtherActivityAt! {
                    updated.lastOtherActivityAt = activity.occurredAt
                    if !activity.actorLogin.isEmpty {
                        updated.lastOtherActorLogin = activity.actorLogin
                    }
                }
            }
        case .remoteStatusChange(_, let now),
             .remoteClosed(_, let now):
            // A status update names no actor. It replaces an older actor and never a newer one.
            if updated.lastOtherActivityAt == nil || now >= updated.lastOtherActivityAt! {
                updated.lastOtherActivityAt = now
                updated.lastOtherActorLogin = nil
            }
        case .deferTimerExpired, .remoteOutOfScope:
            break
        }

        guard updated != output.task else { return output }
        return AutodoTransitionOutput(
            task: updated,
            sealedLines: output.sealedLines,
            createdLines: output.createdLines,
            supersededEdges: output.supersededEdges,
            graphEvents: output.graphEvents
        )
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date) -> Date {
        guard let lhs else { return rhs }
        return max(lhs, rhs)
    }

    private static func attributing(
        _ output: AutodoTransitionOutput,
        to actor: CommandActor
    ) -> AutodoTransitionOutput {
        guard let agentID = actor.agentID else { return output }
        let graphEvents = output.graphEvents.map { event in
            guard event.eventType.hasPrefix(AutodoGraphEventRecord.touchEventPrefix) else {
                return event
            }
            return AutodoGraphEventRecord(
                taskID: event.taskID,
                provider: .local,
                externalEventID: event.externalEventID,
                eventType: event.eventType,
                actorLogin: event.actorLogin,
                actorKind: event.actorKind,
                deepLinkURL: event.deepLinkURL,
                summary: event.summary,
                occurredAt: event.occurredAt,
                agentID: agentID,
                metaJSON: event.metaJSON
            )
        }
        return AutodoTransitionOutput(
            task: output.task,
            sealedLines: output.sealedLines,
            createdLines: output.createdLines,
            supersededEdges: output.supersededEdges,
            graphEvents: graphEvents
        )
    }

    // MARK: - Single-Active Batch and Defer Sweep

    /// Makes `taskID` the one `acting` task. Every other `acting` task stops first, inside the same batch.
    /// The batch ends with the target's output, so one store transaction can save it whole.
    static func act(
        on taskID: String,
        allTasks: [WorkTask],
        at now: Date,
        actor: CommandActor = .user
    ) -> Result<[AutodoTransitionOutput], AutodoTransitionError> {
        guard let target = allTasks.first(where: { $0.id == taskID }) else {
            return .success([])
        }

        let targetOutput: AutodoTransitionOutput
        switch transition(target, on: .act(at: now), actor: actor) {
        case .success(let output):
            targetOutput = output
        case .failure(let error):
            return .failure(error)
        }

        let stoppedOutputs = allTasks.compactMap { task -> AutodoTransitionOutput? in
            guard task.id != taskID,
                  task.lifecycle == .acting,
                  case .success(let output) = transition(task, on: .unAct(at: now), actor: actor)
            else {
                return nil
            }
            return output
        }
        return .success(stoppedOutputs + [targetOutput])
    }

    /// Wakes every `deferred` task whose `deferUntil` has passed. A task without `deferUntil` never expires here.
    static func sweepExpiredDefers(tasks: [WorkTask], at now: Date) -> [AutodoTransitionOutput] {
        tasks.compactMap { task -> AutodoTransitionOutput? in
            guard task.lifecycle == .deferred,
                  let deferUntil = task.deferUntil,
                  deferUntil <= now,
                  case .success(let output) = transition(task, on: .deferTimerExpired(at: now))
            else {
                return nil
            }
            return output
        }
    }

    // MARK: - Transition Table

    private static func transitionFromIdle(_ task: WorkTask, on event: AutodoEvent) -> TransitionResult {
        switch event {
        case .act(let now):
            return startActing(task, at: now)
        case .unAct, .unforget, .reopen, .deferTimerExpired:
            return unchanged(task)
        case .deferWork(let until, let now):
            return deferTask(task, until: until, at: now)
        case .forget(let now):
            return forgetTask(task, at: now)
        case .done(let now):
            return completeTask(task, at: now)
        case .acknowledgeAttention(let now):
            return clearAttention(task, at: now)
        case .remoteHumanActivity(let activity):
            return surgeOnHumanActivity(task, activity)
        case .remoteSelfActivity(let activity):
            return recordSelfActivity(task, activity)
        case .remoteStatusChange(let patch, let now):
            return closureFromPatch(task, patch, at: now)
                ?? applyStatusChange(task, patch, at: now, surgesOnRoleGrant: true)
        case .remoteClosed(let state, let now):
            return closeUpstream(task, state: state, at: now)
        case .remoteOutOfScope(let now):
            return leaveScope(task, at: now)
        }
    }

    private static func transitionFromActing(_ task: WorkTask, on event: AutodoEvent) -> TransitionResult {
        switch event {
        case .act, .unforget, .reopen, .deferTimerExpired:
            return unchanged(task)
        case .unAct(let now):
            return stopActing(task, at: now)
        case .deferWork(let until, let now):
            return deferTask(task, until: until, at: now)
        case .forget(let now):
            return forgetTask(task, at: now)
        case .done(let now):
            return completeTask(task, at: now)
        case .acknowledgeAttention(let now):
            return clearAttention(task, at: now)
        case .remoteHumanActivity(let activity):
            return attachInlineAttention(task, activity)
        case .remoteSelfActivity(let activity):
            return recordSelfActivity(task, activity)
        case .remoteStatusChange(let patch, let now):
            return closureFromPatch(task, patch, at: now)
                ?? applyStatusChange(task, patch, at: now, surgesOnRoleGrant: false)
        case .remoteClosed(let state, let now):
            return closeUpstream(task, state: state, at: now)
        case .remoteOutOfScope(let now):
            return leaveScope(task, at: now)
        }
    }

    private static func transitionFromDeferred(_ task: WorkTask, on event: AutodoEvent) -> TransitionResult {
        switch event {
        case .act(let now):
            return startActing(task, at: now)
        case .unAct, .deferWork, .unforget:
            return unchanged(task)
        case .forget(let now):
            return forgetTask(task, at: now)
        case .done(let now):
            return completeTask(task, at: now)
        case .reopen:
            return illegal(task, event)
        case .acknowledgeAttention(let now):
            return clearAttention(task, at: now)
        case .remoteHumanActivity(let activity):
            return wakeOnHumanActivity(task, activity)
        case .remoteSelfActivity(let activity):
            return recordQuietly(task, activity, isSelf: true)
        case .remoteStatusChange(let patch, let now):
            return closureFromPatch(task, patch, at: now)
                ?? wakeOnStatusChange(task, patch, at: now)
        case .remoteClosed(let state, let now):
            return closeUpstream(task, state: state, at: now)
        case .deferTimerExpired(let now):
            return expireDefer(task, at: now)
        case .remoteOutOfScope(let now):
            return leaveScope(task, at: now)
        }
    }

    private static func transitionFromForgotten(_ task: WorkTask, on event: AutodoEvent) -> TransitionResult {
        switch event {
        case .act, .deferWork, .done, .reopen:
            return illegal(task, event)
        case .unAct, .forget, .deferTimerExpired, .remoteOutOfScope:
            return unchanged(task)
        case .unforget(let now):
            return returnToStream(task, touch: "unforget", summary: "Restored", at: now)
        case .acknowledgeAttention(let now):
            return clearAttention(task, at: now)
        case .remoteHumanActivity(let activity):
            return recordQuietly(task, activity, isSelf: false)
        case .remoteSelfActivity(let activity):
            return recordQuietly(task, activity, isSelf: true)
        case .remoteStatusChange(let patch, _):
            return applyStatusQuietly(task, patch)
        case .remoteClosed(let state, let now):
            return closeQuietly(task, state: state, at: now)
        }
    }

    private static func transitionFromDone(_ task: WorkTask, on event: AutodoEvent) -> TransitionResult {
        switch event {
        case .act, .deferWork:
            return illegal(task, event)
        case .unAct, .unforget, .done, .deferTimerExpired, .remoteOutOfScope:
            return unchanged(task)
        case .forget(let now):
            return forgetTask(task, at: now)
        case .reopen(let now):
            return returnToStream(task, touch: "reopen", summary: "Reopened", at: now)
        case .acknowledgeAttention(let now):
            return clearAttention(task, at: now)
        case .remoteHumanActivity(let activity):
            return recordQuietly(task, activity, isSelf: false)
        case .remoteSelfActivity(let activity):
            return recordQuietly(task, activity, isSelf: true)
        case .remoteStatusChange(let patch, let now):
            return applyStatusToDone(task, patch, at: now)
        case .remoteClosed(let state, _):
            return updateClosedState(task, state: state)
        }
    }

    // MARK: - Transition Cells

    private static func unchanged(_ task: WorkTask) -> TransitionResult {
        TransitionDraft(task).result
    }

    private static func illegal(_ task: WorkTask, _ event: AutodoEvent) -> TransitionResult {
        .failure(.illegalTransition(from: task.lifecycle, event: "\(event)"))
    }

    /// `Idle` or `Deferred` to `Acting`. `act(on:allTasks:at:)` stops any other `acting` task.
    private static func startActing(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.replaceCurrentLine(
            with: AutodoLine(
                taskID: task.id,
                origin: task.currentLine == nil ? .reopened : .workReentry,
                createdAt: now,
                startAt: now,
                deepLinkURL: task.directCommentURL ?? task.url,
                summary: "Acting"
            ),
            at: now
        )
        draft.task.lifecycle = .acting
        draft.task.attention = nil
        draft.task.deferUntil = nil
        draft.task.rankTimestamp = now
        draft.recordTouch("act", summary: "Started acting", at: now)
        return draft.result
    }

    private static func stopActing(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.replaceCurrentLine(
            with: AutodoLine(
                taskID: task.id,
                origin: .workReentry,
                createdAt: now,
                deepLinkURL: task.directCommentURL ?? task.url,
                summary: "Stopped acting"
            ),
            at: now
        )
        draft.task.lifecycle = .idle
        draft.task.rankTimestamp = now
        draft.recordTouch("un_act", summary: "Stopped acting", at: now)
        return draft.result
    }

    /// `Idle` or `Acting` to `Deferred`. An `Acting` task seals its session and parks in a fresh line.
    private static func deferTask(_ task: WorkTask, until deferUntil: Date, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        if task.lifecycle == .acting {
            draft.replaceCurrentLine(
                with: AutodoLine(
                    taskID: task.id,
                    origin: .workReentry,
                    createdAt: now,
                    deepLinkURL: task.directCommentURL ?? task.url,
                    summary: "Deferred"
                ),
                at: now
            )
        }
        draft.task.lifecycle = .deferred
        draft.task.deferUntil = deferUntil
        draft.task.attention = nil
        draft.recordTouch("defer", summary: "Deferred item", at: now)
        return draft.result
    }

    private static func forgetTask(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.sealCurrentLine(at: now)
        draft.task.lifecycle = .forgotten
        draft.task.attention = nil
        draft.task.deferUntil = nil
        draft.recordTouch("forget", summary: "Forgot item", at: now)
        return draft.result
    }

    private static func completeTask(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.sealCurrentLine(at: now)
        draft.task.lifecycle = .done
        draft.task.attention = nil
        draft.task.deferUntil = nil
        if task.source == .local {
            draft.task.remoteState = .closed
        }
        draft.recordTouch("done", summary: "Marked item done", at: now)
        return draft.result
    }

    /// `Forgotten` or `Done` back to `Idle` at the top of the stream.
    private static func returnToStream(
        _ task: WorkTask,
        touch: String,
        summary: String,
        at now: Date
    ) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.replaceCurrentLine(
            with: AutodoLine(
                taskID: task.id,
                origin: .reopened,
                createdAt: now,
                deepLinkURL: task.directCommentURL ?? task.url,
                summary: summary
            ),
            at: now
        )
        draft.task.lifecycle = .idle
        draft.task.attention = nil
        draft.task.deferUntil = nil
        draft.task.rankTimestamp = now
        if task.source == .local {
            draft.task.remoteState = .open
        }
        draft.recordTouch(touch, summary: "\(summary) item", at: now)
        return draft.result
    }

    /// `Deferred` back to `Idle`. The line and the rank use the planned wake time, never a later clock read.
    private static func expireDefer(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        let dueAt = min(task.deferUntil ?? now, now)
        draft.replaceCurrentLine(
            with: AutodoLine(
                taskID: task.id,
                origin: .deferExpired,
                createdAt: dueAt,
                deepLinkURL: task.url,
                summary: "Deferral ended"
            ),
            at: dueAt
        )
        draft.task.lifecycle = .idle
        draft.task.deferUntil = nil
        draft.task.attention = nil
        draft.task.rankTimestamp = dueAt
        draft.record(
            "defer_expired",
            externalEventID: "\(task.id):defer_expired:\(Int(dueAt.timeIntervalSince1970))",
            actorKind: .system,
            deepLinkURL: task.url,
            summary: "Deferral ended",
            at: dueAt
        )
        return draft.result
    }

    private static func clearAttention(_ task: WorkTask, at now: Date) -> TransitionResult {
        guard task.attention != nil else {
            return unchanged(task)
        }
        var draft = TransitionDraft(task)
        draft.task.attention = nil
        draft.record(
            "acknowledge_attention",
            actorKind: .viewer,
            deepLinkURL: task.directCommentURL ?? task.url,
            summary: "Checked new activity",
            at: now
        )
        return draft.result
    }

    // MARK: - Remote Activity Cells

    /// `Idle`: a human comment on an open task starts a surge.
    private static func surgeOnHumanActivity(_ task: WorkTask, _ activity: RemoteActivity) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.recordActivity(activity, isSelf: false)
        if activity.actorKind == .human && task.remoteState == .open {
            draft.surge(for: activity)
        }
        return draft.result
    }

    /// `Deferred`: only a human comment on an open task wakes the task. Bot and system activity stays quiet.
    private static func wakeOnHumanActivity(_ task: WorkTask, _ activity: RemoteActivity) -> TransitionResult {
        guard activity.actorKind == .human, task.remoteState == .open else {
            return recordQuietly(task, activity, isSelf: false)
        }
        var draft = TransitionDraft(task)
        draft.recordActivity(activity, isSelf: false)
        draft.task.lifecycle = .idle
        draft.task.deferUntil = nil
        draft.surge(for: activity)
        return draft.result
    }

    /// `Acting`: a human comment shows on the hero card. The running line and its start time stay as they are.
    private static func attachInlineAttention(_ task: WorkTask, _ activity: RemoteActivity) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.recordActivity(activity, isSelf: false)
        if activity.actorKind == .human {
            draft.task.attention = attentionSignal(for: activity)
        }
        return draft.result
    }

    /// `Idle` or `Acting`: the viewer's own activity clears older attention and lifts the task in the rank.
    private static func recordSelfActivity(_ task: WorkTask, _ activity: RemoteActivity) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.recordActivity(activity, isSelf: true)
        if let existingAttention = task.attention, activity.occurredAt >= existingAttention.occurredAt {
            draft.task.attention = nil
        }
        draft.task.rankTimestamp = max(task.rankTimestamp, activity.occurredAt)
        return draft.result
    }

    /// `Deferred`, `Forgotten`, and `Done`: keep the history and the dedup record. Show nothing.
    private static func recordQuietly(_ task: WorkTask, _ activity: RemoteActivity, isSelf: Bool) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.recordActivity(activity, isSelf: isSelf)
        return draft.result
    }

    // MARK: - Remote Status and Closure Cells

    /// A status patch that closes an open task is a remote closure in every open state.
    private static func closureFromPatch(
        _ task: WorkTask,
        _ patch: SourceStatusPatch,
        at now: Date
    ) -> TransitionResult? {
        guard task.remoteState == .open, let state = patch.remoteState, state != .open else {
            return nil
        }
        var patched = task
        patched.apply(patch)
        return closeUpstream(patched, state: state, at: now)
    }

    /// `Idle` or `Acting`: update metadata in place. Only `Idle` surges when someone assigns the user or requests a review.
    private static func applyStatusChange(
        _ task: WorkTask,
        _ patch: SourceStatusPatch,
        at now: Date,
        surgesOnRoleGrant: Bool
    ) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.apply(patch)
        if surgesOnRoleGrant && task.remoteState == .open && grantsAttentionRole(patch, over: task) {
            draft.surge(forStatus: patch, at: now)
        }
        return draft.result
    }

    /// `Deferred`: any status change wakes the task into a surge.
    private static func wakeOnStatusChange(
        _ task: WorkTask,
        _ patch: SourceStatusPatch,
        at now: Date
    ) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.apply(patch)
        draft.task.lifecycle = .idle
        draft.task.deferUntil = nil
        draft.surge(forStatus: patch, at: now)
        return draft.result
    }

    /// `Forgotten`: store the new status, including a remote reopen. The task stays forgotten.
    private static func applyStatusQuietly(_ task: WorkTask, _ patch: SourceStatusPatch) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.apply(patch)
        return draft.result
    }

    /// `Done`: update metadata. A remote reopen returns the task to `Idle`.
    private static func applyStatusToDone(
        _ task: WorkTask,
        _ patch: SourceStatusPatch,
        at now: Date
    ) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.apply(patch)
        if task.remoteState != .open && patch.remoteState == .open {
            draft.replaceCurrentLine(
                with: AutodoLine(
                    taskID: task.id,
                    origin: .reopened,
                    createdAt: now,
                    deepLinkURL: task.url,
                    summary: "Reopened remotely"
                ),
                at: now
            )
            draft.task.lifecycle = .idle
            draft.task.rankTimestamp = max(task.rankTimestamp, now)
            draft.record(
                "remote_reopened",
                externalEventID: "\(task.id):reopened:\(Int(now.timeIntervalSince1970))",
                actorKind: .system,
                deepLinkURL: task.url,
                summary: "Reopened remotely",
                at: now
            )
        }
        return draft.result
    }

    /// `Idle`, `Acting`, or `Deferred` to `Done` because the source closed or merged the item.
    private static func closeUpstream(_ task: WorkTask, state: WorkItemState, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.sealCurrentLine(at: now)
        draft.task.lifecycle = .done
        draft.task.remoteState = state
        draft.task.attention = nil
        draft.task.deferUntil = nil
        draft.recordClosure(state: state, at: now)
        return draft.result
    }

    /// `Idle`, `Acting`, or `Deferred` to `Done` because the item left the assigned or review scope.
    /// The source does not say that the item closed, so `remoteState` stays as it is.
    private static func leaveScope(_ task: WorkTask, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.sealCurrentLine(at: now)
        draft.task.lifecycle = .done
        draft.task.attention = nil
        draft.task.deferUntil = nil
        draft.record(
            "remote_out_of_scope",
            externalEventID: "\(task.id):out_of_scope:\(Int(now.timeIntervalSince1970))",
            actorKind: .system,
            deepLinkURL: task.url,
            summary: "Removed from assigned or review scope",
            at: now
        )
        return draft.result
    }

    /// `Forgotten`: store the closure and keep the dedup record. The archive stays as it is.
    private static func closeQuietly(_ task: WorkTask, state: WorkItemState, at now: Date) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.remoteState = state
        draft.recordClosure(state: state, at: now)
        return draft.result
    }

    private static func updateClosedState(_ task: WorkTask, state: WorkItemState) -> TransitionResult {
        var draft = TransitionDraft(task)
        draft.task.remoteState = state
        draft.task.attention = nil
        return draft.result
    }

    private static func grantsAttentionRole(_ patch: SourceStatusPatch, over task: WorkTask) -> Bool {
        guard let roles = patch.roles else {
            return false
        }
        return !Set(roles).subtracting(task.roles).isDisjoint(with: [.assigned, .reviewer])
    }

    // MARK: - Idempotent Remote Reconciliation

    static func reconcile(
        existing: WorkTask,
        knownExternalEventIDs: Set<String>,
        remote: RemoteWorkItem,
        rolesAreComplete: Bool = true,
        at now: Date
    ) -> AutodoTransitionOutput {
        var working = existing
        working.title = remote.title
        working.url = remote.url
        working.repository = remote.repository
        working.organization = remote.organization
        working.project = remote.project
        working.repositoryOwnerKind = remote.repositoryOwnerKind
        // The source queries page their results, so a role difference alone is not a status change.
        // Adapters report real status changes as `statusChanged` signals.
        working.roles = rolesAreComplete
            ? remote.roles
            : existing.roles + remote.roles.filter { !existing.roles.contains($0) }
        // Compare with the stored status before the overwrite. A draft flip or a new vote wakes a `Deferred` task.
        let reviewStatusPatch = reviewStatusChange(from: existing.reviewStatus, to: remote.reviewStatus)
        working.reviewStatus = remote.reviewStatus
        working.labels = remote.labels
        working.people = Array(Set(existing.people + remote.people)).sorted()
        working.issueType = remote.issueType
        working.parent = remote.parent
        working.headerFingerprint = remote.headerFingerprint
        // Keep remoteUpdatedAt strictly derived from server timestamps (never local client clock)
        if remote.remoteUpdatedAt > working.remoteUpdatedAt {
            working.remoteUpdatedAt = remote.remoteUpdatedAt
        }
        // DP3 watermark advances ONLY when Phase 2 actually hydrated this task
        if remote.wasHydrated {
            if let prior = working.hydratedRemoteUpdatedAt {
                working.hydratedRemoteUpdatedAt = max(prior, remote.remoteUpdatedAt)
            } else {
                working.hydratedRemoteUpdatedAt = remote.remoteUpdatedAt
            }
        }
        // The first hydration of an item from a first baseline stores its old activity without a surge.
        let isBaselineHydration = existing.needsBaselineHydration && remote.wasHydrated
        let baselineCutoff = existing.baselineActivityCutoffAt ?? existing.remoteUpdatedAt
        if isBaselineHydration {
            working.needsBaselineHydration = false
        }

        var events: [AutodoEvent] = []
        if let stateEvent = remoteStateEvent(
            from: existing.remoteState,
            to: remote.remoteState,
            at: remote.remoteUpdatedAt
        ) {
            events.append(stateEvent)
        }

        let unseenActivities = remote.activities
            .filter { !knownExternalEventIDs.contains($0.externalEventID) }
            .sorted { lhs, rhs in
                if lhs.occurredAt != rhs.occurredAt {
                    return lhs.occurredAt < rhs.occurredAt
                }
                return lhs.externalEventID < rhs.externalEventID
            }

        for activity in unseenActivities {
            if isBaselineHydration && activity.occurredAt <= baselineCutoff {
                continue
            }
            if activity.actorKind == .viewer {
                events.append(.remoteSelfActivity(activity))
            } else {
                events.append(.remoteHumanActivity(activity))
            }
        }
        if let reviewStatusPatch {
            events.append(.remoteStatusChange(reviewStatusPatch, at: now))
        }

        if let latest = latestMeaningfulActivity(in: remote.activities) {
            working.latestActivity = newerActivity(existing: working.latestActivity, incoming: latest)
        }
        for activity in remote.activities {
            if activity.actorKind == .viewer {
                working.lastMyActivityAt = maxDate(working.lastMyActivityAt, activity.occurredAt)
            } else if activity.actorKind == .human {
                if working.lastOtherActivityAt == nil || activity.occurredAt >= working.lastOtherActivityAt! {
                    working.lastOtherActivityAt = activity.occurredAt
                    if !activity.actorLogin.isEmpty {
                        working.lastOtherActorLogin = activity.actorLogin
                    }
                }
            }
        }
        if remote.roles.contains(.authored) {
            working.lastMyActivityAt = maxDate(working.lastMyActivityAt, remote.createdAt)
        } else if working.lastOtherActivityAt == nil {
            working.lastOtherActivityAt = remote.remoteUpdatedAt
        }

        var draft = TransitionDraft(working)
        for event in events {
            if case .success(let output) = transition(draft.task, on: event) {
                draft.absorb(output)
            }
        }
        if isBaselineHydration {
            for activity in unseenActivities where activity.occurredAt <= baselineCutoff {
                draft.recordHistoricalActivity(activity)
            }
        }
        return draft.output
    }

    /// A draft flip or a changed vote of the user is a real status change. The patch carries the new review status.
    private static func reviewStatusChange(from old: ReviewerStatus?, to new: ReviewerStatus?) -> SourceStatusPatch? {
        guard let old, let new else {
            return nil
        }
        if old.isDraft != new.isDraft {
            return SourceStatusPatch(reviewStatus: new, summary: new.isDraft ? "Changed to draft" : "Ready for review")
        }
        if old.userVote != new.userVote {
            return SourceStatusPatch(reviewStatus: new, summary: "Vote changed: \(new.voteLabel ?? "Needs vote")")
        }
        return nil
    }

    // MARK: - Source Signal Bridge

    /// Maps one `SourceSignal` from any `WorkSourceAdapter` or the event API onto the transition table.
    /// Returns `nil` when the signal changes nothing that the store must keep.
    static func ingestSignal(
        _ signal: SourceSignal,
        existing: WorkTask?,
        knownExternalEventIDs: Set<String>,
        isInitialBaseline: Bool,
        at now: Date
    ) -> AutodoTransitionOutput? {
        switch signal {
        case .upsertItem(let item):
            guard let existing else {
                return seedNormalizedTask(from: item, isInitialBaseline: isInitialBaseline, at: now)
            }
            guard existing.id == item.canonicalID else {
                return nil
            }
            return upsertExisting(existing, from: item)

        case .humanActivity(let taskID, let sourceID, let rawActivity):
            let activity = rawActivity.scoped(to: sourceID)
            guard let existing,
                  existing.id == taskID,
                  !knownExternalEventIDs.contains(activity.externalEventID)
            else {
                return nil
            }
            let isHistorical = existing.baselineActivityCutoffAt.map { activity.occurredAt <= $0 }
                ?? (isInitialBaseline && activity.occurredAt <= existing.remoteUpdatedAt)
            if isHistorical {
                let quiet = recordQuietly(existing, activity, isSelf: activity.actorKind == .viewer)
                return keepingChanges(of: quiet, from: existing)
            }
            return keepingChanges(of: transition(existing, on: .remoteHumanActivity(activity)), from: existing)

        case .statusChanged(let taskID, let patch, let occurredAt):
            guard let existing, existing.id == taskID else {
                return nil
            }
            let isHistorical = existing.baselineActivityCutoffAt.map { occurredAt <= $0 }
                ?? (isInitialBaseline && occurredAt <= existing.remoteUpdatedAt)
            if isHistorical && (patch.remoteState == nil || patch.remoteState == existing.remoteState) {
                return keepingChanges(of: applyStatusQuietly(existing, patch), from: existing)
            }
            return keepingChanges(
                of: transition(existing, on: .remoteStatusChange(patch, at: occurredAt)),
                from: existing
            )

        case .closedUpstream(let taskID, let state, let occurredAt):
            guard let existing, existing.id == taskID, state != .open else {
                return nil
            }
            return keepingChanges(
                of: transition(existing, on: .remoteClosed(state: state, at: occurredAt)),
                from: existing
            )
        }
    }

    /// Adapter items arrive as `external` tasks. Built-in sources keep their own sync path.
    private static func seedNormalizedTask(
        from item: NormalizedWorkItem,
        isInitialBaseline: Bool,
        at now: Date
    ) -> AutodoTransitionOutput {
        let isOpen = item.remoteState == .open
        let initialLine: AutodoLine? = isOpen
            ? AutodoLine(
                taskID: item.canonicalID,
                origin: .created,
                createdAt: item.remoteUpdatedAt,
                deepLinkURL: item.url
            )
            : nil

        // A first baseline stays calm, like `seedRemoteTask`.
        var initialAttention: AttentionSignal?
        if !isInitialBaseline, isOpen, item.roles.contains(.reviewer), let url = item.url {
            initialAttention = AttentionSignal(
                externalEventID: "\(item.canonicalID):review_requested",
                kind: .reviewRequested,
                actorLogin: item.organization ?? "",
                preview: "Flagged for your review",
                deepLinkURL: url,
                occurredAt: item.remoteUpdatedAt
            )
        }

        let task = WorkTask(
            id: item.canonicalID,
            source: .external,
            sourceID: item.sourceID,
            kind: item.kind,
            remoteState: item.remoteState,
            number: item.number,
            title: item.title,
            url: item.url,
            repository: item.repositoryKey,
            organization: item.organization,
            project: nil,
            repositoryOwnerKind: .unknown,
            roles: item.roles,
            reviewStatus: nil,
            labels: item.labels,
            people: item.people,
            issueType: nil,
            parent: item.parent,
            lifecycle: isOpen ? .idle : .done,
            currentLine: initialLine,
            totalWorkSeconds: 0,
            sessionCount: 0,
            attention: initialAttention,
            latestActivity: nil,
            remoteUpdatedAt: item.remoteUpdatedAt,
            hydratedRemoteUpdatedAt: item.wasHydrated ? item.remoteUpdatedAt : nil,
            createdAt: item.createdAt,
            rankTimestamp: initialAttention?.occurredAt ?? initialLine?.createdAt ?? item.remoteUpdatedAt,
            headerFingerprint: nil,
            lastMyActivityAt: item.roles.contains(.authored) ? item.createdAt : nil,
            lastOtherActivityAt: item.roles.contains(.authored) ? nil : item.remoteUpdatedAt,
            lastOtherActorLogin: nil,
            baselineActivityCutoffAt: isInitialBaseline ? item.remoteUpdatedAt : nil
        )

        var draft = TransitionDraft(task)
        if let initialLine {
            draft.adoptNewLine(initialLine)
        }
        draft.record(
            "ingested",
            externalEventID: "\(item.canonicalID):seed",
            actorKind: .system,
            deepLinkURL: item.url,
            summary: "Synced from \(item.sourceID)",
            at: now
        )
        return draft.output
    }

    /// Updates metadata without touching local state. Only a change of the remote state moves the lifecycle.
    private static func upsertExisting(_ existing: WorkTask, from item: NormalizedWorkItem) -> AutodoTransitionOutput? {
        var working = existing
        working.title = item.title
        working.url = item.url ?? existing.url
        working.repository = item.repositoryKey ?? existing.repository
        working.organization = item.organization ?? existing.organization
        working.roles = item.roles
        working.labels = item.labels
        working.people = item.people
        working.parent = item.parent
        if item.remoteUpdatedAt > working.remoteUpdatedAt {
            working.remoteUpdatedAt = item.remoteUpdatedAt
        }
        if item.wasHydrated {
            working.hydratedRemoteUpdatedAt = max(working.hydratedRemoteUpdatedAt ?? item.remoteUpdatedAt, item.remoteUpdatedAt)
        }

        var draft = TransitionDraft(working)
        if let event = remoteStateEvent(from: existing.remoteState, to: item.remoteState, at: item.remoteUpdatedAt),
           case .success(let output) = transition(draft.task, on: event) {
            draft.absorb(output)
        }
        return keepingChanges(of: draft.result, from: existing)
    }

    // MARK: - Helpers

    /// A remote state change is a closure, or a reopen that arrives as a status change.
    private static func remoteStateEvent(
        from current: WorkItemState,
        to incoming: WorkItemState,
        at occurredAt: Date
    ) -> AutodoEvent? {
        if current == .open && incoming != .open {
            return .remoteClosed(state: incoming, at: occurredAt)
        }
        if current != .open && incoming == .open {
            return .remoteStatusChange(
                SourceStatusPatch(remoteState: .open, summary: "Reopened remotely"),
                at: occurredAt
            )
        }
        return nil
    }

    private static func keepingChanges(of result: TransitionResult, from task: WorkTask) -> AutodoTransitionOutput? {
        guard case .success(let output) = result else {
            return nil
        }
        let isUnchanged = output.task == task
            && output.sealedLines.isEmpty
            && output.createdLines.isEmpty
            && output.graphEvents.isEmpty
        return isUnchanged ? nil : output
    }

    fileprivate static func attentionKind(for activity: RemoteActivity) -> AttentionKind {
        switch activity.kind {
        case .review:
            return .changesRequested
        case .comment, .reviewComment:
            return .newComment
        }
    }

    fileprivate static func attentionSignal(for activity: RemoteActivity) -> AttentionSignal {
        AttentionSignal(
            externalEventID: activity.externalEventID,
            kind: attentionKind(for: activity),
            actorLogin: activity.actorLogin,
            preview: activity.preview,
            deepLinkURL: activity.deepLinkURL,
            occurredAt: activity.occurredAt
        )
    }

    private static func latestMeaningfulActivity(in activities: [RemoteActivity]) -> RemoteActivity? {
        activities
            .filter { $0.actorKind == .human || $0.actorKind == .viewer }
            .max { $0.occurredAt < $1.occurredAt }
    }

    fileprivate static func newerActivity(existing: RemoteActivity?, incoming: RemoteActivity) -> RemoteActivity {
        guard let existing else { return incoming }
        return incoming.occurredAt >= existing.occurredAt ? incoming : existing
    }
}

// MARK: - Transition Accumulator

private typealias TransitionResult = Result<AutodoTransitionOutput, AutodoTransitionError>

/// Collects the changes of one transition so that each cell states only what is special about it.
private struct TransitionDraft {
    var task: WorkTask
    private(set) var sealedLines: [AutodoLine] = []
    private(set) var createdLines: [AutodoLine] = []
    private(set) var supersededEdges: [SupersededEdge] = []
    private(set) var graphEvents: [AutodoGraphEventRecord] = []

    init(_ task: WorkTask) {
        self.task = task
    }

    var output: AutodoTransitionOutput {
        AutodoTransitionOutput(
            task: task,
            sealedLines: sealedLines,
            createdLines: createdLines,
            supersededEdges: supersededEdges,
            graphEvents: graphEvents
        )
    }

    var result: TransitionResult {
        .success(output)
    }

    mutating func absorb(_ output: AutodoTransitionOutput) {
        task = output.task
        sealedLines += output.sealedLines
        createdLines += output.createdLines
        supersededEdges += output.supersededEdges
        graphEvents += output.graphEvents
    }

    /// Ends the current line. A running session line adds its length to the task totals.
    @discardableResult
    mutating func sealCurrentLine(at now: Date) -> AutodoLine? {
        guard var line = task.currentLine else {
            return nil
        }
        if let startAt = line.startAt, line.endAt == nil {
            let elapsed = max(0, now.timeIntervalSince(startAt))
            line.endAt = now
            line.durationSeconds = elapsed
            task.totalWorkSeconds += elapsed
            task.sessionCount += 1
        }
        line.passedOn = true
        sealedLines.append(line)
        task.currentLine = nil
        return line
    }

    /// Ends the current line and starts `line` in its place. The new line supersedes the old one in the graph.
    mutating func replaceCurrentLine(with line: AutodoLine, at now: Date) {
        let sealed = sealCurrentLine(at: now)
        adoptNewLine(line)
        if let sealed {
            supersededEdges.append(SupersededEdge(fromLineID: line.id, toLineID: sealed.id))
        }
    }

    mutating func adoptNewLine(_ line: AutodoLine) {
        createdLines.append(line)
        task.currentLine = line
    }

    mutating func record(
        _ eventType: String,
        externalEventID: String? = nil,
        actorLogin: String? = nil,
        actorKind: ActorKind,
        deepLinkURL: URL?,
        summary: String,
        at occurredAt: Date
    ) {
        graphEvents.append(AutodoGraphEventRecord(
            taskID: task.id,
            provider: task.source,
            externalEventID: externalEventID,
            eventType: eventType,
            actorLogin: actorLogin,
            actorKind: actorKind,
            deepLinkURL: deepLinkURL,
            summary: summary,
            occurredAt: occurredAt
        ))
    }

    /// Records one explicit user choice for the daily interaction count.
    mutating func recordTouch(_ kind: String, summary: String, at now: Date) {
        record(
            AutodoGraphEventRecord.touchEventPrefix + kind,
            actorKind: .viewer,
            deepLinkURL: task.url,
            summary: summary,
            at: now
        )
    }

    mutating func recordActivity(_ activity: RemoteActivity, isSelf: Bool) {
        task.latestActivity = AutodoStateMachine.newerActivity(existing: task.latestActivity, incoming: activity)
        record(
            isSelf ? "self_activity" : "incoming_comment",
            externalEventID: activity.externalEventID,
            actorLogin: activity.actorLogin,
            actorKind: isSelf ? .viewer : activity.actorKind,
            deepLinkURL: activity.deepLinkURL,
            summary: activity.preview,
            at: activity.occurredAt
        )
    }

    /// Stores an old activity for deduplication. The task, its lines, and its attention stay as they are.
    mutating func recordHistoricalActivity(_ activity: RemoteActivity) {
        record(
            activity.actorKind == .viewer ? "self_activity" : "incoming_comment",
            externalEventID: activity.externalEventID,
            actorLogin: activity.actorLogin,
            actorKind: activity.actorKind,
            deepLinkURL: activity.deepLinkURL,
            summary: activity.preview,
            at: activity.occurredAt
        )
    }

    mutating func recordClosure(state: WorkItemState, at now: Date) {
        record(
            "remote_closed",
            externalEventID: "\(task.id):closed:\(Int(now.timeIntervalSince1970))",
            actorKind: .system,
            deepLinkURL: task.url,
            summary: state == .merged ? "Merged remotely" : "Closed remotely",
            at: now
        )
    }

    /// Starts an `externalSurge` line, raises attention when a link exists, and lifts the task in the rank.
    mutating func raiseSurge(
        eventID: String,
        kind: AttentionKind,
        actorLogin: String,
        preview: String,
        deepLinkURL: URL?,
        summary: String,
        at occurredAt: Date
    ) {
        replaceCurrentLine(
            with: AutodoLine(
                taskID: task.id,
                origin: .externalSurge,
                createdAt: occurredAt,
                deepLinkURL: deepLinkURL,
                summary: summary,
                triggerEventID: eventID
            ),
            at: occurredAt
        )
        if let deepLinkURL {
            task.attention = AttentionSignal(
                externalEventID: eventID,
                kind: kind,
                actorLogin: actorLogin,
                preview: preview,
                deepLinkURL: deepLinkURL,
                occurredAt: occurredAt
            )
        }
        task.rankTimestamp = max(task.rankTimestamp, occurredAt)
    }

    mutating func surge(for activity: RemoteActivity) {
        raiseSurge(
            eventID: activity.externalEventID,
            kind: AutodoStateMachine.attentionKind(for: activity),
            actorLogin: activity.actorLogin,
            preview: activity.preview,
            deepLinkURL: activity.deepLinkURL,
            summary: "@\(activity.actorLogin): \(activity.preview)",
            at: activity.occurredAt
        )
    }

    mutating func surge(forStatus patch: SourceStatusPatch, at now: Date) {
        let eventID = "\(task.id):status:\(Int(now.timeIntervalSince1970))"
        let summary = patch.summary.isEmpty ? "Status changed" : patch.summary
        raiseSurge(
            eventID: eventID,
            kind: .reviewRequested,
            actorLogin: "",
            preview: summary,
            deepLinkURL: task.url ?? task.latestActivity?.deepLinkURL,
            summary: summary,
            at: now
        )
        record(
            "status_changed",
            externalEventID: eventID,
            actorKind: .system,
            deepLinkURL: task.url,
            summary: summary,
            at: now
        )
    }
}

private extension RemoteActivity {
    /// Prefixes the event ID with the producer, so two producers never share an ID.
    func scoped(to sourceID: String) -> RemoteActivity {
        RemoteActivity(
            externalEventID: SourceSignal.scopedEventID(sourceID: sourceID, rawEventID: externalEventID),
            kind: kind,
            actorLogin: actorLogin,
            actorKind: actorKind,
            occurredAt: occurredAt,
            deepLinkURL: deepLinkURL,
            preview: preview
        )
    }
}

private extension WorkTask {
    /// Applies the fields that a source reports. A `nil` field in the patch keeps the stored value.
    mutating func apply(_ patch: SourceStatusPatch) {
        if let remoteState = patch.remoteState {
            self.remoteState = remoteState
        }
        if let roles = patch.roles {
            self.roles = roles
        }
        if let reviewStatus = patch.reviewStatus {
            self.reviewStatus = reviewStatus
        }
        if let labels = patch.labels {
            self.labels = labels
        }
    }
}
