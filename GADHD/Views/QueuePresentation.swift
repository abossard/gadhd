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

/// Pure presentation buffer owned by `GADHDAppModel` (DP8).
/// Uses explicit `PresentationUpdateCause` rather than fragile view-layer heuristics, and partitions
/// lanes strictly through `AutodoStateMachine.lane(for:isPinned:)` (single source of truth).
struct QueuePresentation: Equatable, Sendable {
    private(set) var displayedItems: [WorkTask]
    private(set) var pendingItems: [WorkTask]?
    private(set) var pendingUpdateCount: Int

    init(items: [WorkTask] = []) {
        self.displayedItems = items
        self.pendingItems = nil
        self.pendingUpdateCount = 0
    }

    var hasPendingUpdates: Bool {
        pendingItems != nil && pendingUpdateCount > 0
    }

    mutating func reconcile(
        incoming: [WorkTask],
        cause: PresentationUpdateCause
    ) {
        switch cause {
        case .localAction, .filterOrSourceChange, .userRefresh:
            displayedItems = incoming
            pendingItems = nil
            pendingUpdateCount = 0
            return
        case .backgroundSync:
            if displayedItems.isEmpty {
                displayedItems = incoming
                pendingItems = nil
                pendingUpdateCount = 0
                return
            }
            if incoming == displayedItems {
                pendingItems = nil
                pendingUpdateCount = 0
                return
            }
            // Immediate surface ONLY when a brand-new unacknowledged surge arrived during background sync
            let oldSurgeIDs = Set(displayedItems.compactMap { $0.attention?.externalEventID })
            let newSurgeIDs = Set(incoming.compactMap { $0.attention?.externalEventID })
            if !newSurgeIDs.subtracting(oldSurgeIDs).isEmpty {
                displayedItems = incoming
                pendingItems = nil
                pendingUpdateCount = 0
                return
            }
            let delta = Self.changedItemCount(from: displayedItems, to: incoming)
            if delta == 0 {
                pendingItems = nil
                pendingUpdateCount = 0
                return
            }
            pendingItems = incoming
            pendingUpdateCount = delta
        }
    }

    mutating func applyPendingUpdates() {
        guard let pendingItems else { return }
        displayedItems = pendingItems
        self.pendingItems = nil
        pendingUpdateCount = 0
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
