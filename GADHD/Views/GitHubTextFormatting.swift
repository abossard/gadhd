import Foundation
import SwiftUI

enum GitHubTextFormatting {
    static func issueNumber(_ number: Int) -> String {
        "#\(String(number))"
    }

    static func plainTitle(_ raw: String) -> String {
        let withoutShortcodes = stripShortcodes(raw)
        let withoutBackticks = removeMatchedBackticks(withoutShortcodes)
        return collapseWhitespace(withoutBackticks)
    }

    static func displayTitle(
        _ raw: String,
        bodyFont: Font,
        codeFont: Font
    ) -> AttributedString {
        let cleaned = collapseWhitespace(stripShortcodes(raw))
        var result = AttributedString()
        var current = cleaned.startIndex

        while current < cleaned.endIndex {
            guard let openTick = cleaned[current...].firstIndex(of: "`") else {
                var tail = AttributedString(String(cleaned[current...]))
                tail.font = bodyFont
                result.append(tail)
                break
            }

            let afterOpen = cleaned.index(after: openTick)
            guard afterOpen < cleaned.endIndex,
                  let closeTick = cleaned[afterOpen...].firstIndex(of: "`"),
                  closeTick > afterOpen
            else {
                var tail = AttributedString(String(cleaned[current...]))
                tail.font = bodyFont
                result.append(tail)
                break
            }

            if openTick > current {
                var plain = AttributedString(String(cleaned[current..<openTick]))
                plain.font = bodyFont
                result.append(plain)
            }

            var code = AttributedString(String(cleaned[afterOpen..<closeTick]))
            code.font = codeFont
            result.append(code)

            current = cleaned.index(after: closeTick)
        }

        return result
    }

    static func displayLabel(_ raw: String) -> String {
        let stripped = collapseWhitespace(stripShortcodes(raw))
        let trimmed = stripped.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-·:"))
        )
        return trimmed.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    static func shortRepository(
        _ fullName: String,
        scopedOrganization: String?
    ) -> String {
        let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            return fullName
        }
        if let scopedOrganization,
           parts[0].caseInsensitiveCompare(scopedOrganization) == .orderedSame {
            return parts[1]
        }
        return fullName
    }

    static func primaryCue(for task: WorkTask) -> String? {
        if task.source == .azureDevOps {
            var parts: [String] = []
            if task.reviewStatus?.isDraft == true {
                parts.append("Draft")
            }
            if task.roles.contains(.reviewer) && task.roles.contains(.authored) {
                parts.append("Author · Review")
            } else if task.roles.contains(.reviewer) {
                if task.reviewStatus?.isRequired == true {
                    parts.append("Required review")
                } else if task.reviewStatus?.teamReview == true {
                    parts.append("Team review")
                } else {
                    parts.append("Review")
                }
            } else if task.roles.contains(.authored) {
                parts.append("Your PR")
            }
            if let voteLabel = task.reviewStatus?.voteLabel, voteLabel != "Needs vote" {
                parts.append(voteLabel)
            }
            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
        }

        if task.source == .github && task.kind == .pullRequest {
            if task.reviewStatus?.isDraft == true {
                return "Draft"
            }
            if task.roles.contains(.reviewer) {
                return "Review requested"
            }
            if task.roles.contains(.authored) && !task.roles.contains(.assigned) {
                return "Your PR"
            }
        }

        if let issueType = task.issueType {
            let clean = displayLabel(issueType)
            if !clean.isEmpty {
                return clean
            }
        }
        for label in task.labels {
            let clean = displayLabel(label)
            if !clean.isEmpty {
                return clean
            }
        }
        return nil
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 {
            return "\(String(total))s"
        }
        let minutes = total / 60
        if minutes < 60 {
            return "\(String(minutes))m"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if remainingMinutes == 0 {
            return "\(String(hours))h"
        }
        return "\(String(hours))h \(String(remainingMinutes))m"
    }

    static func relativeAge(for date: Date, relativeTo now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 {
            return "now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(String(minutes))m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(String(hours))h"
        }
        let days = hours / 24
        if days < 14 {
            return "\(String(days))d"
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// Coarse relative activity label without seconds (for example: `just now`, `15m ago`, `2d ago`, `1 week`).
    static func coarseActivityAge(for date: Date, relativeTo now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 {
            return "just now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(String(minutes))m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(String(hours))h ago"
        }
        let days = hours / 24
        if days < 7 {
            return "\(String(days))d ago"
        }
        if days < 30 {
            let weeks = days / 7
            return weeks == 1 ? "1 week" : "\(String(weeks)) weeks"
        }
        if days < 365 {
            let months = days / 30
            return months == 1 ? "1 month" : "\(String(months)) months"
        }
        let years = days / 365
        return years == 1 ? "1 year" : "\(String(years)) years"
    }

    /// Exact date and time shown on mouse hover over a coarse activity label.
    static func exactDateTime(for date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Calm wake-up text for a deferred item. A past time reads `Due now`, never overdue.
    static func deferCountdown(until date: Date, relativeTo now: Date) -> String {
        let seconds = Int(date.timeIntervalSince(now).rounded())
        guard seconds > 0 else {
            return "Due now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "Returns in \(String(max(1, minutes)))m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "Returns in \(String(hours))h"
        }
        return "Returns in \(String(hours / 24))d"
    }

    /// Daily activity for the bottom bar. Empty when the day has no time and no touch.
    static func todayProgressText(summary: WorkTimeSummary) -> String {
        let hasTime = summary.todaySeconds >= 1
        let touches = summary.todayTouchCount
        switch (hasTime, touches > 0) {
        case (true, true):
            return "Today \(formatDuration(summary.todaySeconds)) · \(String(touches)) touched"
        case (false, true):
            return "Today \(String(touches)) touched"
        case (true, false):
            return "Today \(formatDuration(summary.todaySeconds))"
        case (false, false):
            return ""
        }
    }

    private static func stripShortcodes(_ input: String) -> String {
        guard input.contains(":") else {
            return input
        }
        return input.replacingOccurrences(
            of: #":[A-Za-z0-9_+\-]+:"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func removeMatchedBackticks(_ input: String) -> String {
        guard input.contains("`") else {
            return input
        }
        var output = ""
        var current = input.startIndex
        while current < input.endIndex {
            guard let openTick = input[current...].firstIndex(of: "`") else {
                output.append(contentsOf: input[current...])
                break
            }
            let afterOpen = input.index(after: openTick)
            guard afterOpen < input.endIndex,
                  let closeTick = input[afterOpen...].firstIndex(of: "`"),
                  closeTick > afterOpen
            else {
                output.append(contentsOf: input[current...])
                break
            }
            output.append(contentsOf: input[current..<openTick])
            output.append(contentsOf: input[afterOpen..<closeTick])
            current = input.index(after: closeTick)
        }
        return output
    }

    private static func collapseWhitespace(_ input: String) -> String {
        input
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
