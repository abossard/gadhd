import Foundation

enum ActiveFilterDimension: Hashable, Sendable {
    case source
    case kind
    case role
    case state
    case organization
    case repository
    case issueType
    case label(String)

    func applyingClear(to filters: AssignedItemFilters) -> AssignedItemFilters {
        var next = filters
        switch self {
        case .source:
            next.source = .all
        case .kind:
            next.kind = .all
        case .role:
            next.role = .all
        case .state:
            next.state = .open
        case .organization:
            next.organization = nil
        case .repository:
            next.repository = nil
        case .issueType:
            next.issueType = nil
        case .label(let name):
            next.labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        return next
    }
}

struct ActiveFilterToken: Identifiable, Hashable, Sendable {
    let dimension: ActiveFilterDimension
    let prefix: String
    let value: String

    var id: String {
        switch dimension {
        case .source: return "source:\(value)"
        case .kind: return "kind:\(value)"
        case .role: return "role:\(value)"
        case .state: return "state:\(value)"
        case .organization: return "org:\(value)"
        case .repository: return "repo:\(value)"
        case .issueType: return "type:\(value)"
        case .label(let name): return "label:\(name.lowercased())"
        }
    }

    var accessibilityRemoveLabel: String {
        switch dimension {
        case .source: return "Remove source filter \(value)"
        case .kind: return "Remove item filter \(value)"
        case .role: return "Remove role filter \(value)"
        case .state: return "Remove state filter \(value)"
        case .organization: return "Remove organization filter \(value)"
        case .repository: return "Remove repository filter \(value)"
        case .issueType: return "Remove issue type filter \(value)"
        case .label(let name): return "Remove label filter \(GitHubTextFormatting.displayLabel(name))"
        }
    }

    static func tokens(for filters: AssignedItemFilters) -> [ActiveFilterToken] {
        var result: [ActiveFilterToken] = []
        if filters.source != .all {
            result.append(ActiveFilterToken(dimension: .source, prefix: "Source", value: filters.source.accessibilityTitle))
        }
        if filters.kind != .all {
            result.append(ActiveFilterToken(dimension: .kind, prefix: "Show", value: filters.kind.accessibilityTitle))
        }
        if filters.role != .all {
            result.append(ActiveFilterToken(dimension: .role, prefix: "Role", value: filters.role.title))
        }
        if filters.state != .open {
            result.append(ActiveFilterToken(dimension: .state, prefix: "State", value: filters.state.title))
        }
        if let organization = filters.organization {
            result.append(ActiveFilterToken(dimension: .organization, prefix: "Org", value: organization))
        }
        if let repository = filters.repository {
            result.append(
                ActiveFilterToken(
                    dimension: .repository,
                    prefix: "Repo",
                    value: GitHubTextFormatting.shortRepository(repository, scopedOrganization: filters.organization)
                )
            )
        }
        if let issueType = filters.issueType {
            result.append(
                ActiveFilterToken(
                    dimension: .issueType,
                    prefix: "Type",
                    value: GitHubTextFormatting.displayLabel(issueType)
                )
            )
        }
        for label in filters.labels {
            result.append(
                ActiveFilterToken(
                    dimension: .label(label),
                    prefix: "Label",
                    value: GitHubTextFormatting.displayLabel(label)
                )
            )
        }
        return result
    }
}

enum SelectionMoveDirection: Sendable {
    case previous
    case next
}

struct QueueSearchMatch: Identifiable, Equatable, Sendable {
    let matchedTaskID: String
    let leadID: String
    let task: WorkTask

    var id: String { leadID }
    var itemID: String { leadID }
    var displayedTaskID: String { leadID }
}

/// Pure presentation buffer owned by `GADHDAppModel` (DP8).
/// Uses explicit `PresentationUpdateCause` rather than fragile view-layer heuristics, and partitions
/// lanes strictly through `AutodoStateMachine.lane(for:isPinned:)` (single source of truth).
struct QueuePresentation: Equatable, Sendable {
    private(set) var displayedItems: [WorkTask]
    private(set) var pendingItems: [WorkTask]?
    private(set) var pendingUpdateCount: Int
    private(set) var allItems: [WorkTask]
    private var pendingAllItems: [WorkTask]?

    init(items: [WorkTask] = []) {
        self.allItems = items
        self.displayedItems = Self.presentedItems(from: items)
        self.pendingItems = nil
        self.pendingUpdateCount = 0
        self.pendingAllItems = nil
    }

    var hasPendingUpdates: Bool {
        pendingItems != nil && pendingUpdateCount > 0
    }

    mutating func reconcile(
        incoming: [WorkTask],
        allItems: [WorkTask]? = nil,
        cause: PresentationUpdateCause
    ) {
        let sourceItems = allItems ?? incoming
        let sourceForest = MergeForest(tasks: sourceItems)
        var seenRootIDs = Set<String>()
        let visibleRootIDs = incoming
            .map { sourceForest.root(of: $0.id) }
            .filter { seenRootIDs.insert($0).inserted }
        let nextDisplayedItems = Self.presentedItems(
            from: sourceItems,
            orderedRootIDs: visibleRootIDs
        )

        switch cause {
        case .localAction, .filterOrSourceChange, .userRefresh:
            self.allItems = sourceItems
            displayedItems = nextDisplayedItems
            pendingItems = nil
            pendingUpdateCount = 0
            pendingAllItems = nil
            return
        case .backgroundSync:
            if displayedItems.isEmpty {
                self.allItems = sourceItems
                displayedItems = nextDisplayedItems
                pendingItems = nil
                pendingUpdateCount = 0
                pendingAllItems = nil
                return
            }
            if sourceItems == self.allItems && nextDisplayedItems == displayedItems {
                pendingItems = nil
                pendingUpdateCount = 0
                pendingAllItems = nil
                return
            }
            // Immediate surface ONLY when a brand-new unacknowledged surge arrived during background sync
            let oldSurgeIDs = Set(displayedItems.compactMap { $0.attention?.externalEventID })
            let newSurgeIDs = Set(nextDisplayedItems.compactMap { $0.attention?.externalEventID })
            if !newSurgeIDs.subtracting(oldSurgeIDs).isEmpty {
                self.allItems = sourceItems
                displayedItems = nextDisplayedItems
                pendingItems = nil
                pendingUpdateCount = 0
                pendingAllItems = nil
                return
            }
            let delta = Self.changedItemCount(from: self.allItems, to: sourceItems)
            if delta == 0 {
                pendingItems = nil
                pendingUpdateCount = 0
                pendingAllItems = nil
                return
            }
            pendingItems = nextDisplayedItems
            pendingAllItems = sourceItems
            pendingUpdateCount = delta
        }
    }

    mutating func applyPendingUpdates() {
        guard let pendingItems else { return }
        displayedItems = pendingItems
        self.pendingItems = nil
        pendingUpdateCount = 0
        if let pendingAllItems {
            allItems = pendingAllItems
        }
        self.pendingAllItems = nil
    }

    func memberItems(of taskID: String) -> [WorkTask] {
        let forest = MergeForest(tasks: allItems)
        let tasksByID = Dictionary(allItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return forest.members(of: taskID).compactMap { tasksByID[$0] }
    }

    func directMemberItems(of taskID: String) -> [WorkTask] {
        let forest = MergeForest(tasks: allItems)
        let tasksByID = Dictionary(allItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return forest.directMembers(of: taskID).compactMap { tasksByID[$0] }
    }

    func searchMatches(query: String) -> [QueueSearchMatch] {
        Self.searchMatches(in: allItems, query: query)
    }

    func actingItems(pinnedIDs: Set<String> = []) -> [WorkTask] {
        displayedItems.filter { AutodoStateMachine.lane(for: $0, isPinned: pinnedIDs.contains($0.id)) == .acting }
    }

    func surgedItems(pinnedIDs: Set<String> = []) -> [WorkTask] {
        displayedItems.filter { AutodoStateMachine.lane(for: $0, isPinned: pinnedIDs.contains($0.id)) == .surged }
    }

    func focusItems(pinnedIDs: [String]) -> [WorkTask] {
        guard !pinnedIDs.isEmpty else { return [] }
        let pinnedSet = Set(pinnedIDs)
        let eligibleByID = Dictionary(
            uniqueKeysWithValues: displayedItems
                .filter { AutodoStateMachine.lane(for: $0, isPinned: pinnedSet.contains($0.id)) == .focus }
                .map { ($0.id, $0) }
        )
        return pinnedIDs.compactMap { eligibleByID[$0] }
    }

    /// The main stream shows open and done items only. Deferred and forgotten items live in their own views.
    func streamItems(pinnedIDs: [String]) -> [WorkTask] {
        let pinnedSet = Set(pinnedIDs)
        return displayedItems.filter { task in
            let lane = AutodoStateMachine.lane(for: task, isPinned: pinnedSet.contains(task.id))
            return lane == .stream || lane == .done
        }
    }

    func orderedVisibleItems(pinnedIDs: [String], focusOnly: Bool) -> [WorkTask] {
        let pinnedSet = Set(pinnedIDs)
        let activeItem = Array(actingItems(pinnedIDs: pinnedSet).prefix(1))
        let top = activeItem + surgedItems(pinnedIDs: pinnedSet) + focusItems(pinnedIDs: pinnedIDs)
        if focusOnly {
            return top
        }
        return top + streamItems(pinnedIDs: pinnedIDs)
    }

    func nextSelection(
        from currentID: String?,
        in items: [WorkTask],
        direction: SelectionMoveDirection
    ) -> String? {
        guard !items.isEmpty else { return nil }
        guard let currentID,
              let index = items.firstIndex(where: { $0.id == currentID })
        else {
            return direction == .next ? items.first?.id : items.last?.id
        }

        switch direction {
        case .next:
            return items[min(index + 1, items.count - 1)].id
        case .previous:
            return items[max(index - 1, 0)].id
        }
    }

    static func scopedLabels(
        allItems: [WorkTask],
        filters: AssignedItemFilters
    ) -> [String] {
        let scopedItems = allItems.filter { item in
            if let organization = filters.organization,
               item.organization?.caseInsensitiveCompare(organization) != .orderedSame {
                return false
            }
            if let repository = filters.repository,
               item.repository?.caseInsensitiveCompare(repository) != .orderedSame {
                return false
            }
            return true
        }

        var labelsByLowercase: [String: String] = [:]
        for label in scopedItems.flatMap(\.labels) {
            let key = label.lowercased()
            if labelsByLowercase[key] == nil {
                labelsByLowercase[key] = label
            }
        }
        for selected in filters.labels {
            let key = selected.lowercased()
            if labelsByLowercase[key] == nil {
                labelsByLowercase[key] = selected
            }
        }

        return labelsByLowercase.values.sorted {
            GitHubTextFormatting.displayLabel($0)
                .localizedCaseInsensitiveCompare(GitHubTextFormatting.displayLabel($1)) == .orderedAscending
        }
    }

    static func itemCountText(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(String(count)) items"
    }

    static func updatesAvailableText(_ count: Int) -> String {
        count == 1 ? "1 update available" : "\(String(count)) updates available"
    }

    static func visibleItems(
        from tasks: [WorkTask],
        filters: AssignedItemFilters,
        query: String
    ) -> [WorkTask] {
        let matches = searchMatches(in: tasks, query: query)
        let hasSearch = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rootIDs: Set<String>
        if hasSearch {
            rootIDs = Set(
                matches
                    .filter { filters.allows($0.task) }
                    .map(\.leadID)
            )
        } else {
            let forest = MergeForest(tasks: tasks)
            rootIDs = Set(
                matches
                    .filter { !forest.isHidden($0.task.id) && filters.allows($0.task) }
                    .map(\.leadID)
            )
        }
        return presentedItems(from: tasks, visibleRootIDs: rootIDs)
    }

    static func searchMatches(
        in tasks: [WorkTask],
        query: String
    ) -> [QueueSearchMatch] {
        let forest = MergeForest(tasks: tasks)
        return tasks.compactMap { task in
            guard AssignedItemFilters.matchesSearch(task, query: query) else {
                return nil
            }
            return QueueSearchMatch(
                matchedTaskID: task.id,
                leadID: forest.root(of: task.id),
                task: task
            )
        }
    }

    static func presentedItems(
        from tasks: [WorkTask],
        visibleRootIDs: Set<String>? = nil
    ) -> [WorkTask] {
        let forest = MergeForest(tasks: tasks)
        let roots = visibleRootIDs
            ?? Set(tasks.map { forest.root(of: $0.id) })
        var seen = Set<String>()
        let orderedRootIDs = tasks.compactMap { task -> String? in
            let rootID = forest.root(of: task.id)
            guard roots.contains(rootID), seen.insert(rootID).inserted else { return nil }
            return rootID
        }
        return presentedItems(from: tasks, orderedRootIDs: orderedRootIDs)
    }

    private static func presentedItems(
        from tasks: [WorkTask],
        orderedRootIDs: [String]
    ) -> [WorkTask] {
        let forest = MergeForest(tasks: tasks)
        let tasksByID = Dictionary(
            tasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        return orderedRootIDs.compactMap { rootID in
            guard var presented = tasksByID[rootID] else { return nil }
            // A lead with no alert uses its strongest member alert to choose its effective lane.
            if presented.attention == nil {
                presented.attention = forest.members(of: rootID)
                    .compactMap { tasksByID[$0]?.attention }
                    .max { $0.occurredAt < $1.occurredAt }
            }
            return presented
        }
    }

    static func rolledUpCounts(
        _ counts: [String: ItemCounts],
        in forest: MergeForest
    ) -> [String: ItemCounts] {
        var result: [String: ItemCounts] = [:]
        for (taskID, count) in counts {
            let leadID = forest.root(of: taskID)
            result[leadID] = (result[leadID] ?? .zero).adding(count)
        }
        return result
    }

    static func rolledUpCounts(
        for leadID: String,
        counts: [String: ItemCounts],
        forest: MergeForest
    ) -> ItemCounts {
        let rootID = forest.root(of: leadID)
        return counts.reduce(into: ItemCounts.zero) { total, entry in
            if forest.root(of: entry.key) == rootID {
                total = total.adding(entry.value)
            }
        }
    }

    static func rolledUpCounts(
        counts: [String: ItemCounts],
        tasks: [WorkTask]
    ) -> [String: ItemCounts] {
        rolledUpCounts(counts, in: MergeForest(tasks: tasks))
    }

    private static func changedItemCount(
        from old: [WorkTask],
        to new: [WorkTask]
    ) -> Int {
        let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let newByID = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })

        var changes = 0
        for (id, newItem) in newByID {
            if let oldItem = oldByID[id] {
                if oldItem != newItem { changes += 1 }
            } else {
                changes += 1
            }
        }
        for id in oldByID.keys where newByID[id] == nil {
            changes += 1
        }
        if changes == 0, old != new { return 1 }
        return changes
    }
}
