import SwiftUI

struct PendingAgentActionStrip: View {
    let model: GADHDAppModel
    let action: PendingAgentAction

    var body: some View {
        HStack(spacing: GADHDTheme.Spacing.md) {
            Image(systemName: "person.crop.circle.badge.clock")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(GADHDTheme.externalAccent)
                .accessibilityHidden(true)

            Text(verbatim: action.summary)
                .font(GADHDTypeScale(preference: model.manifest.preferences.textSize).metaMedium)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Allow") {
                Task {
                    _ = try? await model.approvePendingAgentAction(id: action.id)
                }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("gadhd-agent-action-allow-\(action.id)")

            Button("Not now") {
                model.dismissPendingAgentAction(id: action.id)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("gadhd-agent-action-dismiss-\(action.id)")
        }
        .padding(GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.externalAccent, lineWidth: 1)
        )
        .accessibilityIdentifier("gadhd-pending-agent-strip")
    }
}

struct MergeUndoStrip: View {
    let notice: MergeUndoNotice
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Text(verbatim: notice.message)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Undo", action: onUndo)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("gadhd-merge-undo")

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(GADHDIconButtonStyle())
            .accessibilityLabel("Dismiss merge undo")
            .accessibilityIdentifier("gadhd-merge-undo-dismiss")
        }
        .padding(.horizontal, GADHDTheme.Spacing.lg)
        .padding(.vertical, GADHDTheme.Spacing.sm)
        .background(GADHDTheme.cardSurface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(GADHDTheme.crispBorder)
                .frame(height: 1)
        }
        .accessibilityIdentifier("gadhd-merge-undo-strip")
    }
}

struct MergePicker: View {
    let source: WorkTask
    let targets: [WorkTask]
    let onMerge: (WorkTask) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var selectedTargetID: String?
    @FocusState private var isSearchFocused: Bool

    private var matchingTargets: [WorkTask] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return targets }
        return targets.filter {
            AssignedItemFilters.matchesSearch($0, query: trimmed)
        }
    }

    private var selectedTarget: WorkTask? {
        matchingTargets.first { $0.id == selectedTargetID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            Text("Merge into")
                .font(.system(size: 14.5, weight: .semibold))

            Text(verbatim: GitHubTextFormatting.plainTitle(source.title))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: GADHDTheme.Spacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Find a lead", text: $query)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                    .accessibilityLabel("Find a merge lead")
                    .accessibilityIdentifier("gadhd-merge-search-\(source.id)")
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .fill(GADHDTheme.fieldSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .strokeBorder(
                        isSearchFocused ? GADHDTheme.accent : GADHDTheme.crispBorder,
                        lineWidth: 1.5
                    )
            )

            if matchingTargets.isEmpty {
                Text(targets.isEmpty ? "No visible lead is available." : "No leads match this search.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(matchingTargets) { target in
                            Button {
                                selectedTargetID = target.id
                            } label: {
                                HStack(spacing: GADHDTheme.Spacing.sm) {
                                    Image(systemName: selectedTargetID == target.id ? "circle.fill" : "circle")
                                        .foregroundStyle(
                                            selectedTargetID == target.id ? GADHDTheme.accent : .secondary
                                        )
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: GitHubTextFormatting.plainTitle(target.title))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(verbatim: targetSourceLine(target))
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                                        .fill(
                                            selectedTargetID == target.id
                                                ? GADHDTheme.accent.opacity(0.12)
                                                : Color.clear
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedTargetID == target.id ? .isSelected : [])
                            .accessibilityIdentifier("gadhd-merge-target-\(target.id)")
                        }
                    }
                }
                .frame(maxHeight: 176)
            }

            Text("This hides the item inside the lead. You can release it later.")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("gadhd-merge-cancel-\(source.id)")
                Button("Merge") {
                    guard let selectedTarget else { return }
                    onMerge(selectedTarget)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedTarget == nil)
                .accessibilityIdentifier("gadhd-merge-confirm-\(source.id)")
            }
        }
        .padding(GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
        )
        .accessibilityIdentifier("gadhd-merge-picker-\(source.id)")
        .onAppear {
            selectedTargetID = targets.first?.id
            isSearchFocused = true
        }
        .onChange(of: query) {
            if let selectedTargetID,
               !matchingTargets.contains(where: { $0.id == selectedTargetID }) {
                self.selectedTargetID = matchingTargets.first?.id
            }
        }
    }

    private func targetSourceLine(_ task: WorkTask) -> String {
        if task.source == .local {
            return "Idea"
        }
        if let number = task.number, let repository = task.repository {
            return "\(task.source == .azureDevOps ? "ADO · " : "")\(repository) #\(number)"
        }
        return task.source.title
    }
}

struct MergeSuggestionDrawer: View {
    let suggestion: MergeSuggestion
    let item: WorkTask
    let lead: WorkTask
    let onMerge: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            Text("1 possible match")
                .font(.system(size: 14.5, weight: .semibold))

            Text(
                verbatim: "\(GitHubTextFormatting.plainTitle(item.title)) inside \(GitHubTextFormatting.plainTitle(lead.title))"
            )
            .font(.system(size: 13.5))
            .foregroundStyle(.secondary)
            .lineLimit(2)

            Text(verbatim: suggestion.evidence)
                .font(.system(size: 13.5))
                .frame(maxWidth: .infinity, alignment: .leading)

            if let detail = suggestion.detail, !detail.isEmpty {
                Text(verbatim: "“\(detail)”")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .padding(GADHDTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                            .fill(GADHDTheme.fieldSurface)
                    )
            }

            HStack {
                Spacer()
                Button("Not same", action: onDismiss)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("gadhd-merge-suggestion-dismiss-\(suggestion.id)")
                Button("Merge", action: onMerge)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("gadhd-merge-suggestion-confirm-\(suggestion.id)")
            }
        }
        .padding(GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
        )
        .accessibilityIdentifier("gadhd-merge-suggestion-drawer-\(suggestion.id)")
    }
}

struct MergeBundleDrawer: View {
    let lead: WorkTask
    let members: [WorkTask]
    let counts: [String: ItemCounts]
    let now: Date
    let onMakeLead: (WorkTask) -> Void
    let onRelease: (WorkTask) -> Void

    private var chronologicalItems: [WorkTask] {
        ([lead] + members).sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            Text(verbatim: "\(members.count + 1) items")
                .font(.system(size: 13.5, weight: .semibold))

            ForEach(chronologicalItems) { task in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: GADHDTheme.Spacing.sm) {
                        Image(systemName: task.source == .local ? "lightbulb.fill" : "circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(task.source == .azureDevOps ? GADHDTheme.adoAccent : GADHDTheme.accent)
                            .accessibilityHidden(true)

                        Text(verbatim: GitHubTextFormatting.plainTitle(task.title))
                            .font(.system(size: 13.5, weight: .medium))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if task.id == lead.id {
                            Text("Lead")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(GADHDTheme.accent)
                        }
                    }

                    Text(verbatim: historyLine(for: task))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    let count = counts[task.id] ?? .zero
                    Text(verbatim: "Act \(count.act) · Defer \(count.defer) · Agent \(count.agent)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityLabel(
                            "Act, \(count.act) times. Defer, \(count.defer) times. Agent, \(count.agent) events."
                        )

                    if task.id != lead.id {
                        HStack(spacing: GADHDTheme.Spacing.sm) {
                            Button("Make lead") {
                                onMakeLead(task)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("gadhd-make-lead-\(task.id)")

                            Button("Release") {
                                onRelease(task)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("gadhd-release-\(task.id)")
                            Spacer()
                        }
                        .controlSize(.regular)
                    }
                }
                .padding(GADHDTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                        .fill(GADHDTheme.fieldSurface)
                )
            }
        }
        .padding(GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1)
        )
        .accessibilityIdentifier("gadhd-merge-bundle-drawer-\(lead.id)")
    }

    private func historyLine(for task: WorkTask) -> String {
        let age = GitHubTextFormatting.relativeAge(
            for: task.createdAt,
            relativeTo: now
        )
        if task.id == lead.id {
            return "Lead · \(sourceDescription(task)) · \(age)"
        }
        switch task.source {
        case .local:
            return "was an idea before · \(age)"
        case .github where task.kind == .issue:
            return "GitHub issue appeared · \(age)"
        case .github where task.kind == .pullRequest:
            return "GitHub pull request appeared · \(age)"
        case .azureDevOps where task.kind == .pullRequest:
            return "ADO pull request appeared · \(age)"
        case .azureDevOps:
            return "ADO item appeared · \(age)"
        case .external:
            return "External item appeared · \(age)"
        default:
            return "\(sourceDescription(task)) appeared · \(age)"
        }
    }

    private func sourceDescription(_ task: WorkTask) -> String {
        switch task.source {
        case .local:
            return "Idea"
        case .github where task.kind == .issue:
            return "GitHub issue"
        case .github:
            return "GitHub pull request"
        case .azureDevOps:
            return "ADO pull request"
        case .external:
            return "External item"
        }
    }
}

struct AgentActivityDrawer: View {
    let model: GADHDAppModel
    let items: [WorkTask]
    let now: Date

    @State private var events: [VisibleAgentEvent] = []
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            Text("Agent activity")
                .font(.system(size: 13.5, weight: .semibold))

            if isLoading {
                HStack(spacing: GADHDTheme.Spacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading agent events")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
            } else if events.isEmpty {
                Text("No agent events for this item.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events) { visible in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(verbatim: visible.displayType)
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(
                                verbatim: GitHubTextFormatting.relativeAge(
                                    for: visible.event.at,
                                    relativeTo: now
                                )
                            )
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }

                        Text(verbatim: visible.agentName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(GADHDTheme.externalAccent)

                        Text(verbatim: visible.event.summary)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    .padding(.horizontal, GADHDTheme.Spacing.sm)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                            .fill(GADHDTheme.fieldSurface)
                    )
                    .accessibilityIdentifier("gadhd-agent-event-\(visible.id)")
                }
            }
        }
        .padding(GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.externalAccent, lineWidth: 1)
        )
        .accessibilityIdentifier("gadhd-agent-activity-drawer")
        .task(id: items.map(\.id)) {
            await loadEvents()
        }
    }

    private func loadEvents() async {
        isLoading = true
        var loaded: [VisibleAgentEvent] = []
        for item in items {
            do {
                let itemEvents = try await model.recentAgentEvents(
                    forTaskID: item.id,
                    limit: 10
                )
                loaded.append(contentsOf: itemEvents.map { event in
                    VisibleAgentEvent(
                        item: item,
                        event: event,
                        agentName: model.agents.first { $0.id == event.agentID }?.name ?? event.agentID
                    )
                })
            } catch {
                continue
            }
        }
        events = loaded
            .sorted { $0.event.at > $1.event.at }
            .prefix(10)
            .map { $0 }
        isLoading = false
    }
}

private struct VisibleAgentEvent: Identifiable {
    let item: WorkTask
    let event: AgentRecentEvent
    let agentName: String

    var id: String {
        "\(item.id)-\(event.agentID)-\(event.type)-\(event.at.timeIntervalSinceReferenceDate)"
    }

    var displayType: String {
        event.type
            .replacingOccurrences(of: "agent_", with: "")
            .replacingOccurrences(of: "touch_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}
