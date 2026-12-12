import Foundation

struct MergeSuggestion: Equatable, Identifiable, Sendable {
    let itemID: String
    let leadID: String
    let evidence: String
    let detail: String?
    let pairKey: String

    var id: String { pairKey }
}

enum MergeSuggestions: Sendable {
    static func calculate(
        visibleRoots: [WorkTask],
        allTasks: [WorkTask],
        dismissedPairKeys: [String]
    ) -> [MergeSuggestion] {
        let forest = MergeForest(tasks: allTasks)
        let tasksByID = Dictionary(
            allTasks.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let roots = visibleRoots.compactMap { visible -> WorkTask? in
            guard forest.root(of: visible.id) == visible.id,
                  !forest.isHidden(visible.id)
            else {
                return nil
            }
            return tasksByID[visible.id]
        }
        let dismissed = Set(dismissedPairKeys)
        var result: [MergeSuggestion] = []

        for firstIndex in roots.indices {
            for secondIndex in roots.index(after: firstIndex)..<roots.endIndex {
                let first = roots[firstIndex]
                let second = roots[secondIndex]
                let key = pairKey(first.id, second.id)
                guard !dismissed.contains(key) else { continue }

                if let suggestion = mentionSuggestion(first, second, pairKey: key) {
                    result.append(suggestion)
                } else if let suggestion = titleSuggestion(first, second, pairKey: key) {
                    result.append(suggestion)
                }
            }
        }
        return result
    }

    static func pairKey(_ firstID: String, _ secondID: String) -> String {
        [firstID, secondID].sorted().joined(separator: "|")
    }

    private static func titleSuggestion(
        _ first: WorkTask,
        _ second: WorkTask,
        pairKey: String
    ) -> MergeSuggestion? {
        guard sameRepository(first, second),
              normalizedTitle(first.title) == normalizedTitle(second.title),
              !normalizedTitle(first.title).isEmpty
        else {
            return nil
        }

        let ordered = directedPair(first, second)
        guard ordered.item.lifecycle != .acting else { return nil }
        let repository = first.repository ?? "the same repository"
        return MergeSuggestion(
            itemID: ordered.item.id,
            leadID: ordered.lead.id,
            evidence: "Both items have the same title in \(repository).",
            detail: nil,
            pairKey: pairKey
        )
    }

    private static func mentionSuggestion(
        _ first: WorkTask,
        _ second: WorkTask,
        pairKey: String
    ) -> MergeSuggestion? {
        if let detail = latestPreview(of: first),
           references(detail, target: second) {
            guard first.lifecycle != .acting else { return nil }
            return MergeSuggestion(
                itemID: first.id,
                leadID: second.id,
                evidence: "The latest activity mentions \(reference(for: second)).",
                detail: detail,
                pairKey: pairKey
            )
        }
        if let detail = latestPreview(of: second),
           references(detail, target: first) {
            guard second.lifecycle != .acting else { return nil }
            return MergeSuggestion(
                itemID: second.id,
                leadID: first.id,
                evidence: "The latest activity mentions \(reference(for: first)).",
                detail: detail,
                pairKey: pairKey
            )
        }
        return nil
    }

    private static func directedPair(
        _ first: WorkTask,
        _ second: WorkTask
    ) -> (item: WorkTask, lead: WorkTask) {
        if second.lifecycle != .acting {
            return (second, first)
        }
        return (first, second)
    }

    private static func sameRepository(_ first: WorkTask, _ second: WorkTask) -> Bool {
        guard let firstRepository = first.repository,
              let secondRepository = second.repository
        else {
            return false
        }
        return firstRepository.caseInsensitiveCompare(secondRepository) == .orderedSame
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    private static func latestPreview(of task: WorkTask) -> String? {
        let activity = task.latestActivity.map { ($0.occurredAt, $0.preview) }
        let attention = task.attention.map { ($0.occurredAt, $0.preview) }
        return [activity, attention]
            .compactMap { $0 }
            .max { $0.0 < $1.0 }?
            .1
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }

    private static func references(_ preview: String, target: WorkTask) -> Bool {
        if let url = target.url,
           preview.localizedCaseInsensitiveContains(url.absoluteString) {
            return true
        }
        guard let number = target.number else { return false }
        if let repository = target.repository,
           preview.localizedCaseInsensitiveContains("\(repository)#\(number)") {
            return true
        }
        let candidates = target.repository.map { previewRepository -> [String] in
            [previewRepository]
        } ?? []
        guard !preview.isEmpty,
              !candidates.contains(where: {
                  preview.localizedCaseInsensitiveContains($0 + "#\(number)")
              })
        else {
            return true
        }
        let pattern = "(^|[^A-Za-z0-9_])#\(number)(?![0-9])"
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return false
        }
        let range = NSRange(preview.startIndex..<preview.endIndex, in: preview)
        return expression.firstMatch(in: preview, range: range) != nil
    }

    private static func reference(for task: WorkTask) -> String {
        if let number = task.number,
           let repository = task.repository {
            return "\(repository)#\(number)"
        }
        if let number = task.number {
            return "#\(number)"
        }
        return task.title
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
