import AppKit
import SwiftUI

/// The four views of the panel. The stream is the default.
/// Deferred items, forgotten items, and the undo history each have their own view.
enum MenuBarSubView: String, CaseIterable, Identifiable, Hashable {
    case stream
    case deferred
    case forgotten
    case history

    var id: Self { self }
}

private enum MenuBarFocusTarget: Hashable {
    case search
    case quickIdea
    case queue
}

private enum InlineItemDrawerKind: Equatable {
    case bundle
    case agent
}

struct MenuBarView: View {
    @Bindable var model: GADHDAppModel
    private weak var presentation: MenuBarWindowController?

    @State private var activeSubView: MenuBarSubView
    @State private var showsFilters: Bool
    @State private var showsQuickIdea: Bool
    @State private var quickIdeaDraft = ""
    @State private var bindingEditorTaskID: String?
    @State private var inlineDrawerTaskID: String?
    @State private var inlineDrawerKind = InlineItemDrawerKind.bundle
    @State private var mergePickerTaskID: String?
    @State private var openSuggestionPairKey: String?

    @FocusState private var focusTarget: MenuBarFocusTarget?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: GADHDAppModel,
        initialDrawer: MenuBarSubView = .stream,
        initiallyExpandedFilters: Bool = false,
        initiallyShowingQuickIdea: Bool = false,
        presentation: MenuBarWindowController? = nil
    ) {
        self.model = model
        self.presentation = presentation
        self._activeSubView = State(initialValue: initialDrawer)
        self._showsFilters = State(initialValue: initiallyExpandedFilters)
        self._showsQuickIdea = State(initialValue: initiallyShowingQuickIdea)
    }

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    private var bindingEditorTask: WorkTask? {
        guard let id = bindingEditorTaskID else { return nil }
        return model.tasks.first { $0.id == id }
    }

    /// A text field keeps `⌘Z` and `⇧⌘Z` for its own typing history, so these keys never undo an item action by accident.
    private var isEditingText: Bool {
        focusTarget == .search || focusTarget == .quickIdea || bindingEditorTaskID != nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            Group {
                if !model.hasAnyContentOrSource && !showsQuickIdea {
                    disconnectedShell(now: timeline.date)
                } else {
                    connectedShell(now: timeline.date)
                }
            }
        }
        .frame(minWidth: 400, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .background(GADHDTheme.windowSurface)
        .overlay(alignment: .bottomTrailing) {
            if presentation?.isWindowed == false {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .preferredColorScheme(model.manifest.preferences.appearance.colorScheme)
        .task {
            model.sweepExpiredDefers()
            model.refreshIfStale(maxAge: 30)
        }
        .onKeyPress(.escape) {
            handleEscape()
        }
    }

    // MARK: - Connected Shell

    private static let scrollTopID = "panel-scroll-top"

    private func connectedShell(now: Date) -> some View {
        let presentation = model.presentation
        let pinnedIDs = model.manifest.pinnedItemIDs
        let pinnedSet = model.pinnedSet
        let actingItems = presentation.actingItems(pinnedIDs: pinnedSet)
        let surgedItems = presentation.surgedItems(pinnedIDs: pinnedSet)
        let focusItems = presentation.focusItems(pinnedIDs: pinnedIDs)
        let streamItems = presentation.streamItems(pinnedIDs: pinnedIDs)
        let orderedItems = presentation.orderedVisibleItems(
            pinnedIDs: pinnedIDs,
            focusOnly: model.focusOnlyMode
        )
        let deferredTasks = model.deferredTasks
        let forgottenTasks = model.forgottenTasks
        let keyboardItems = activeSubView == .stream ? orderedItems : []

        return VStack(spacing: 0) {
            topDock(
                deferredCount: deferredTasks.count,
                forgottenCount: forgottenTasks.count,
                historyCount: model.undoHistory.entries.count
            )

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: GADHDTheme.Spacing.lg) {
                        if let message = model.primaryStorageOrActionError {
                            storageErrorBanner(message)
                        }

                        if !model.activeProviderBanners.isEmpty {
                            providerErrorBanners
                        }

                        switch activeSubView {
                        case .stream:
                            streamContent(
                                actingItems: actingItems,
                                surgedItems: surgedItems,
                                focusItems: focusItems,
                                streamItems: streamItems,
                                now: now
                            )
                        case .deferred:
                            deferredSection(tasks: deferredTasks, now: now)
                        case .forgotten:
                            forgottenSection(tasks: forgottenTasks, now: now)
                        case .history:
                            historySection(proxy: proxy)
                        }
                    }
                    .padding(.horizontal, GADHDTheme.Spacing.lg)
                    .padding(.vertical, GADHDTheme.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(Self.scrollTopID)
                }
                .scrollIndicators(.automatic)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(GADHDTheme.wellSurface)
                .onChange(of: activeSubView) {
                    // A long history must not leave the next view scrolled far down. The history scrolls to its own marker.
                    if activeSubView != .history {
                        proxy.scrollTo(Self.scrollTopID, anchor: .top)
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focusTarget, equals: .queue)
                .defaultFocus($focusTarget, .queue)
                .onKeyPress(.downArrow) {
                    moveSelection(.next, in: keyboardItems, proxy: proxy)
                }
                .onKeyPress(.upArrow) {
                    moveSelection(.previous, in: keyboardItems, proxy: proxy)
                }
                .onKeyPress(.return) {
                    openSelectedItem(in: keyboardItems)
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "pPwWaAdDfFmM")) { press in
                    handleQueueKey(press, in: keyboardItems)
                }
            }

            Divider()

            if let notice = model.mergeUndoNotice {
                MergeUndoStrip(
                    notice: notice,
                    onUndo: { model.undoFromMergeNotice() },
                    onDismiss: { model.dismissMergeUndoNotice() }
                )
                Divider()
            }

            bottomBar(now: now)
        }
    }

    // MARK: - Disconnected Shell

    private func disconnectedShell(now: Date) -> some View {
        VStack(spacing: 0) {
            headerRow
                .padding(.horizontal, GADHDTheme.Spacing.lg)
                .padding(.vertical, GADHDTheme.Spacing.md)

            Divider()

            OnboardingConnectionView(
                model: model,
                typeScale: typeScale,
                onCaptureIdea: {
                    showsQuickIdea = true
                    focusTarget = .quickIdea
                },
                onOpenSettings: {
                    openSettingsWindow()
                }
            )

            Divider()

            bottomBar(now: now)
        }
    }

    // MARK: - Top Dock

    /// The panel opens under the menu bar icon, so the top edge is the shortest pointer path.
    /// The most frequent global controls sit here, and each one is large.
    private func topDock(deferredCount: Int, forgottenCount: Int, historyCount: Int) -> some View {
        let activeTokens = ActiveFilterToken.tokens(for: model.manifest.filters)
        let isStream = activeSubView == .stream

        return VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            headerRow

            if showsQuickIdea {
                quickIdeaComposer
            }

            viewSwitcher(
                deferredCount: deferredCount,
                forgottenCount: forgottenCount,
                historyCount: historyCount
            )

            if activeSubView != .history {
                searchAndFilterRow(showsFilterButton: isStream)
            }

            if isStream {
                if !activeTokens.isEmpty {
                    activeFilterChipStrip(tokens: activeTokens)
                }

                if showsFilters {
                    InlineFilterDrawer(
                        model: model,
                        typeScale: typeScale,
                        showsFilters: $showsFilters
                    )
                }
            }

            if let editorTask = bindingEditorTask {
                workspaceBindingEditor(for: editorTask)
            }
        }
        .padding(.horizontal, GADHDTheme.Spacing.lg)
        .padding(.vertical, GADHDTheme.Spacing.md)
    }

    private var headerRow: some View {
        HStack(spacing: GADHDTheme.Spacing.md) {
            sourceIdentity

            Spacer(minLength: GADHDTheme.Spacing.sm)

            WrappingFlowLayout(
                horizontalSpacing: GADHDTheme.Spacing.sm,
                verticalSpacing: GADHDTheme.Spacing.sm
            ) {
                Button {
                    model.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome()
                .keyboardShortcut(isEditingText ? nil : KeyboardShortcut("z", modifiers: .command))
                .disabled(!model.canUndo)
                .help(model.nextUndoSummary.map { "Undo: \($0) (⌘Z)" } ?? "Nothing to undo")

                Button {
                    model.redo()
                } label: {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome()
                .keyboardShortcut(isEditingText ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                .disabled(!model.canRedo)
                .help(model.nextRedoSummary.map { "Redo: \($0) (⇧⌘Z)" } ?? "Nothing to redo")

                Button {
                    if showsQuickIdea {
                        showsQuickIdea = false
                        focusTarget = .queue
                    } else {
                        showsQuickIdea = true
                        focusTarget = .quickIdea
                    }
                } label: {
                    Label("Idea", systemImage: "plus")
                        .gadhdButtonLabel(typeScale.buttonLabel, tint: showsQuickIdea ? GADHDTheme.accent : nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome(tint: showsQuickIdea ? GADHDTheme.accent : nil)
                .keyboardShortcut("n", modifiers: .command)
                .help("Add an idea (⌘N)")
                .accessibilityLabel("Add an idea")

                if model.hasConnectedRemoteSource {
                    Button {
                        model.refresh(userInitiated: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: model.isRefreshing && !reduceMotion)
                            .gadhdButtonLabel(typeScale.buttonLabel, minWidth: 20)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .gadhdButtonChrome()
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isRefreshing)
                    .help("Refresh (⌘R)")
                    .accessibilityLabel("Refresh")
                    .accessibilityValue(model.isRefreshing ? "In progress" : "")
                }

                if let presentation, !presentation.isWindowed {
                    Button { [weak presentation] in
                        presentation?.openInWindow()
                    } label: {
                        Image(systemName: "macwindow")
                            .gadhdButtonLabel(typeScale.buttonLabel, minWidth: 20)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .gadhdButtonChrome()
                    .help("Open in window")
                    .accessibilityLabel("Open in window")
                    .accessibilityIdentifier("gadhd-open-window")
                }

                Button {
                    openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape")
                        .gadhdButtonLabel(typeScale.buttonLabel, minWidth: 20)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome()
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Persistent Focus-only escape bar so acting or a surge on a pinned item can NEVER trap the user.
    private var focusOnlyActiveBar: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Image(systemName: "scope")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(GADHDTheme.accent)
                .accessibilityHidden(true)

            Text("Focus only mode")
                .font(typeScale.rowTitle)
                .foregroundStyle(.primary)

            Spacer()

            Button {
                model.toggleFocusOnlyMode()
            } label: {
                Text("Show stream")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .gadhdButtonChrome()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GADHDTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
        )
    }

    @ViewBuilder
    private var sourceIdentity: some View {
        HStack(spacing: 10) {
            Text(verbatim: identityInitial)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(GADHDTheme.accent)
                .frame(width: 36, height: 36)
                .background(
                    Circle()
                        .fill(GADHDTheme.cardSurface)
                )
                .overlay(
                    Circle()
                        .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: identityHeadline)
                    .font(typeScale.headerTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(verbatim: identitySubtitle)
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var identityInitial: String {
        if let login = model.githubAccount?.login, let first = login.first {
            return String(first).uppercased()
        }
        if let adoOrg = model.adoOrganizations.first?.organization, let first = adoOrg.first {
            return String(first).uppercased()
        }
        return "G"
    }

    private var identityHeadline: String {
        if let account = model.githubAccount {
            return "@\(account.login)"
        }
        if let ado = model.adoOrganizations.first {
            return ado.displayName ?? ado.organization
        }
        return "GADHD"
    }

    private var identitySubtitle: String {
        var parts: [String] = []
        if let account = model.githubAccount {
            let orgCount = account.organizations.count
            let orgWord = orgCount == 1 ? "org" : "orgs"
            parts.append(orgCount > 0 ? "GitHub (\(String(orgCount)) \(orgWord))" : "GitHub")
        }
        if !model.adoOrganizations.isEmpty {
            let orgList = model.adoOrganizations.map(\.organization).joined(separator: ", ")
            parts.append("ADO: \(orgList)")
        }
        if parts.isEmpty {
            return "Local ideas · Add GitHub or ADO in Settings"
        }
        return parts.joined(separator: " · ")
    }

    private var quickIdeaComposer: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 17))
                .foregroundStyle(GADHDTheme.ideaAccent)
                .accessibilityHidden(true)

            TextField("Capture an idea (#tag @person)", text: $quickIdeaDraft)
                .textFieldStyle(.plain)
                .font(typeScale.search)
                .focused($focusTarget, equals: .quickIdea)
                .onSubmit {
                    submitQuickIdea()
                }

            Button {
                submitQuickIdea()
            } label: {
                Text("Add")
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(GADHDTheme.accent)
            .gadhdButtonChrome(isProminent: true)
            .disabled(quickIdeaDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                showsQuickIdea = false
                quickIdeaDraft = ""
                focusTarget = .queue
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(GADHDIconButtonStyle())
            .help("Close the idea box (Esc)")
            .accessibilityLabel("Close idea box")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .fill(GADHDTheme.fieldSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .strokeBorder(GADHDTheme.ideaAccent, lineWidth: focusTarget == .quickIdea ? 2 : 1.5)
        )
    }

    private func searchAndFilterRow(showsFilterButton: Bool) -> some View {
        let activeFilterCount = model.manifest.filters.activeCount
        let isFilterActive = showsFilters || activeFilterCount > 0
        let filterTitle = activeFilterCount > 0 ? "Filter (\(String(activeFilterCount)))" : "Filter"
        let isSearchFocused = focusTarget == .search

        return WrappingFlowLayout(
            horizontalSpacing: GADHDTheme.Spacing.sm,
            verticalSpacing: GADHDTheme.Spacing.sm
        ) {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                TextField("Find by title, repo, #tag, or @person", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .font(typeScale.search)
                    .focused($focusTarget, equals: .search)
                    .accessibilityLabel("Find items")

                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(GADHDIconButtonStyle())
                    .help("Clear the search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .fill(GADHDTheme.fieldSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .strokeBorder(
                        isSearchFocused ? GADHDTheme.accent : GADHDTheme.crispBorder,
                        lineWidth: isSearchFocused ? 2 : 1.5
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                focusTarget = .search
            }

            if showsFilterButton {
                Button {
                    showsFilters.toggle()
                } label: {
                    Label(filterTitle, systemImage: "line.3.horizontal.decrease")
                        .monospacedDigit()
                        .gadhdButtonLabel(typeScale.buttonLabel, tint: isFilterActive ? GADHDTheme.accent : nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome(tint: isFilterActive ? GADHDTheme.accent : nil)
                .accessibilityLabel(
                    activeFilterCount > 0
                        ? "\(String(activeFilterCount)) filters active"
                        : "Filters"
                )
                .accessibilityAddTraits(isFilterActive ? .isSelected : [])
                .help("Show or hide filters")
            }
        }
        .background {
            Button("") {
                focusTarget = .search
            }
            .keyboardShortcut("f", modifiers: .command)
            .frame(width: 1, height: 1)
            .opacity(0.001)
            .accessibilityHidden(true)
        }
    }

    // MARK: - View Switcher (Stream, Deferred, Forgotten, History)

    /// All four views stay in reach, so the history is always one click away.
    /// The extra large native segmented control fills the row and is 36 pt tall.
    private func viewSwitcher(deferredCount: Int, forgottenCount: Int, historyCount: Int) -> some View {
        GADHDSegmentedControl(
            options: MenuBarSubView.allCases,
            selection: $activeSubView,
            fontSize: typeScale.buttonLabelSize,
            accessibilityLabel: "Panel view"
        ) { target in
            switcherTitle(
                target,
                deferredCount: deferredCount,
                forgottenCount: forgottenCount,
                historyCount: historyCount
            )
        }
        .controlSize(.extraLarge)
        .frame(maxWidth: .infinity)
        .onChange(of: activeSubView) {
            focusTarget = .queue
        }
    }

    private func switcherTitle(
        _ target: MenuBarSubView,
        deferredCount: Int,
        forgottenCount: Int,
        historyCount: Int
    ) -> String {
        switch target {
        case .stream:
            return "Stream"
        case .deferred:
            return deferredCount > 0 ? "Deferred (\(String(deferredCount)))" : "Deferred"
        case .forgotten:
            return forgottenCount > 0 ? "Forgotten (\(String(forgottenCount)))" : "Forgotten"
        case .history:
            return historyCount > 0 ? "History (\(String(historyCount)))" : "History"
        }
    }

    private func activeFilterChipStrip(tokens: [ActiveFilterToken]) -> some View {
        WrappingFlowLayout(horizontalSpacing: GADHDTheme.Spacing.sm, verticalSpacing: GADHDTheme.Spacing.sm) {
            ForEach(tokens) { token in
                ActiveFilterChipView(token: token, font: typeScale.meta) {
                    model.clearFilterDimension(token.dimension)
                }
            }

            if tokens.count > 1 {
                Button {
                    model.clearFilters()
                } label: {
                    Text("Reset")
                        .font(typeScale.metaMedium)
                }
                .buttonStyle(GADHDPillButtonStyle())
                .help("Clear every filter")
            }
        }
    }

    // MARK: - Workspace Binding Editor (Inline, One at a Time)

    private func workspaceBindingEditor(for task: WorkTask) -> some View {
        WorkspaceBindingEditor(
            task: task,
            existing: model.bindingForTask(task),
            typeScale: typeScale,
            onSave: { binding in
                model.saveWorkspaceBinding(binding)
                closeBindingEditor()
            },
            onRemove: { scope in
                model.deleteWorkspaceBinding(scope: scope)
                closeBindingEditor()
            },
            onCancel: {
                closeBindingEditor()
            }
        )
        .id(task.id)
    }

    private func openBindingEditor(for task: WorkTask) {
        showsFilters = false
        bindingEditorTaskID = task.id
    }

    private func closeBindingEditor() {
        bindingEditorTaskID = nil
        focusTarget = .queue
    }

    // MARK: - Stream View (Acting, New Activity, Right Now, Stream)

    @ViewBuilder
    private func streamContent(
        actingItems: [WorkTask],
        surgedItems: [WorkTask],
        focusItems: [WorkTask],
        streamItems: [WorkTask],
        now: Date
    ) -> some View {
        if let action = model.pendingAgentActions.first {
            PendingAgentActionStrip(model: model, action: action)
        }

        if model.focusOnlyMode {
            focusOnlyActiveBar
        }

        let hasStreamContent = !actingItems.isEmpty || !surgedItems.isEmpty
            || !focusItems.isEmpty || !streamItems.isEmpty

        if !hasStreamContent {
            emptyQueueState
        } else {
            if let activeTask = actingItems.first {
                actingSection(task: activeTask, now: now)
            }

            if !surgedItems.isEmpty {
                newActivitySection(items: surgedItems, now: now)
            }

            if !focusItems.isEmpty || (actingItems.isEmpty && surgedItems.isEmpty) {
                focusSection(
                    focusItems: focusItems,
                    hasStreamItems: !streamItems.isEmpty,
                    now: now
                )
            }

            if !model.focusOnlyMode {
                streamSection(
                    streamItems: streamItems,
                    hasHigherSections: !actingItems.isEmpty || !surgedItems.isEmpty || !focusItems.isEmpty,
                    now: now
                )
            }
        }
    }

    // MARK: - Tier 0: Acting Hero Card

    private func actingSection(task: WorkTask, now: Date) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            ActingHeroCard(
                task: task,
                typeScale: typeScale,
                scopedOrganization: model.manifest.filters.organization,
                binding: model.bindingForTask(task),
                now: max(now, model.clockNow),
                counts: model.rolledUpItemCounts[task.id] ?? .zero,
                mergedCount: MergeForest(tasks: model.tasks).members(of: task.id).count,
                onDone: { model.finishWork(taskID: task.id) },
                onDefer: { model.deferTask(taskID: task.id) },
                onOpenItem: { model.openTask(task, preferCommentLink: false) },
                onOpenComment: { model.openTask(task, preferCommentLink: true) },
                onEditBinding: { openBindingEditor(for: task) },
                onOpenAgentActivity: { openItemDrawer(task, kind: .agent) },
                onOpenBundle: { openItemDrawer(task, kind: .bundle) }
            )
            expandedRowDrawers(for: task, now: now)
        }
        .id(task.id)
    }

    // MARK: - Tier 1: New Activity Surge Lane

    private func newActivitySection(items: [WorkTask], now: Date) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                Image(systemName: "text.bubble.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(GADHDTheme.surgeAccent)
                    .accessibilityHidden(true)

                Text("New activity")
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(GADHDTheme.surgeAccent)

                Text(verbatim: String(items.count))
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()
            }

            VStack(spacing: GADHDTheme.Spacing.sm) {
                ForEach(items) { task in
                    VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
                        SurgedActivityCard(
                            task: task,
                            typeScale: typeScale,
                            scopedOrganization: model.manifest.filters.organization,
                            now: now,
                            isSelected: model.selectedItemID == task.id,
                            counts: model.rolledUpItemCounts[task.id] ?? .zero,
                            mergedCount: MergeForest(tasks: model.tasks).members(of: task.id).count,
                            onOpenComment: { model.openTask(task, preferCommentLink: true) },
                            onOpenItem: { model.openTask(task, preferCommentLink: false) },
                            onAct: { model.act(taskID: task.id) },
                            onDefer: { model.deferTask(taskID: task.id) },
                            onForget: { model.forgetTask(taskID: task.id) },
                            onDismissSurge: { model.acknowledgeAttention(taskID: task.id) },
                            onOpenMerge: { openMergePicker(for: task) },
                            onOpenAgentActivity: { openItemDrawer(task, kind: .agent) },
                            onOpenBundle: { openItemDrawer(task, kind: .bundle) }
                        )
                        expandedRowDrawers(for: task, now: now)
                    }
                    .id(task.id)
                }
            }
        }
    }

    @ViewBuilder
    private func expandedRowDrawers(for task: WorkTask, now: Date) -> some View {
        let forest = MergeForest(tasks: model.tasks)
        let members = model.presentation.memberItems(of: task.id)
        let suggestion = model.mergeSuggestions.first { $0.itemID == task.id }

        if mergePickerTaskID == task.id {
            MergePicker(
                source: task,
                targets: model.mergeTargets(for: task.id),
                onMerge: { lead in
                    model.merge(taskID: task.id, into: lead.id)
                    mergePickerTaskID = nil
                },
                onCancel: {
                    mergePickerTaskID = nil
                    focusTarget = .queue
                }
            )
        }

        if openSuggestionPairKey == suggestion?.pairKey,
           let suggestion,
           let lead = model.tasks.first(where: { $0.id == suggestion.leadID }),
           let item = model.tasks.first(where: { $0.id == suggestion.itemID }) {
            MergeSuggestionDrawer(
                suggestion: suggestion,
                item: item,
                lead: lead,
                onMerge: {
                    model.merge(taskID: suggestion.itemID, into: suggestion.leadID)
                    openSuggestionPairKey = nil
                },
                onDismiss: {
                    model.dismissMergeSuggestion(pairKey: suggestion.pairKey)
                    openSuggestionPairKey = nil
                }
            )
        }

        if inlineDrawerTaskID == task.id {
            switch inlineDrawerKind {
            case .bundle:
                MergeBundleDrawer(
                    lead: task,
                    members: members,
                    counts: model.itemCounts,
                    now: now,
                    onMakeLead: { member in
                        model.makeLead(memberTaskID: member.id, leadTaskID: forest.root(of: task.id))
                        inlineDrawerTaskID = nil
                    },
                    onRelease: { member in
                        model.release(taskID: member.id)
                    }
                )
            case .agent:
                AgentActivityDrawer(
                    model: model,
                    items: [task] + members,
                    now: now
                )
            }
        }
    }

    // MARK: - Tier 2: Right Now (Pinned Focus)

    private func focusSection(focusItems: [WorkTask], hasStreamItems: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                Text("Right Now")
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(.secondary)

                if !focusItems.isEmpty {
                    Text(verbatim: "\(String(focusItems.count)) of \(String(AppManifest.maxPinnedItems)) pinned")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer()

                if !model.focusOnlyMode && model.canEnterFocusOnly && hasStreamItems {
                    Button {
                        model.toggleFocusOnlyMode()
                    } label: {
                        Text("Focus only")
                            .font(typeScale.metaMedium)
                    }
                    .buttonStyle(GADHDPillButtonStyle())
                    .help("Hide the stream and show only the items in focus")
                }
            }

            if focusItems.isEmpty {
                HStack(spacing: GADHDTheme.Spacing.sm) {
                    Image(systemName: "pin")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    Text("Act on one item, or pin up to 3 items to keep them here.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, GADHDTheme.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                        .fill(GADHDTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                        .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1)
                )
            } else {
                VStack(spacing: GADHDTheme.Spacing.sm) {
                    ForEach(focusItems) { task in
                        taskRow(task, isPinned: true, isEmphasized: true, now: now)
                    }
                }
            }
        }
    }

    // MARK: - Tier 3: Stream

    private func streamSection(streamItems: [WorkTask], hasHigherSections: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                Text(hasHigherSections ? "Stream" : "Tasks")
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(.secondary)

                Text(verbatim: String(streamItems.count))
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                if model.presentation.hasPendingUpdates {
                    Button {
                        model.applyPendingPresentationUpdates()
                    } label: {
                        Label(
                            QueuePresentation.updatesAvailableText(model.presentation.pendingUpdateCount),
                            systemImage: "arrow.down.circle.fill"
                        )
                        .font(typeScale.metaMedium)
                    }
                    .buttonStyle(GADHDPillButtonStyle(isActive: true))
                }
            }

            if streamItems.isEmpty {
                Text("All matching items are in the sections above.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, GADHDTheme.Spacing.xs)
            } else {
                LazyVStack(spacing: GADHDTheme.Spacing.sm) {
                    ForEach(streamItems) { task in
                        taskRow(task, isPinned: false, isEmphasized: false, now: now)
                    }
                }
            }
        }
    }

    private func taskRow(_ task: WorkTask, isPinned: Bool, isEmphasized: Bool, now: Date) -> some View {
        let forest = MergeForest(tasks: model.tasks)
        let hiddenMatch = model.hasActiveSearch
            ? model.searchMatches.first {
                $0.leadID == task.id && $0.matchedTaskID != task.id
            }?.task
            : nil
        let suggestion = model.mergeSuggestions.first { $0.itemID == task.id }

        return VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            WorkTaskRow(
                task: task,
                typeScale: typeScale,
                scopedOrganization: model.manifest.filters.organization,
                now: now,
                isSelected: model.selectedItemID == task.id,
                isPinned: isPinned,
                isEmphasized: isEmphasized,
                counts: model.rolledUpItemCounts[task.id] ?? .zero,
                mergedCount: forest.members(of: task.id).count,
                hiddenSearchMatch: hiddenMatch,
                suggestion: suggestion,
                onAct: { model.act(taskID: task.id) },
                onDefer: { model.deferTask(taskID: task.id) },
                onForget: { model.forgetTask(taskID: task.id) },
                onFinish: { model.finishWork(taskID: task.id) },
                onReopen: { model.reopenTask(taskID: task.id) },
                onBindFolder: { openBindingEditor(for: task) },
                onDeleteIdea: { model.deleteLocalIdea(taskID: task.id) },
                onOpenItem: { model.openTask(task, preferCommentLink: false) },
                onOpenComment: { model.openTask(task, preferCommentLink: true) },
                onTogglePin: { model.togglePin(task.id) },
                onCopyLink: { copyLink(for: task) },
                onOpenMerge: { openMergePicker(for: task) },
                onOpenBundle: { openItemDrawer(task, kind: .bundle) },
                onOpenAgentActivity: { openItemDrawer(task, kind: .agent) },
                onOpenSuggestion: { suggestion in
                    openSuggestion(suggestion, for: task)
                }
            )

            expandedRowDrawers(for: task, now: now)
        }
        .id(task.id)
    }

    // MARK: - Deferred View

    private func deferredSection(tasks: [WorkTask], now: Date) -> some View {
        let visibleTasks = tasks.filter {
            AssignedItemFilters.matchesSearch($0, query: model.searchQuery)
        }

        return VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            drawerHeader(title: "Deferred", count: visibleTasks.count)

            Text("Wakes automatically on timer or any new comment.")
                .font(typeScale.meta)
                .foregroundStyle(.secondary)

            if visibleTasks.isEmpty {
                drawerEmptyState(
                    message: model.hasActiveSearch ? "No deferred items match your search." : "No deferred items."
                )
            } else {
                LazyVStack(spacing: GADHDTheme.Spacing.sm) {
                    ForEach(visibleTasks) { task in
                        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
                            DeferredTaskCard(
                                task: task,
                                typeScale: typeScale,
                                scopedOrganization: model.manifest.filters.organization,
                                now: now,
                                counts: model.rolledUpItemCounts[task.id] ?? .zero,
                                onActNow: { model.act(taskID: task.id) },
                                onForget: { model.forgetTask(taskID: task.id) },
                                onDone: { model.finishWork(taskID: task.id) },
                                onOpenItem: { model.openTask(task, preferCommentLink: false) },
                                onOpenAgentActivity: { openItemDrawer(task, kind: .agent) },
                                onOpenMerge: { openMergePicker(for: task) }
                            )
                            expandedRowDrawers(for: task, now: now)
                        }
                        .id(task.id)
                    }
                }
            }
        }
    }

    // MARK: - Forgotten Archive View

    private func forgottenSection(tasks: [WorkTask], now: Date) -> some View {
        let visibleTasks = tasks.filter {
            AssignedItemFilters.matchesSearch($0, query: model.searchQuery)
        }

        return VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            drawerHeader(title: "Forgotten", count: visibleTasks.count)

            Text("Hidden items stay silent on remote comments until restored.")
                .font(typeScale.meta)
                .foregroundStyle(.secondary)

            if visibleTasks.isEmpty {
                drawerEmptyState(
                    message: model.hasActiveSearch ? "No forgotten items match your search." : "No forgotten items."
                )
            } else {
                LazyVStack(spacing: GADHDTheme.Spacing.sm) {
                    ForEach(visibleTasks) { task in
                        ForgottenTaskCard(
                            task: task,
                            typeScale: typeScale,
                            scopedOrganization: model.manifest.filters.organization,
                            now: now,
                            onUnforget: { model.unforgetTask(taskID: task.id) },
                            onOpenItem: { model.openTask(task, preferCommentLink: false) }
                        )
                        .id(task.id)
                    }
                }
            }
        }
    }

    private func drawerHeader(title: String, count: Int) -> some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Text(verbatim: title)
                .font(typeScale.sectionHeading)
                .foregroundStyle(.secondary)

            Text(verbatim: String(count))
                .font(typeScale.meta)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()
        }
    }

    private func drawerEmptyState(message: String) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            Text(verbatim: message)
                .font(typeScale.rowTitle)
                .foregroundStyle(.primary)

            Button {
                activeSubView = .stream
            } label: {
                Label("Back to stream", systemImage: "arrow.uturn.backward")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .gadhdButtonChrome()
        }
        .padding(.vertical, GADHDTheme.Spacing.sm)
    }

    // MARK: - History View (100-Step Undo and Redo)

    private static let historyCurrentStateID = "history-current-state"

    /// The newest step is at the top. Steps above the marker are the steps to redo. Steps below it are the steps to undo.
    /// A click on a step moves the history to that step in one jump.
    /// The step buttons and the status strip stay pinned at the top while the list scrolls.
    private func historySection(proxy: ScrollViewProxy) -> some View {
        let history = model.undoHistory
        let cursor = history.cursor
        let rows = Array(history.entries.enumerated())

        return LazyVStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm, pinnedViews: [.sectionHeaders]) {
            Section {
                if rows.isEmpty {
                    Text(
                        verbatim: "No actions recorded yet. Every Act, Defer, Forget, Done, pin, or filter change appears here for \(String(history.capacity))-step undo and redo."
                    )
                    .font(typeScale.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, GADHDTheme.Spacing.sm)
                } else {
                    ForEach(rows[cursor...].reversed(), id: \.element.id) { index, entry in
                        HistoryEntryButton(
                            direction: .redo,
                            steps: index + 1 - cursor,
                            entry: entry,
                            typeScale: typeScale
                        ) {
                            model.jumpToHistoryCursor(index + 1)
                        }
                    }

                    HistoryCurrentMarker(cursor: cursor, typeScale: typeScale)
                        .id(Self.historyCurrentStateID)

                    ForEach(rows[..<cursor].reversed(), id: \.element.id) { index, entry in
                        HistoryEntryButton(
                            direction: .undo,
                            steps: cursor - index,
                            entry: entry,
                            typeScale: typeScale
                        ) {
                            model.jumpToHistoryCursor(index)
                        }
                    }

                    if cursor > 0 {
                        Button {
                            model.jumpToHistoryCursor(0)
                        } label: {
                            Label("Rewind to start (Step 0)", systemImage: "backward.end.fill")
                                .frame(maxWidth: .infinity)
                                .gadhdButtonLabel(typeScale.buttonLabel)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .gadhdButtonChrome()
                        .help("Undo every step and return to the first state")
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
                    historyControlBar(history: history)

                    historyStatusStrip(history: history)
                }
                .padding(.vertical, GADHDTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GADHDTheme.wellSurface)
            }
        }
        .onAppear {
            proxy.scrollTo(Self.historyCurrentStateID, anchor: .center)
        }
        .onChange(of: cursor) {
            proxy.scrollTo(Self.historyCurrentStateID, anchor: .center)
        }
    }

    private func historyControlBar(history: UndoHistoryEngine) -> some View {
        HStack(spacing: GADHDTheme.Spacing.md) {
            Button {
                model.undo()
            } label: {
                HistoryStepLabel(
                    title: "Step Back (Undo)",
                    detail: Self.stepCountText(history.undoCount),
                    systemImage: "arrow.left",
                    iconLeads: true,
                    typeScale: typeScale
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .gadhdButtonChrome()
            .disabled(!model.canUndo)
            .help(model.nextUndoSummary.map { "Undo: \($0) (⌘Z)" } ?? "Nothing to undo")

            Button {
                model.redo()
            } label: {
                HistoryStepLabel(
                    title: "Step Forward (Redo)",
                    detail: Self.stepCountText(history.redoCount),
                    systemImage: "arrow.right",
                    iconLeads: false,
                    typeScale: typeScale
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .gadhdButtonChrome()
            .disabled(!model.canRedo)
            .help(model.nextRedoSummary.map { "Redo: \($0) (⇧⌘Z)" } ?? "Nothing to redo")
        }
    }

    private func historyStatusStrip(history: UndoHistoryEngine) -> some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Text(verbatim: "Step \(String(history.cursor)) of \(String(history.entries.count))")
                .font(typeScale.sectionHeading)
                .foregroundStyle(.primary)

            Text(verbatim: "(\(String(history.capacity))-step undo history)")
                .font(typeScale.meta)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        .monospacedDigit()
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1)
        )
    }

    private static func stepCountText(_ count: Int) -> String {
        switch count {
        case 0:
            return "No steps"
        case 1:
            return "1 step"
        default:
            return "\(String(count)) steps"
        }
    }

    // MARK: - Empty State & Errors

    private var emptyQueueState: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            if model.isRefreshing {
                HStack(spacing: GADHDTheme.Spacing.md) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Sync in progress")
                        .font(typeScale.rowTitle)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, GADHDTheme.Spacing.xl)
            } else if model.hasSearchOrFilters {
                Text("No items match this view.")
                    .font(typeScale.focusTitle)

                Text("Clear the search or change the filters to see other items.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)

                Button {
                    model.clearFilters()
                } label: {
                    Text("Reset search and filters")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .gadhdButtonChrome()
            } else {
                Text("All clear for now.")
                    .font(typeScale.focusTitle)

                Text("Press ⌘N to add an idea. Refresh to get new items from GitHub and Azure DevOps.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)

                HStack(spacing: GADHDTheme.Spacing.sm) {
                    Button {
                        showsQuickIdea = true
                        focusTarget = .quickIdea
                    } label: {
                        Label("Add idea", systemImage: "plus")
                            .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(GADHDTheme.accent)
                    .gadhdButtonChrome(isProminent: true)

                    if model.hasConnectedRemoteSource {
                        Button {
                            model.refresh(userInitiated: true)
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                                .gadhdButtonLabel(typeScale.buttonLabel)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .gadhdButtonChrome()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, GADHDTheme.Spacing.lg)
    }

    private func storageErrorBanner(_ message: String) -> some View {
        GADHDNoticeBanner(tone: .error, message: message) {
            if model.requiresStateReset {
                Button {
                    openSettingsWindow()
                } label: {
                    Text("Settings")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .gadhdButtonChrome()
            } else {
                Button {
                    model.clearError()
                } label: {
                    Text("Dismiss")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .gadhdButtonChrome()
            }
        }
    }

    private var providerErrorBanners: some View {
        VStack(spacing: GADHDTheme.Spacing.sm) {
            ForEach(model.activeProviderBanners, id: \.id) { banner in
                GADHDNoticeBanner(
                    tone: .warning,
                    message: "\(banner.label): \(banner.message)"
                ) {
                    Button {
                        model.refresh(userInitiated: true)
                    } label: {
                        Text("Retry")
                            .gadhdButtonLabel(typeScale.buttonLabel)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .gadhdButtonChrome()
                }
            }
        }
    }

    // MARK: - Bottom Bar (Calm Daily Activity)

    private func bottomBar(now: Date) -> some View {
        let progress = GitHubTextFormatting.todayProgressText(summary: model.todaySummary)

        return HStack(spacing: GADHDTheme.Spacing.md) {
            statusText(now: now)

            Spacer(minLength: GADHDTheme.Spacing.sm)

            if !progress.isEmpty {
                Text(verbatim: progress)
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
            }

            Button {
                Task {
                    await model.flushPendingWrites()
                    NSApplication.shared.terminate(nil)
                }
            } label: {
                Label("Quit", systemImage: "power")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .gadhdButtonChrome()
            .fixedSize()
            .keyboardShortcut("q", modifiers: .command)
            .help("Quit GADHD (⌘Q)")
        }
        .padding(.horizontal, GADHDTheme.Spacing.lg)
        .frame(height: 48)
    }

    @ViewBuilder
    private func statusText(now: Date) -> some View {
        if model.isRefreshing {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Sync in progress")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }
        } else if case .failed(let message) = model.refreshState {
            HStack(spacing: GADHDTheme.Spacing.sm) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(GADHDTheme.error)
                Text(message)
                    .font(typeScale.meta)
                    .foregroundStyle(GADHDTheme.error)
                    .lineLimit(1)
            }
        } else if let updatedAt = model.lastUpdatedAt {
            Text(verbatim: "\(QueuePresentation.itemCountText(model.presentation.displayedItems.count)) · \(syncAgeText(updatedAt, now: now))")
                .font(typeScale.meta)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else {
            Text(verbatim: QueuePresentation.itemCountText(model.presentation.displayedItems.count))
                .font(typeScale.meta)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// `relativeAge` returns `now`, a short age such as `5m`, or a calendar date. Only a short age takes `ago`.
    private func syncAgeText(_ date: Date, now: Date) -> String {
        let age = GitHubTextFormatting.relativeAge(for: date, relativeTo: now)
        if let unit = age.last, "mhd".contains(unit) {
            return "Updated \(age) ago"
        }
        return "Updated \(age)"
    }

    // MARK: - Actions & Keyboard

    private func submitQuickIdea() {
        guard model.addLocalIdea(quickIdeaDraft) != nil else { return }
        quickIdeaDraft = ""
        showsQuickIdea = false
        focusTarget = .queue
    }

    private func handleEscape() -> KeyPress.Result {
        if mergePickerTaskID != nil {
            mergePickerTaskID = nil
            focusTarget = .queue
            return .handled
        }
        if openSuggestionPairKey != nil {
            openSuggestionPairKey = nil
            return .handled
        }
        if inlineDrawerTaskID != nil {
            inlineDrawerTaskID = nil
            return .handled
        }
        if showsQuickIdea {
            showsQuickIdea = false
            quickIdeaDraft = ""
            focusTarget = .queue
            return .handled
        }
        if focusTarget == .search {
            if !model.searchQuery.isEmpty {
                model.searchQuery = ""
            } else {
                focusTarget = .queue
            }
            return .handled
        }
        if bindingEditorTaskID != nil {
            closeBindingEditor()
            return .handled
        }
        if showsFilters {
            showsFilters = false
            return .handled
        }
        if activeSubView != .stream {
            activeSubView = .stream
            return .handled
        }
        return .ignored
    }

    private func moveSelection(
        _ direction: SelectionMoveDirection,
        in orderedItems: [WorkTask],
        proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        guard let nextID = model.presentation.nextSelection(
            from: model.selectedItemID,
            in: orderedItems,
            direction: direction
        ) else {
            return .ignored
        }
        model.selectedItemID = nextID
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
            proxy.scrollTo(nextID, anchor: .center)
        }
        return .handled
    }

    private func openSelectedItem(in orderedItems: [WorkTask]) -> KeyPress.Result {
        guard let selectedID = model.selectedItemID,
              let task = orderedItems.first(where: { $0.id == selectedID })
        else {
            return .ignored
        }
        model.openTask(task, preferCommentLink: task.attention != nil)
        return .handled
    }

    /// `W` or `A` acts, `D` defers, `F` forgets, and `P` pins the selected item. A command key keeps its own meaning.
    private func handleQueueKey(_ press: KeyPress, in items: [WorkTask]) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return .ignored
        }
        switch press.characters.lowercased() {
        case "p":
            return runOnSelectedItem(in: items) { model.togglePin($0.id) }
        case "w", "a":
            return runOnSelectedItem(in: items) { task in
                if task.lifecycle == .done {
                    model.reopenTask(taskID: task.id)
                } else {
                    model.act(taskID: task.id)
                }
            }
        case "d":
            return runOnSelectedItem(in: items, advancesSelection: true) { model.deferTask(taskID: $0.id) }
        case "f":
            return runOnSelectedItem(in: items, advancesSelection: true) { model.forgetTask(taskID: $0.id) }
        case "m":
            return runOnSelectedItem(in: items) { openMergePicker(for: $0) }
        default:
            return .ignored
        }
    }

    private func runOnSelectedItem(
        in items: [WorkTask],
        advancesSelection: Bool = false,
        _ action: (WorkTask) -> Void
    ) -> KeyPress.Result {
        guard let selectedID = model.selectedItemID,
              let task = items.first(where: { $0.id == selectedID })
        else {
            return .ignored
        }
        // The item leaves its row, so the selection moves to a neighbor and the next key press works at once.
        let nextSelectionID = advancesSelection ? neighborID(of: selectedID, in: items) : nil
        action(task)
        if let nextSelectionID {
            model.selectedItemID = nextSelectionID
        }
        return .handled
    }

    private func neighborID(of id: String, in items: [WorkTask]) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        if items.indices.contains(index + 1) {
            return items[index + 1].id
        }
        return index > 0 ? items[index - 1].id : nil
    }

    private func copyLink(for task: WorkTask) {
        guard let url = task.directCommentURL ?? task.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func openSettingsWindow() {
        if let presentation {
            presentation.showSettings()
            return
        }
        dismiss()
        NSApplication.shared.activate()
        openWindow(id: GADHDWindowID.settings)
    }

    private func openMergePicker(for task: WorkTask) {
        inlineDrawerTaskID = nil
        openSuggestionPairKey = nil
        model.selectedItemID = task.id
        mergePickerTaskID = task.id
    }

    private func openItemDrawer(_ task: WorkTask, kind: InlineItemDrawerKind) {
        mergePickerTaskID = nil
        openSuggestionPairKey = nil
        if inlineDrawerTaskID == task.id && inlineDrawerKind == kind {
            inlineDrawerTaskID = nil
            return
        }
        inlineDrawerTaskID = task.id
        inlineDrawerKind = kind
    }

    private func openSuggestion(_ suggestion: MergeSuggestion, for task: WorkTask) {
        inlineDrawerTaskID = nil
        mergePickerTaskID = nil
        model.selectedItemID = task.id
        openSuggestionPairKey = openSuggestionPairKey == suggestion.pairKey
            ? nil
            : suggestion.pairKey
    }
}

// MARK: - Tier 0: Acting Hero Card (With Inline Attention Alert)

private struct ActingHeroCard: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let scopedOrganization: String?
    let binding: WorkspaceBinding?
    let now: Date
    let counts: ItemCounts
    let mergedCount: Int
    let onDone: () -> Void
    let onDefer: () -> Void
    let onOpenItem: () -> Void
    let onOpenComment: () -> Void
    let onEditBinding: () -> Void
    let onOpenAgentActivity: () -> Void
    let onOpenBundle: () -> Void

    private static let returnToStreamHint = "Choose Act on another item to return this item to the stream."

    var body: some View {
        let style = ItemVisualStyle.style(for: task)

        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            statusRow

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(style.foreground)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        GitHubTextFormatting.displayTitle(
                            task.title,
                            bodyFont: typeScale.focusTitle,
                            codeFont: typeScale.focusCode
                        )
                    )
                    .foregroundStyle(.primary)
                    .lineLimit(3)

                    Text(verbatim: metadataLine)
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if mergedCount > 0 {
                        Button {
                            onOpenBundle()
                        } label: {
                            Text(verbatim: "+\(mergedCount) merged")
                                .font(typeScale.metaMedium)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(GADHDTheme.accent)
                        .accessibilityIdentifier("gadhd-merged-\(task.id)")
                    }

                    TaskActivityStampView(task: task, typeScale: typeScale, now: now)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let attention = task.attention {
                attentionAlert(attention)
            }

            actionRow
        }
        .padding(GADHDTheme.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.card, style: .continuous)
                .fill(GADHDTheme.cardSurface)
                .shadow(color: GADHDTheme.elevationShadow, radius: 3, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.card, style: .continuous)
                .strokeBorder(GADHDTheme.issueOpen, lineWidth: 2)
        )
    }

    private var statusRow: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            HStack(spacing: 6) {
                Circle()
                    .fill(GADHDTheme.issueOpen)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)

                Text("Acting")
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(GADHDTheme.issueOpen)

                Text(verbatim: "· \(GitHubTextFormatting.formatDuration(task.activeSessionSeconds(at: now)))")
                    .font(typeScale.metaMedium)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if task.sessionCount > 0 {
                    Text(verbatim: "· Total \(GitHubTextFormatting.formatDuration(task.elapsedWorkSeconds(at: now)))")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .lineLimit(1)
            .help(Self.returnToStreamHint)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Self.returnToStreamHint)

            Spacer(minLength: GADHDTheme.Spacing.sm)

            workspaceControl
        }
    }

    /// A bound folder shows its name. An unbound item shows `Bind folder`. Both open the same editor.
    @ViewBuilder
    private var workspaceControl: some View {
        if let folder = binding?.workspaceFolderURL {
            Button(action: onEditBinding) {
                Label(folder.lastPathComponent, systemImage: "folder.fill")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .gadhdButtonLabel(typeScale.metaMedium, tint: GADHDTheme.accent)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .gadhdButtonChrome(tint: GADHDTheme.accent)
            .frame(maxWidth: 240, alignment: .trailing)
            .help("Workspace folder: \(folder.path). Select to change it.")
            .accessibilityLabel("Workspace folder \(folder.lastPathComponent). Change it.")
        } else {
            Button(action: onEditBinding) {
                Label("Bind folder", systemImage: "folder.badge.plus")
                    .gadhdButtonLabel(typeScale.metaMedium)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .gadhdButtonChrome()
            .help("Choose a folder to open when you act on this item.")
            .accessibilityLabel("Bind a workspace folder")
        }
    }

    private func attentionAlert(_ attention: AttentionSignal) -> some View {
        HStack(alignment: .top, spacing: GADHDTheme.Spacing.sm) {
            Image(systemName: "text.bubble.fill")
                .font(.system(size: 14))
                .foregroundStyle(GADHDTheme.surgeAccent)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(verbatim: attentionText(attention))
                .font(typeScale.preview)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
        .padding(.horizontal, GADHDTheme.Spacing.md)
        .padding(.vertical, GADHDTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .fill(GADHDTheme.surgeAccent.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .strokeBorder(GADHDTheme.surgeAccent, lineWidth: 1)
        )
    }

    private func attentionText(_ attention: AttentionSignal) -> String {
        let hasActor = !attention.actorLogin.isEmpty
        if attention.preview.isEmpty {
            return hasActor ? "\(attention.kind.title) from \(attention.actorLogin)" : attention.kind.title
        }
        return hasActor ? "\(attention.actorLogin): \(attention.preview)" : attention.preview
    }

    /// One primary choice, one secondary choice, and two links. `UN-ACT` happens when you act on another item.
    private var actionRow: some View {
        let hasNewComment = task.attention != nil
        let commentTint = hasNewComment ? GADHDTheme.surgeAccent : nil

        return HStack(spacing: GADHDTheme.Spacing.sm) {
            Button(action: onDone) {
                Label("Done", systemImage: "checkmark")
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
            }
            .buttonStyle(.borderedProminent)
            .tint(GADHDTheme.accent)
            .gadhdButtonChrome(isProminent: true)
            .help("Mark this item done")

            Button(action: onDefer) {
                Label(countedTitle("Defer", counts.defer), systemImage: "clock.arrow.circlepath")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .gadhdButtonChrome()
            .help("Defer for later (D). It returns on a timer or when a new comment arrives.")
            .accessibilityLabel(countAccessibilityLabel("Defer", counts.defer))
            .accessibilityIdentifier("gadhd-defer-\(task.id)")

            if counts.agent > 0 {
                Button(action: onOpenAgentActivity) {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.circle")
                        Text(verbatim: "Agent \(counts.agent)")
                    }
                    .font(typeScale.metaMedium)
                }
                .buttonStyle(GADHDPillButtonStyle())
                .accessibilityLabel("Agent activity, \(counts.agent) events")
                .accessibilityIdentifier("gadhd-agent-count-\(task.id)")
            }

            if task.directCommentURL != nil {
                Button(action: onOpenComment) {
                    Label(hasNewComment ? "New comment" : "Comment", systemImage: "text.bubble")
                        .gadhdButtonLabel(typeScale.buttonLabel, tint: commentTint)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome(tint: commentTint)
                .help("Open the latest comment")
            }

            if task.url != nil {
                Button(action: onOpenItem) {
                    Label("Open", systemImage: "arrow.up.right")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Open this item in the browser")
            }
        }
        .controlSize(.large)
    }

    private var metadataLine: String {
        var parts = [task.sourceAndRepoText(scopedOrganization: scopedOrganization)]
        if task.source == .local {
            if !task.labels.isEmpty {
                parts.append(task.labels.prefix(2).map { "#\($0)" }.joined(separator: " "))
            }
        } else if let cue = GitHubTextFormatting.primaryCue(for: task) {
            parts.append(cue)
        }
        return parts.joined(separator: " · ")
    }

    private func countedTitle(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    private func countAccessibilityLabel(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title), \(count) times" : title
    }
}

// MARK: - Tier 1: Surged Activity Card (New PR or Issue Comment)

private struct SurgedActivityCard: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let scopedOrganization: String?
    let now: Date
    let isSelected: Bool
    let counts: ItemCounts
    let mergedCount: Int
    let onOpenComment: () -> Void
    let onOpenItem: () -> Void
    let onAct: () -> Void
    let onDefer: () -> Void
    let onForget: () -> Void
    let onDismissSurge: () -> Void
    let onOpenMerge: () -> Void
    let onOpenAgentActivity: () -> Void
    let onOpenBundle: () -> Void

    @State private var isHovered = false

    var body: some View {
        let style = ItemVisualStyle.style(for: task)
        let cardShape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.card, style: .continuous)

        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(style.foreground)
                    .frame(width: 22, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        GitHubTextFormatting.displayTitle(
                            task.title,
                            bodyFont: typeScale.rowTitle,
                            codeFont: typeScale.rowCode
                        )
                    )
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(verbatim: task.sourceAndRepoText(scopedOrganization: scopedOrganization))
                            .font(typeScale.meta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if task.lastMyActivityAt != nil || task.lastOtherActivityAt != nil {
                            Text(verbatim: "·")
                                .font(typeScale.meta)
                                .foregroundStyle(.tertiary)
                            TaskActivityStampView(task: task, typeScale: typeScale, now: now)
                        }
                    }

                    if let attention = task.attention {
                        Text(verbatim: commentPreview(for: attention))
                            .font(typeScale.preview)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                    }

                    if mergedCount > 0 {
                        Button(action: onOpenBundle) {
                            Text(verbatim: "+\(mergedCount) merged")
                                .font(typeScale.metaMedium)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(GADHDTheme.accent)
                        .accessibilityIdentifier("gadhd-merged-\(task.id)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            WrappingFlowLayout(
                horizontalSpacing: GADHDTheme.Spacing.sm,
                verticalSpacing: GADHDTheme.Spacing.sm
            ) {
                Button(action: onOpenComment) {
                    Label(
                        task.directCommentURL != nil ? "Open comment" : "Open item",
                        systemImage: task.directCommentURL != nil ? "text.bubble.fill" : "arrow.up.right"
                    )
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
                }
                .buttonStyle(.borderedProminent)
                .tint(GADHDTheme.surgeAccent)
                .gadhdButtonChrome(isProminent: true)
                .help("Open the comment and mark the activity as seen")

                Button(action: onAct) {
                    Label(countedTitle("Act", counts.act), systemImage: "play.fill")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Act and open context (A)")
                .accessibilityLabel(countAccessibilityLabel("Act", counts.act))
                .accessibilityIdentifier("gadhd-act-\(task.id)")

                Button(action: onDefer) {
                    Label(countedTitle("Defer", counts.defer), systemImage: "clock.arrow.circlepath")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Defer for later (D)")
                .accessibilityLabel(countAccessibilityLabel("Defer", counts.defer))
                .accessibilityIdentifier("gadhd-defer-\(task.id)")

                if counts.agent > 0 {
                    Button(action: onOpenAgentActivity) {
                        HStack(spacing: 5) {
                            Image(systemName: "person.crop.circle")
                            Text(verbatim: "Agent \(counts.agent)")
                        }
                        .font(typeScale.metaMedium)
                    }
                    .buttonStyle(GADHDPillButtonStyle())
                    .accessibilityLabel("Agent activity, \(counts.agent) events")
                    .accessibilityIdentifier("gadhd-agent-count-\(task.id)")
                }

                Button(action: onDismissSurge) {
                    Label("Seen", systemImage: "checkmark.circle")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Mark the activity as seen")

                Menu {
                    Button("Merge into…", systemImage: "arrow.triangle.merge") {
                        onOpenMerge()
                    }
                    if task.url != nil {
                        Button("Open in browser", systemImage: "arrow.up.right") {
                            onOpenItem()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 28, minHeight: GADHDTheme.buttonLabelHeight)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .accessibilityLabel("More actions for \(GitHubTextFormatting.plainTitle(task.title))")
                .accessibilityIdentifier("gadhd-more-\(task.id)")
            }
            .controlSize(.large)
        }
        .padding(GADHDTheme.Spacing.lg)
        .background(cardShape.fill(GADHDTheme.cardSurface))
        .overlay(cardShape.fill(isHovered ? GADHDTheme.hoverFill : Color.clear))
        .overlay(
            cardShape.strokeBorder(
                isSelected ? GADHDTheme.accent : GADHDTheme.surgeAccent,
                lineWidth: isSelected ? 2 : 1.5
            )
        )
        .contentShape(cardShape)
        .onHover { isHovered = $0 }
        .onTapGesture { onOpenComment() }
        .contextMenu {
            if task.directCommentURL != nil {
                Button("Open latest comment", systemImage: "text.bubble") { onOpenComment() }
            }
            if task.url != nil {
                Button("Open in browser", systemImage: "arrow.up.right") { onOpenItem() }
            }

            Divider()

            Button("Act (open context)", systemImage: "play.fill") { onAct() }
            Button("Defer for later", systemImage: "clock.arrow.circlepath") { onDefer() }
            Button("Forget (hide)", systemImage: "eye.slash") { onForget() }
            Button("Merge into…", systemImage: "arrow.triangle.merge") { onOpenMerge() }

            Divider()

            Button("Mark activity as seen", systemImage: "checkmark.circle") { onDismissSurge() }
        }
    }

    private func countedTitle(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    private func countAccessibilityLabel(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title), \(count) times" : title
    }

    private func commentPreview(for attention: AttentionSignal) -> String {
        let who = attention.actorLogin.isEmpty ? "" : "\(attention.actorLogin): "
        if !attention.preview.isEmpty {
            return "\(who)\(attention.preview)"
        }
        return "\(who)\(attention.kind.title) · \(GitHubTextFormatting.relativeAge(for: attention.occurredAt, relativeTo: now))"
    }
}

// MARK: - Tiers 2 and 3: Task Card (Bounded Card With an Always-Visible Action Bar)

struct WorkTaskRow: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let scopedOrganization: String?
    let now: Date
    let isSelected: Bool
    let isPinned: Bool
    let isEmphasized: Bool
    let counts: ItemCounts
    let mergedCount: Int
    let hiddenSearchMatch: WorkTask?
    let suggestion: MergeSuggestion?
    let onAct: () -> Void
    let onDefer: () -> Void
    let onForget: () -> Void
    let onFinish: () -> Void
    let onReopen: () -> Void
    let onBindFolder: () -> Void
    let onDeleteIdea: () -> Void
    let onOpenItem: () -> Void
    let onOpenComment: () -> Void
    let onTogglePin: () -> Void
    let onCopyLink: () -> Void
    let onOpenMerge: () -> Void
    let onOpenBundle: () -> Void
    let onOpenAgentActivity: () -> Void
    let onOpenSuggestion: (MergeSuggestion) -> Void

    @State private var isHovered = false

    var body: some View {
        let style = ItemVisualStyle.style(for: task)
        let cardShape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)

        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(style.foreground)
                    .frame(width: 22, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        GitHubTextFormatting.displayTitle(
                            task.title,
                            bodyFont: typeScale.rowTitle,
                            codeFont: typeScale.rowCode
                        )
                    )
                    .foregroundStyle(task.lifecycle == .done ? .secondary : .primary)
                    .strikethrough(task.lifecycle == .done, color: .secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let parent = task.parent {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(GADHDTheme.parentAccent)
                                .accessibilityHidden(true)
                            Text(verbatim: GitHubTextFormatting.plainTitle(parent.title))
                                .font(typeScale.meta)
                                .foregroundStyle(GADHDTheme.parentAccent)
                                .lineLimit(1)
                        }
                    }

                    metadataRow

                    if let hiddenSearchMatch {
                        Text(
                            verbatim: "\(GitHubTextFormatting.plainTitle(hiddenSearchMatch.title)) · Inside \(GitHubTextFormatting.plainTitle(task.title))"
                        )
                        .font(typeScale.meta)
                        .foregroundStyle(GADHDTheme.accent)
                        .lineLimit(1)
                        .accessibilityIdentifier("gadhd-inside-lead-\(task.id)")
                    }

                    if let suggestion {
                        Button {
                            onOpenSuggestion(suggestion)
                        } label: {
                            Text("1 match?")
                                .font(typeScale.metaMedium)
                        }
                        .buttonStyle(GADHDPillButtonStyle())
                        .accessibilityLabel("One possible merge match")
                        .accessibilityIdentifier("gadhd-merge-suggestion-\(task.id)")
                    }
                }
            }

            actionBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GADHDTheme.Spacing.md)
        .background(cardShape.fill(GADHDTheme.cardSurface))
        .overlay(cardShape.fill(isSelected ? GADHDTheme.accent.opacity(0.08) : (isHovered ? GADHDTheme.hoverFill : Color.clear)))
        .overlay(cardBorder(cardShape))
        .contentShape(cardShape)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("gadhd-item-row-\(task.id)")
        .onTapGesture {
            if task.url != nil {
                onOpenItem()
            } else {
                onAct()
            }
        }
        .contextMenu {
            if task.lifecycle == .done {
                Button("Reopen", systemImage: "arrow.uturn.backward") { onReopen() }
                Button("Forget (hide)", systemImage: "eye.slash") { onForget() }
            } else {
                Button("Act (open context)", systemImage: "play.fill") { onAct() }
                Button("Defer for later", systemImage: "clock.arrow.circlepath") { onDefer() }
                Button("Forget (hide)", systemImage: "eye.slash") { onForget() }
                Button("Mark done", systemImage: "checkmark.circle") { onFinish() }

                Divider()

                Button("Merge into…", systemImage: "arrow.triangle.merge") {
                    onOpenMerge()
                }
                Button("Bind workspace folder…", systemImage: "folder.badge.plus") { onBindFolder() }
                Button(isPinned ? "Unpin from Right Now" : "Pin to Right Now", systemImage: isPinned ? "pin.slash" : "pin") {
                    onTogglePin()
                }
            }

            if task.directCommentURL != nil || task.url != nil {
                Divider()
            }
            if task.directCommentURL != nil {
                Button("Open latest comment", systemImage: "text.bubble") { onOpenComment() }
            }
            if task.url != nil {
                Button("Open in browser", systemImage: "arrow.up.right") { onOpenItem() }
                Button("Copy link", systemImage: "doc.on.doc") { onCopyLink() }
            }

            if task.source == .local {
                Divider()
                Button("Delete idea", systemImage: "trash", role: .destructive) {
                    onDeleteIdea()
                }
            }
        }
    }

    // MARK: Metadata Line

    /// Repository and number, cue or tag, session time, and age.
    private var metadataRow: some View {
        HStack(spacing: 6) {
            Text(verbatim: task.sourceAndRepoText(scopedOrganization: scopedOrganization))
                .font(typeScale.meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if task.source == .local, let firstTag = task.labels.first {
                separatorDot
                Text(verbatim: "#\(firstTag)")
                    .font(typeScale.metaMedium)
                    .foregroundStyle(GADHDTheme.ideaAccent)
                    .lineLimit(1)
                    .layoutPriority(1)
            } else if let cue = GitHubTextFormatting.primaryCue(for: task) {
                separatorDot
                Text(verbatim: cue)
                    .font(typeScale.metaMedium)
                    .foregroundStyle(task.source == .azureDevOps ? GADHDTheme.adoAccent : .secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }

            if task.sessionCount > 0 {
                Text(verbatim: "· \(GitHubTextFormatting.formatDuration(task.totalWorkSeconds))")
                    .font(typeScale.meta)
                    .foregroundStyle(GADHDTheme.issueOpen)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
            }

            if task.lastMyActivityAt != nil || task.lastOtherActivityAt != nil {
                separatorDot
                TaskActivityStampView(task: task, typeScale: typeScale, now: now)
                    .layoutPriority(1)
            }

            if mergedCount > 0 {
                separatorDot
                Button {
                    onOpenBundle()
                } label: {
                    Text(verbatim: "+\(mergedCount) merged")
                        .font(typeScale.metaMedium)
                        .foregroundStyle(GADHDTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(mergedCount) merged items")
                .accessibilityIdentifier("gadhd-merged-\(task.id)")
            }

            Spacer(minLength: 0)
        }
    }

    private var separatorDot: some View {
        Text(verbatim: "·")
            .font(typeScale.meta)
            .foregroundStyle(.tertiary)
    }

    // MARK: Action Bar

    /// Open items offer `ACT`, `DEFER`, and `FORGET`. A done item offers `REOPEN` and `FORGET`.
    /// The bar is always visible, so the pointer needs no hover and travels straight down from the title.
    /// The three choices share one shape, size, and weight. Only the calm hue differs. None is red.
    private var actionBar: some View {
        WrappingFlowLayout(horizontalSpacing: GADHDTheme.Spacing.sm, verticalSpacing: GADHDTheme.Spacing.sm) {
            if task.lifecycle == .done {
                actionButton(
                    "Reopen",
                    systemImage: "arrow.uturn.backward",
                    tint: GADHDTheme.accent,
                    help: "Reopen this item (A)",
                    action: onReopen
                )
                actionButton(
                    "Forget",
                    systemImage: "eye.slash",
                    tint: GADHDTheme.forgottenAccent,
                    help: "Forget and hide (F)",
                    action: onForget
                )
            } else {
                actionButton(
                    countedTitle("Act", counts.act),
                    systemImage: "play.fill",
                    tint: GADHDTheme.accent,
                    help: "Act and open context (A)",
                    accessibilityLabel: countAccessibilityLabel("Act", counts.act),
                    accessibilityIdentifier: "gadhd-act-\(task.id)",
                    action: onAct
                )
                actionButton(
                    countedTitle("Defer", counts.defer),
                    systemImage: "clock.arrow.circlepath",
                    tint: GADHDTheme.deferredAccent,
                    help: "Defer for later (D)",
                    accessibilityLabel: countAccessibilityLabel("Defer", counts.defer),
                    accessibilityIdentifier: "gadhd-defer-\(task.id)",
                    action: onDefer
                )
                actionButton(
                    "Forget",
                    systemImage: "eye.slash",
                    tint: GADHDTheme.forgottenAccent,
                    help: "Forget and hide (F)",
                    action: onForget
                )
            }

            if counts.agent > 0 {
                Button {
                    onOpenAgentActivity()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.circle")
                        Text(verbatim: "Agent \(counts.agent)")
                    }
                    .font(typeScale.metaMedium)
                }
                .buttonStyle(GADHDPillButtonStyle())
                .help("Show agent activity")
                .accessibilityLabel("Agent activity, \(counts.agent) events")
                .accessibilityIdentifier("gadhd-agent-count-\(task.id)")
            }

            if task.directCommentURL != nil {
                actionButton(
                    "Comment",
                    systemImage: "text.bubble",
                    tint: nil,
                    help: commentTooltip,
                    action: onOpenComment
                )
            }

            if task.lifecycle != .done {
                actionButton(
                    isPinned ? "Pinned" : "Pin",
                    systemImage: isPinned ? "pin.fill" : "pin",
                    tint: isPinned ? GADHDTheme.accent : nil,
                    help: isPinned ? "Unpin from Right Now (P)" : "Pin to Right Now (P)",
                    action: onTogglePin
                )
            }

            Menu {
                Button("Merge into…", systemImage: "arrow.triangle.merge") {
                    onOpenMerge()
                }
                Button("Bind workspace folder…", systemImage: "folder.badge.plus") {
                    onBindFolder()
                }
                if task.url != nil {
                    Button("Open in browser", systemImage: "arrow.up.right") {
                        onOpenItem()
                    }
                    Button("Copy link", systemImage: "doc.on.doc") {
                        onCopyLink()
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(minWidth: 28, minHeight: GADHDTheme.buttonLabelHeight)
            }
            .buttonStyle(.bordered)
            .gadhdButtonChrome()
            .help("More actions")
            .accessibilityLabel("More actions for \(GitHubTextFormatting.plainTitle(task.title))")
            .accessibilityIdentifier("gadhd-more-\(task.id)")
        }
        .controlSize(.regular)
    }

    private func actionButton(
        _ title: String,
        systemImage: String,
        tint: Color?,
        help: String,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .gadhdButtonLabel(typeScale.buttonLabel, tint: tint)
        }
        .buttonStyle(.bordered)
        .gadhdButtonChrome(tint: tint)
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? title)
        .accessibilityIdentifier(accessibilityIdentifier ?? "")
    }

    private func countedTitle(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    private func countAccessibilityLabel(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title), \(count) times" : title
    }

    private var commentTooltip: String {
        if let activity = task.latestActivity, !activity.actorLogin.isEmpty {
            return "Open latest comment by \(activity.actorLogin)"
        }
        return "Open latest comment"
    }

    /// Selection wins over focus, so the keyboard position stays unmistakable.
    private func cardBorder(_ shape: RoundedRectangle) -> some View {
        shape.strokeBorder(
            isSelected || isEmphasized ? GADHDTheme.accent : GADHDTheme.crispBorder,
            lineWidth: isSelected ? 2 : (isEmphasized ? 1.5 : 1)
        )
    }
}

// MARK: - Deferred Item Card (Act Now, Forget, Done)

private struct DeferredTaskCard: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let scopedOrganization: String?
    let now: Date
    let counts: ItemCounts
    let onActNow: () -> Void
    let onForget: () -> Void
    let onDone: () -> Void
    let onOpenItem: () -> Void
    let onOpenAgentActivity: () -> Void
    let onOpenMerge: () -> Void

    @State private var isHovered = false

    var body: some View {
        let style = ItemVisualStyle.style(for: task)
        let cardShape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)

        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(style.foreground)
                    .frame(width: 22, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        GitHubTextFormatting.displayTitle(
                            task.title,
                            bodyFont: typeScale.rowTitle,
                            codeFont: typeScale.rowCode
                        )
                    )
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Text(verbatim: task.sourceAndRepoText(scopedOrganization: scopedOrganization))
                            .font(typeScale.meta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(verbatim: "·")
                            .font(typeScale.meta)
                            .foregroundStyle(.tertiary)

                        Text(verbatim: returnText)
                            .font(typeScale.metaMedium)
                            .foregroundStyle(GADHDTheme.deferredAccent)
                            .monospacedDigit()
                            .lineLimit(1)
                            .layoutPriority(1)
                    }

                    TaskActivityStampView(task: task, typeScale: typeScale, now: now)
                }
            }

            HStack(spacing: GADHDTheme.Spacing.sm) {
                Button(action: onActNow) {
                    Label(countedTitle("Act now", counts.act), systemImage: "play.fill")
                        .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
                }
                .buttonStyle(.borderedProminent)
                .tint(GADHDTheme.accent)
                .gadhdButtonChrome(isProminent: true)
                .help("Act and open context")
                .accessibilityLabel(countAccessibilityLabel("Act", counts.act))
                .accessibilityIdentifier("gadhd-act-\(task.id)")

                Button(action: onForget) {
                    Label("Forget", systemImage: "eye.slash")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Forget and hide")

                Button(action: onDone) {
                    Label("Done", systemImage: "checkmark")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Mark this item done")

                if counts.agent > 0 {
                Button(action: onOpenAgentActivity) {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.circle")
                        Text(verbatim: "Agent \(counts.agent)")
                    }
                    .font(typeScale.metaMedium)
                }
                .buttonStyle(GADHDPillButtonStyle())
                .accessibilityLabel("Agent activity, \(counts.agent) events")
                .accessibilityIdentifier("gadhd-agent-count-\(task.id)")
                }

                Menu {
                Button("Merge into…", systemImage: "arrow.triangle.merge") {
                    onOpenMerge()
                }
                } label: {
                Image(systemName: "ellipsis")
                    .frame(minWidth: 28, minHeight: GADHDTheme.buttonLabelHeight)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .accessibilityLabel("More actions for \(GitHubTextFormatting.plainTitle(task.title))")
                .accessibilityIdentifier("gadhd-more-\(task.id)")

                Spacer()
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GADHDTheme.Spacing.md)
        .background(cardShape.fill(GADHDTheme.cardSurface))
        .overlay(cardShape.fill(isHovered ? GADHDTheme.hoverFill : Color.clear))
        .overlay(cardShape.strokeBorder(GADHDTheme.crispBorder, lineWidth: 1))
        .contentShape(cardShape)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("gadhd-item-row-\(task.id)")
        .onTapGesture {
            if task.url != nil {
                onOpenItem()
            }
        }
    }

    /// An item migrated from an older version has no timer. It wakes on a new comment only.
    private var returnText: String {
        guard let deferUntil = task.deferUntil else {
            return "Waits for a new comment"
        }
        return GitHubTextFormatting.deferCountdown(until: deferUntil, relativeTo: now)
    }

    private func countedTitle(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    private func countAccessibilityLabel(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title), \(count) times" : title
    }
}

// MARK: - Forgotten Item Card (Unforget)

private struct ForgottenTaskCard: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let scopedOrganization: String?
    let now: Date
    let onUnforget: () -> Void
    let onOpenItem: () -> Void

    @State private var isHovered = false

    var body: some View {
        let style = ItemVisualStyle.style(for: task)
        let cardShape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)

        HStack(alignment: .center, spacing: 10) {
            Image(systemName: style.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(style.foreground)
                .frame(width: 22, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(
                    GitHubTextFormatting.displayTitle(
                        task.title,
                        bodyFont: typeScale.rowTitle,
                        codeFont: typeScale.rowCode
                    )
                )
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Text(verbatim: task.sourceAndRepoText(scopedOrganization: scopedOrganization))
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if task.remoteState != .open {
                        Text(verbatim: "·")
                            .font(typeScale.meta)
                            .foregroundStyle(.tertiary)

                        Text(verbatim: task.remoteState == .merged ? "Merged" : "Closed")
                            .font(typeScale.metaMedium)
                            .foregroundStyle(GADHDTheme.forgottenAccent)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }

                TaskActivityStampView(task: task, typeScale: typeScale, now: now)
            }

            Button(action: onUnforget) {
                Label("Unforget", systemImage: "arrow.uturn.backward")
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(GADHDTheme.accent)
            .gadhdButtonChrome(isProminent: true)
            .fixedSize()
            .help("Restore this item to the stream")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GADHDTheme.Spacing.md)
        .background(cardShape.fill(GADHDTheme.cardSurface))
        .overlay(cardShape.fill(isHovered ? GADHDTheme.hoverFill : Color.clear))
        .overlay(cardShape.strokeBorder(GADHDTheme.crispBorder, lineWidth: 1))
        .contentShape(cardShape)
        .onHover { isHovered = $0 }
        .onTapGesture {
            if task.url != nil {
                onOpenItem()
            }
        }
    }
}

// MARK: - History Step Controls

/// Two lines inside a large native button: the action and how many steps it can run.
private struct HistoryStepLabel: View {
    let title: String
    let detail: String
    let systemImage: String
    let iconLeads: Bool
    let typeScale: GADHDTypeScale

    var body: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            if iconLeads {
                icon
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(typeScale.buttonLabel)

                Text(verbatim: detail)
                    .font(typeScale.meta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if !iconLeads {
                icon
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .semibold))
            .accessibilityHidden(true)
    }
}

/// One step of the history as a large native button. A click moves the history to this step in one jump.
private struct HistoryEntryButton: View {
    enum Direction {
        case redo
        case undo
    }

    let direction: Direction
    let steps: Int
    let entry: UndoHistoryEntry
    let typeScale: GADHDTypeScale
    let action: () -> Void

    private var tint: Color {
        direction == .redo ? GADHDTheme.deferredAccent : GADHDTheme.forgottenAccent
    }

    private var badgeText: String {
        direction == .redo ? "Redo +\(String(steps))" : "Undo -\(String(steps))"
    }

    private var helpText: String {
        let stepWord = steps == 1 ? "step" : "steps"
        if direction == .redo {
            return "Go forward \(String(steps)) \(stepWord) to the state after this action"
        }
        return "Go back \(String(steps)) \(stepWord) to the state before this action"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: GADHDTheme.Spacing.md) {
                Text(verbatim: badgeText)
                    .font(typeScale.metaMedium)
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .padding(.horizontal, GADHDTheme.Spacing.sm)
                    .frame(minWidth: 84, minHeight: 26)
                    .background(
                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.tag, style: .continuous)
                            .fill(GADHDTheme.cardSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.tag, style: .continuous)
                            .strokeBorder(tint, lineWidth: 1.5)
                    )

                Text(verbatim: entry.summary)
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: GADHDTheme.Spacing.sm)

                Text(entry.timestamp, format: .dateTime.hour().minute().second())
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .gadhdButtonChrome()
        .help(helpText)
    }
}

/// The marker between the steps to redo and the steps to undo.
private struct HistoryCurrentMarker: View {
    let cursor: Int
    let typeScale: GADHDTypeScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)

        HStack(spacing: GADHDTheme.Spacing.sm) {
            Image(systemName: "circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(GADHDTheme.accent)
                .accessibilityHidden(true)

            Text("Current state")
                .font(typeScale.sectionHeading)
                .foregroundStyle(.primary)

            Spacer(minLength: GADHDTheme.Spacing.sm)

            Text(verbatim: "Step \(String(cursor))")
                .font(typeScale.metaMedium)
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(shape.fill(GADHDTheme.cardSurface))
        .overlay(shape.fill(GADHDTheme.accent.opacity(0.16)))
        .overlay(shape.strokeBorder(GADHDTheme.accent, lineWidth: 2))
        .accessibilityElement(children: .combine)
    }
}

private extension WorkTask {
    /// `ADO · repo #12`, `repo #12`, `Idea`, or the name of the source.
    func sourceAndRepoText(scopedOrganization: String?) -> String {
        if source == .local {
            return "Idea"
        }
        let prefix = source == .azureDevOps ? "ADO · " : ""
        if let repository {
            let short = GitHubTextFormatting.shortRepository(repository, scopedOrganization: scopedOrganization)
            if let number {
                return "\(prefix)\(short) \(GitHubTextFormatting.issueNumber(number))"
            }
            return "\(prefix)\(short)"
        }
        return source.title
    }
}

// MARK: - Workspace Binding Editor (Inline, Saved Only After You Confirm)

private struct WorkspaceBindingEditor: View {
    let task: WorkTask
    let existing: WorkspaceBinding?
    let typeScale: GADHDTypeScale
    let onSave: (WorkspaceBinding) -> Void
    let onRemove: (WorkspaceBindingScope) -> Void
    let onCancel: () -> Void

    @State private var folderURL: URL?
    @State private var terminalCommand: String
    @State private var usesRepositoryScope: Bool

    init(
        task: WorkTask,
        existing: WorkspaceBinding?,
        typeScale: GADHDTypeScale,
        onSave: @escaping (WorkspaceBinding) -> Void,
        onRemove: @escaping (WorkspaceBindingScope) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.task = task
        self.existing = existing
        self.typeScale = typeScale
        self.onSave = onSave
        self.onRemove = onRemove
        self.onCancel = onCancel
        self._folderURL = State(initialValue: existing?.workspaceFolderURL)
        self._terminalCommand = State(initialValue: existing?.terminalCommand ?? "")
        self._usesRepositoryScope = State(initialValue: existing?.scope.storageKind == "repository")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            header

            folderRow

            TextField("Terminal command (optional)", text: $terminalCommand)
                .textFieldStyle(.plain)
                .font(typeScale.rowCode)
                .padding(.horizontal, GADHDTheme.Spacing.md)
                .frame(height: 40)
                .background(fieldBackground)
                .overlay(fieldBorder)
                .accessibilityLabel("Terminal command, optional")

            if task.repositoryBindingKey != nil {
                GADHDSegmentedControl(
                    options: [false, true],
                    selection: $usesRepositoryScope,
                    fontSize: typeScale.buttonLabelSize,
                    accessibilityLabel: "Applies to"
                ) { appliesToRepository in
                    appliesToRepository ? "Repository" : "This item"
                }
                .controlSize(.large)
            }

            Text("When you act, GADHD opens the folder in VS Code and runs the command in Terminal.")
                .font(typeScale.meta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            actionRow
        }
        .padding(GADHDTheme.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1.5)
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: GADHDTheme.Spacing.sm) {
            Image(systemName: "folder.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(GADHDTheme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Workspace folder")
                    .font(typeScale.sectionHeading)
                    .foregroundStyle(.primary)

                Text(verbatim: GitHubTextFormatting.plainTitle(task.title))
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private var folderRow: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Text(verbatim: folderText)
                .font(typeScale.meta)
                .foregroundStyle(folderURL == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                chooseFolder()
            } label: {
                Text("Choose folder…")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .gadhdButtonChrome()
        }
        .padding(.leading, GADHDTheme.Spacing.md)
        .padding(.trailing, 4)
        .frame(minHeight: 40)
        .background(fieldBackground)
        .overlay(fieldBorder)
    }

    private var actionRow: some View {
        HStack(spacing: GADHDTheme.Spacing.sm) {
            Button {
                save()
            } label: {
                Text("Save")
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
            }
            .buttonStyle(.borderedProminent)
            .tint(GADHDTheme.accent)
            .gadhdButtonChrome(isProminent: true)
            .disabled(folderURL == nil)

            Button {
                onCancel()
            } label: {
                Text("Cancel")
                    .gadhdButtonLabel(typeScale.buttonLabel)
            }
            .buttonStyle(.bordered)
            .gadhdButtonChrome()

            Spacer()

            if let existing {
                Button {
                    onRemove(existing.scope)
                } label: {
                    Text("Remove")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
                .help("Remove the saved folder for this scope")
            }
        }
        .controlSize(.large)
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
            .fill(GADHDTheme.fieldSurface)
    }

    private var fieldBorder: some View {
        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
            .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1.5)
    }

    private var folderText: String {
        guard let folderURL else { return "No folder chosen" }
        return (folderURL.path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the project folder for this item."
        panel.directoryURL = folderURL
        NSApplication.shared.activate()
        if panel.runModal() == .OK, let url = panel.url {
            folderURL = url
        }
    }

    /// The folder and the command are saved only here, after you chose them.
    private func save() {
        guard let folderURL else { return }
        let scope: WorkspaceBindingScope
        if usesRepositoryScope, let key = task.repositoryBindingKey {
            scope = .repository(canonicalKey: key)
        } else {
            scope = .item(taskID: task.id)
        }
        let command = terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = existing?.scope == scope ? existing : nil
        onSave(
            WorkspaceBinding(
                scope: scope,
                webpageURL: previous?.webpageURL,
                workspaceFolderURL: folderURL,
                folderBookmarkData: nil,
                terminalCommand: command.isEmpty ? nil : command,
                confirmedAt: Date()
            )
        )
    }
}

// MARK: - Coarse Activity Stamps (mine / them) With Exact Hover Date & Time

private struct TaskActivityStampView: View {
    let task: WorkTask
    let typeScale: GADHDTypeScale
    let now: Date

    var body: some View {
        let myAt = task.lastMyActivityAt
        let otherAt = task.lastOtherActivityAt

        if myAt != nil || otherAt != nil {
            HStack(spacing: 0) {
                if let myAt {
                    Text(verbatim: "mine: \(GitHubTextFormatting.coarseActivityAge(for: myAt, relativeTo: now))")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .help("Your last activity: \(GitHubTextFormatting.exactDateTime(for: myAt))")
                }

                if myAt != nil && otherAt != nil {
                    Text(verbatim: ", ")
                        .font(typeScale.meta)
                        .foregroundStyle(.tertiary)
                }

                if let otherAt {
                    Text(verbatim: "them: \(GitHubTextFormatting.coarseActivityAge(for: otherAt, relativeTo: now))")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .help(otherTooltip(for: otherAt))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func otherTooltip(for date: Date) -> String {
        let formatted = GitHubTextFormatting.exactDateTime(for: date)
        if let actor = task.lastOtherActorLogin, !actor.isEmpty {
            return "Last activity by \(actor): \(formatted)"
        }
        return "Last activity by others: \(formatted)"
    }
}

// MARK: - Inline Progressive Filter Drawer (Includes Issue Type Picker)

private struct InlineFilterDrawer: View {
    let model: GADHDAppModel
    let typeScale: GADHDTypeScale
    @Binding var showsFilters: Bool

    var body: some View {
        let scopedLabels = QueuePresentation.scopedLabels(
            allItems: model.tasks,
            filters: model.manifest.filters
        )

        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
            GADHDSegmentedControl(
                options: WorkSourceFilter.allCases,
                selection: Binding(
                    get: { model.manifest.filters.source },
                    set: model.setSourceFilter
                ),
                fontSize: typeScale.buttonLabelSize,
                accessibilityLabel: "Source"
            ) { source in
                source.title
            }
            .controlSize(.large)

            HStack(spacing: GADHDTheme.Spacing.sm) {
                Picker(
                    "Show",
                    selection: Binding(
                        get: { model.manifest.filters.kind },
                        set: model.setKindFilter
                    )
                ) {
                    ForEach(AssignedItemKindFilter.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.large)

                Picker(
                    "Role",
                    selection: Binding(
                        get: { model.manifest.filters.role },
                        set: model.setRoleFilter
                    )
                ) {
                    ForEach(ParticipationRoleFilter.allCases, id: \.self) { role in
                        Text(role.title).tag(role)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.large)

                Picker(
                    "State",
                    selection: Binding(
                        get: { model.manifest.filters.state },
                        set: model.setState
                    )
                ) {
                    ForEach(AssignedItemState.allCases, id: \.self) { state in
                        Text(state.title).tag(state)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.large)
            }

            HStack(spacing: GADHDTheme.Spacing.sm) {
                if !model.availableOrganizations.isEmpty {
                    Picker(
                        "Org",
                        selection: Binding(
                            get: { model.manifest.filters.organization ?? "" },
                            set: { model.setOrganization($0.isEmpty ? nil : $0) }
                        )
                    ) {
                        Text("All orgs").tag("")
                        ForEach(model.availableOrganizations, id: \.self) { org in
                            Text(org).tag(org)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.large)
                }

                if !model.availableRepositories.isEmpty {
                    Picker(
                        "Repo",
                        selection: Binding(
                            get: { model.manifest.filters.repository ?? "" },
                            set: { model.setRepository($0.isEmpty ? nil : $0) }
                        )
                    ) {
                        Text("All repos").tag("")
                        ForEach(model.availableRepositories, id: \.self) { repo in
                            Text(
                                GitHubTextFormatting.shortRepository(
                                    repo,
                                    scopedOrganization: model.manifest.filters.organization
                                )
                            )
                            .tag(repo)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.large)
                }

                if !model.availableIssueTypes.isEmpty {
                    Picker(
                        "Type",
                        selection: Binding(
                            get: { model.manifest.filters.issueType ?? "" },
                            set: { model.setIssueType($0.isEmpty ? nil : $0) }
                        )
                    ) {
                        Text("All types").tag("")
                        ForEach(model.availableIssueTypes, id: \.self) { issueType in
                            Text(GitHubTextFormatting.displayLabel(issueType)).tag(issueType)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.large)
                }
            }

            if !scopedLabels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GADHDTheme.Spacing.sm) {
                        ForEach(scopedLabels.prefix(16), id: \.self) { label in
                            let selected = model.manifest.filters.labels.contains {
                                $0.caseInsensitiveCompare(label) == .orderedSame
                            }
                            Button {
                                model.setLabel(label, selected: !selected)
                            } label: {
                                Text(verbatim: GitHubTextFormatting.displayLabel(label))
                                    .font(typeScale.meta)
                                    .lineLimit(1)
                                    .foregroundStyle(selected ? GADHDTheme.accent : .primary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                                            .fill(GADHDTheme.cardSurface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                                            .fill(selected ? GADHDTheme.accent.opacity(0.16) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                                            .strokeBorder(
                                                selected ? GADHDTheme.accent : GADHDTheme.crispBorder,
                                                lineWidth: selected ? 1.5 : 1
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(1)
                }
            }

            HStack {
                if model.manifest.filters.activeCount > 0 {
                    Button {
                        model.clearFilters()
                    } label: {
                        Text("Reset filters")
                            .gadhdButtonLabel(typeScale.buttonLabel)
                    }
                    .buttonStyle(.bordered)
                    .gadhdButtonChrome()
                }
                Spacer()
                Button {
                    showsFilters = false
                } label: {
                    Text("Done")
                        .gadhdButtonLabel(typeScale.buttonLabel)
                }
                .buttonStyle(.bordered)
                .gadhdButtonChrome()
            }
            .controlSize(.large)
        }
        .padding(GADHDTheme.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(GADHDTheme.crispBorder, lineWidth: 1.5)
        )
    }
}

// MARK: - Onboarding View

private struct OnboardingConnectionView: View {
    let model: GADHDAppModel
    let typeScale: GADHDTypeScale
    let onCaptureIdea: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
                Text("Keep one calm list for all your work")
                    .font(typeScale.focusTitle)

                Text("See GitHub issues, pull requests, Azure DevOps pull requests, and your own ideas in one list. Act on one item at a time. Defer or forget the rest.")
                    .font(typeScale.preview)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
                Button {
                    model.connectFromGitHubCLI()
                } label: {
                    HStack(spacing: GADHDTheme.Spacing.sm) {
                        if model.isConnectingGitHub {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "terminal")
                        }
                        Text(model.isConnectingGitHub ? "Connection in progress" : "Connect GitHub CLI")
                    }
                    .frame(maxWidth: .infinity)
                    .gadhdButtonLabel(typeScale.buttonLabel, tint: GADHDTheme.onFillLabel)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(GADHDTheme.accent)
                .gadhdButtonChrome(isProminent: true)
                .disabled(model.isConnectingGitHub)

                HStack(spacing: GADHDTheme.Spacing.sm) {
                    Button {
                        onOpenSettings()
                    } label: {
                        Label("Connect Azure DevOps", systemImage: "square.stack.3d.up")
                            .frame(maxWidth: .infinity)
                            .gadhdButtonLabel(typeScale.buttonLabel)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .gadhdButtonChrome()

                    Button {
                        onCaptureIdea()
                    } label: {
                        Label("Add idea", systemImage: "lightbulb")
                            .frame(maxWidth: .infinity)
                            .gadhdButtonLabel(typeScale.buttonLabel)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .gadhdButtonChrome()
                }
            }

            if case .failed(let message) = model.githubConnectionState {
                GADHDNoticeBanner(tone: .error, message: message) {
                    Button {
                        model.connectFromGitHubCLI()
                    } label: {
                        Text("Try again")
                            .gadhdButtonLabel(typeScale.buttonLabel)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .gadhdButtonChrome()
                }
            }

            Spacer(minLength: 0)
        }
        .padding(GADHDTheme.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

