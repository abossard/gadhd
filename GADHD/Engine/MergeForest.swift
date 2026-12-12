import Foundation

enum MergeError: Error, Equatable, LocalizedError, Sendable {
    case selfMerge
    case alreadyMerged
    case cycle
    case notAMember
    case leadIsNotRoot

    var errorDescription: String? {
        switch self {
        case .selfMerge:
            return "An item cannot merge into itself."
        case .alreadyMerged:
            return "The item is already inside a lead."
        case .cycle:
            return "This merge would make a cycle."
        case .notAMember:
            return "The item is not a member of this lead."
        case .leadIsNotRoot:
            return "This lead is inside another lead. Make the root item the lead."
        }
    }
}

enum MergeLifecycleAction: String, CaseIterable, Equatable, Sendable {
    case act
    case unAct
    case `defer`
    case forget
    case done
}

enum MergeLifecycleError: Error, Equatable, LocalizedError, Sendable {
    case hiddenMember(MergeLifecycleAction)
    case mergeWhileActing

    var errorDescription: String? {
        switch self {
        case .hiddenMember:
            return "This item is inside a lead. Use the lead to complete this action."
        case .mergeWhileActing:
            return "Stop the item first."
        }
    }
}

struct MergeForest: Equatable, Sendable {
    private(set) var mergedInto: [String: String]

    init(mergedInto: [String: String] = [:]) {
        self.mergedInto = mergedInto
    }

    init(tasks: [WorkTask]) {
        mergedInto = Dictionary(
            tasks.compactMap { task in
                task.mergedInto.map { (task.id, $0) }
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    func root(of taskID: String) -> String {
        var current = taskID
        var path: [String] = []
        var indices: [String: Int] = [:]

        while let lead = mergedInto[current] {
            if let cycleStart = indices[current] {
                return path[cycleStart...].min() ?? current
            }
            indices[current] = path.count
            path.append(current)
            current = lead
        }
        return current
    }

    func members(of taskID: String) -> [String] {
        return mergedInto.keys
            .filter { descendant($0, of: taskID) }
            .sorted()
    }

    func directMembers(of taskID: String) -> [String] {
        return mergedInto
            .filter { $0.value == taskID }
            .map(\.key)
            .sorted()
    }

    func isHidden(_ taskID: String) -> Bool {
        root(of: taskID) != taskID
    }

    func merge(lower: String, lead: String) throws -> MergeForest {
        guard lower != lead else { throw MergeError.selfMerge }
        guard mergedInto[lower] == nil else { throw MergeError.alreadyMerged }
        guard root(of: lead) != lower else { throw MergeError.cycle }

        var next = mergedInto
        next[lower] = lead
        return MergeForest(mergedInto: next)
    }

    func merging(_ lower: String, into lead: String) throws -> MergeForest {
        try merge(lower: lower, lead: lead)
    }

    func release(lower: String) throws -> MergeForest {
        guard mergedInto[lower] != nil else { throw MergeError.notAMember }
        var next = mergedInto
        next.removeValue(forKey: lower)
        return MergeForest(mergedInto: next)
    }

    func releasing(_ lower: String) throws -> MergeForest {
        try release(lower: lower)
    }

    func promote(member: String, lead: String) throws -> MergeForest {
        guard mergedInto[member] == lead else { throw MergeError.notAMember }
        guard mergedInto[lead] == nil else { throw MergeError.leadIsNotRoot }

        var next = mergedInto
        next.removeValue(forKey: member)
        next[lead] = member
        return MergeForest(mergedInto: next)
    }

    func promoting(_ member: String, over lead: String) throws -> MergeForest {
        try promote(member: member, lead: lead)
    }

    func validate(_ action: MergeLifecycleAction, on taskID: String) throws {
        if isHidden(taskID) {
            throw MergeLifecycleError.hiddenMember(action)
        }
    }

    static func validateMerge(of task: WorkTask) throws {
        if task.lifecycle == .acting {
            throw MergeLifecycleError.mergeWhileActing
        }
    }

    private func descendant(_ candidate: String, of taskID: String) -> Bool {
        var current = candidate
        var seen = Set<String>()
        while let lead = mergedInto[current] {
            if lead == taskID {
                return true
            }
            guard seen.insert(current).inserted else {
                return false
            }
            current = lead
        }
        return false
    }
}
