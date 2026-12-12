import AppKit
import SwiftUI

enum SettingsTabID: String, CaseIterable, Identifiable, Hashable {
    case general
    case github
    case azureDevOps
    case agents
    case automation

    var id: Self { self }

    var title: String {
        switch self {
        case .general: return "General"
        case .github: return "GitHub"
        case .azureDevOps: return "Azure DevOps"
        case .agents: return "Agents"
        case .automation: return "Automation"
        }
    }
}

struct SettingsView: View {
    let model: GADHDAppModel
    @State private var selectedTab: SettingsTabID

    init(
        model: GADHDAppModel,
        initialTab: SettingsTabID = .general,
        initialAgentToken: String? = nil
    ) {
        self.model = model
        self._selectedTab = State(initialValue: initialTab)
        self.initialAgentToken = initialAgentToken
    }

    private let initialAgentToken: String?

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            GADHDSegmentedControl(
                options: SettingsTabID.allCases,
                selection: $selectedTab,
                fontSize: typeScale.buttonLabelSize,
                accessibilityLabel: "Settings section"
            ) { tab in
                tab.title
            }
            .controlSize(.large)
            .padding(.horizontal, GADHDTheme.Spacing.xl)
            .padding(.vertical, GADHDTheme.Spacing.lg)

            Divider()

            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsTab(model: model)
                case .github:
                    GitHubSettingsTab(model: model)
                case .azureDevOps:
                    AzureDevOpsSettingsTab(model: model)
                case .agents:
                    AgentsSettingsTab(
                        model: model,
                        initialMintedToken: initialAgentToken
                    )
                case .automation:
                    AutomationSettingsTab(model: model)
                }
            }
            .controlSize(.large)
        }
        .font(typeScale.formBody)
        .frame(width: 620)
        .background(GADHDTheme.windowSurface)
        .preferredColorScheme(model.manifest.preferences.appearance.colorScheme)
    }
}

private struct GeneralSettingsTab: View {
    let model: GADHDAppModel
    @State private var showsResetConfirmation = false

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        Form {
            Section("Comfort") {
                Picker(
                    "Appearance",
                    selection: Binding(
                        get: { model.manifest.preferences.appearance },
                        set: model.setAppearance
                    )
                ) {
                    ForEach(AppAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)

                Picker(
                    "Text size",
                    selection: Binding(
                        get: { model.manifest.preferences.textSize },
                        set: model.setTextSize
                    )
                ) {
                    ForEach(TextSizePreference.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Defer schedule") {
                Picker(
                    "Return window",
                    selection: Binding(
                        get: { currentDeferWindow },
                        set: { model.setDeferWindow(minHours: $0.minHours, maxHours: $0.maxHours) }
                    )
                ) {
                    ForEach(deferWindowOptions, id: \.self) { window in
                        Text(verbatim: window.title).tag(window)
                    }
                }
                .pickerStyle(.segmented)

                Text("A deferred item returns at a random time in this window. A new comment wakes it sooner.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }

            Section("Refresh") {
                Picker(
                    "Periodic refresh",
                    selection: Binding(
                        get: { model.manifest.preferences.refreshInterval },
                        set: model.setRefreshInterval
                    )
                ) {
                    ForEach(RefreshInterval.allCases, id: \.self) { interval in
                        Text(interval.title).tag(interval)
                    }
                }

                Text("GADHD also refreshes when you open the panel, if the last refresh is older than 30 seconds.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }

            todayProgressSection

            Section("Focus and stream") {
                LabeledContent("Active scope") {
                    Text(verbatim: model.manifest.filters.summary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                LabeledContent("Right Now") {
                    Text(verbatim: "\(String(model.pinnedItemCount)) of \(String(AppManifest.maxPinnedItems)) pinned")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button("Clear focus") {
                        model.clearFocus()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.pinnedItemCount == 0)

                    Spacer()

                    Button("Reset filters") {
                        model.clearFilters()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.hasSearchOrFilters)
                }
            }

            if model.requiresStateReset {
                Section("Saved settings") {
                    GADHDNoticeBanner(
                        tone: .error,
                        message: "GADHD kept the unreadable settings file.",
                        detail: model.manifestError
                    )

                    Button("Reset saved settings", role: .destructive) {
                        showsResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                }
            } else if let error = model.primaryStorageOrActionError {
                Section {
                    GADHDNoticeBanner(tone: .error, message: error) {
                        Button("Dismiss") {
                            model.clearError()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .alert(
            "Reset saved settings?",
            isPresented: $showsResetConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                Task { await model.resetSavedState() }
            }
        } message: {
            Text("GADHD will back up your settings and local task database (ideas, sessions, and workspace bindings), then reset both to a clean state.")
        }
    }

    private var currentDeferWindow: DeferWindow {
        DeferWindow(
            minHours: model.manifest.preferences.deferMinHours,
            maxHours: model.manifest.preferences.deferMaxHours
        )
    }

    private var deferWindowOptions: [DeferWindow] {
        DeferWindow.presets.contains(currentDeferWindow)
            ? DeferWindow.presets
            : DeferWindow.presets + [currentDeferWindow]
    }

    @ViewBuilder
    private var todayProgressSection: some View {
        let summary = model.todaySummary
        if summary.todaySessionCount > 0 || summary.todayTouchCount > 0 {
            Section("Today's progress") {
                if summary.todaySessionCount > 0 {
                    LabeledContent("Total worked") {
                        let count = summary.todaySessionCount
                        let sessionWord = count == 1 ? "session" : "sessions"
                        Text(verbatim: "\(GitHubTextFormatting.formatDuration(summary.todaySeconds)) (\(String(count)) \(sessionWord))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                if summary.todayTouchCount > 0 {
                    LabeledContent("Touches") {
                        let total = String(summary.todayTouchCount)
                        let breakdown = touchBreakdownText(summary.touchBreakdown)
                        Text(verbatim: breakdown.isEmpty ? total : "\(total) (\(breakdown))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                if !summary.topTags.isEmpty {
                    LabeledContent("By tag") {
                        Text(
                            verbatim: summary.topTags
                                .prefix(4)
                                .map { "#\(GitHubTextFormatting.displayLabel($0.name)) \(GitHubTextFormatting.formatDuration($0.seconds))" }
                                .joined(separator: " · ")
                        )
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    }
                }

                if !summary.topPeople.isEmpty {
                    LabeledContent("By person") {
                        Text(
                            verbatim: summary.topPeople
                                .prefix(4)
                                .map { "@\($0.name) \(GitHubTextFormatting.formatDuration($0.seconds))" }
                                .joined(separator: " · ")
                        )
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    /// Every touch is one explicit choice, so each kind counts the same. The result reads like `2 act · 1 defer · 1 done`.
    private func touchBreakdownText(_ breakdown: [String: Int]) -> String {
        let kinds = [
            ("act", "act"),
            ("un_act", "un-act"),
            ("defer", "defer"),
            ("forget", "forget"),
            ("unforget", "unforget"),
            ("done", "done"),
            ("reopen", "reopen")
        ]
        return kinds
            .compactMap { key, label in
                guard let count = breakdown[key], count > 0 else { return nil }
                return "\(String(count)) \(label)"
            }
            .joined(separator: " · ")
    }
}

/// One option of the defer schedule. A saved window that matches no preset shows as an extra option.
private struct DeferWindow: Hashable {
    let minHours: Int
    let maxHours: Int

    static let presets = [
        DeferWindow(minHours: 4, maxHours: 12),
        DeferWindow(minHours: 18, maxHours: 48),
        DeferWindow(minHours: 24, maxHours: 72)
    ]

    var title: String {
        "\(String(minHours))–\(String(maxHours))h"
    }
}

private struct GitHubSettingsTab: View {
    let model: GADHDAppModel

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        Form {
            if let account = model.githubAccount {
                Section("Connected account") {
                    HStack(spacing: GADHDTheme.Spacing.md) {
                        Text(verbatim: String(account.login.prefix(1)).uppercased())
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(GADHDTheme.accent)
                            .frame(width: 40, height: 40)
                            .background(
                                Circle()
                                    .fill(GADHDTheme.cardSurface)
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
                            )
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "@\(account.login)")
                                .font(typeScale.rowTitle)
                            Text("Connected through GitHub CLI")
                                .font(typeScale.meta)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        GADHDStatusPill(
                            text: "Connected",
                            symbolName: "checkmark.circle.fill",
                            tone: .success
                        )
                    }

                    LabeledContent("Token storage", value: "macOS Keychain")

                    HStack {
                        Button("Refresh from GitHub CLI") {
                            model.reconnectFromGitHubCLI()
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isConnectingGitHub)

                        Spacer()

                        Button("Sign out", role: .destructive) {
                            model.signOutGitHub()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Section {
                    if account.organizations.isEmpty {
                        GADHDNoticeBanner(
                            tone: .warning,
                            message: "No organizations returned.",
                            detail: "Fine-grained tokens may cover only one owner."
                        )
                    } else {
                        WrappingFlowLayout(horizontalSpacing: GADHDTheme.Spacing.sm, verticalSpacing: GADHDTheme.Spacing.sm) {
                            ForEach(account.organizations, id: \.self) { organization in
                                organizationChip(organization)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("Organizations")
                        Spacer()
                        Text(verbatim: String(account.organizations.count))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section("GitHub account") {
                    Text("GADHD uses your active GitHub CLI account.")
                    Text("Run gh auth login in Terminal if GitHub CLI is not signed in.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)

                    Button("Use GitHub CLI account") {
                        model.connectFromGitHubCLI()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isConnectingGitHub)
                }
            }

            githubFeedback
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var githubFeedback: some View {
        switch model.githubConnectionState {
        case .connecting:
            Section {
                HStack(spacing: GADHDTheme.Spacing.sm) {
                    ProgressView().controlSize(.regular)
                    Text("Connection in progress")
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section {
                GADHDNoticeBanner(tone: .error, message: message) {
                    Button("Try again") {
                        model.connectFromGitHubCLI()
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .idle, .connected:
            EmptyView()
        }
    }

    private func organizationChip(_ name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
        return Text(verbatim: name)
            .font(typeScale.meta)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(shape.fill(GADHDTheme.cardSurface))
            .overlay(shape.strokeBorder(GADHDTheme.crispBorder, lineWidth: 1))
    }
}

private struct AzureDevOpsSettingsTab: View {
    let model: GADHDAppModel

    @State private var organizationInput = ""
    @State private var tenantInput = ""
    @State private var includeTeamReviews = false
    @State private var discoveredOrgs: [String: String] = [:]

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        Form {
            Section("Connected organizations") {
                if model.adoOrganizations.isEmpty {
                    Text("No Azure DevOps organizations connected yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.adoOrganizations) { org in
                        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: org.organization)
                                        .font(typeScale.rowTitle)
                                    Text(verbatim: org.displayName ?? org.uniqueName ?? "Signed in via Azure CLI")
                                        .font(typeScale.meta)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Remove", role: .destructive) {
                                    model.removeAzureDevOpsOrganization(org.id)
                                }
                                .buttonStyle(.bordered)
                            }

                            Toggle(
                                "Include team reviewer assignments",
                                isOn: Binding(
                                    get: { org.includeTeamReviews },
                                    set: { model.setADOTeamReviews(organizationID: org.id, enabled: $0) }
                                )
                            )
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !suggestedUnconnectedOrgs.isEmpty {
                Section("Detected from local Git config") {
                    WrappingFlowLayout(horizontalSpacing: GADHDTheme.Spacing.sm, verticalSpacing: GADHDTheme.Spacing.sm) {
                        ForEach(suggestedUnconnectedOrgs, id: \.self) { orgName in
                            Button {
                                model.connectAzureDevOpsOrganization(
                                    orgName,
                                    tenantID: discoveredOrgs[orgName],
                                    includeTeamReviews: false
                                )
                            } label: {
                                Label("Connect \(orgName)", systemImage: "plus.circle.fill")
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.isConnectingADO)
                        }
                    }
                }
            }

            Section("Add organization") {
                TextField("Organization name or dev.azure.com URL", text: $organizationInput)
                    .textFieldStyle(.roundedBorder)

                TextField("Entra tenant ID (optional, auto-discovered)", text: $tenantInput)
                    .textFieldStyle(.roundedBorder)

                Toggle("Include team reviewer assignments", isOn: $includeTeamReviews)

                HStack {
                    Text("Uses your Azure CLI sign-in (az login). Never changes your active subscription.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button("Connect") {
                        let org = organizationInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        let tenant = tenantInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.connectAzureDevOpsOrganization(
                            org,
                            tenantID: tenant.isEmpty ? nil : tenant,
                            includeTeamReviews: includeTeamReviews
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        organizationInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.isConnectingADO
                    )
                }
            }

            adoFeedback
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            discoveredOrgs = await model.discoveredLocalADOOrgs()
        }
        .onChange(of: model.adoConnectionState) { _, newState in
            if newState == .connected {
                organizationInput = ""
                tenantInput = ""
            }
        }
    }

    private var suggestedUnconnectedOrgs: [String] {
        let connected = Set(model.adoOrganizations.map { $0.organization.lowercased() })
        return discoveredOrgs.keys
            .filter { !connected.contains($0.lowercased()) }
            .sorted()
    }

    @ViewBuilder
    private var adoFeedback: some View {
        switch model.adoConnectionState {
        case .connecting:
            Section {
                HStack(spacing: GADHDTheme.Spacing.sm) {
                    ProgressView().controlSize(.regular)
                    Text("Connection in progress")
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section {
                GADHDNoticeBanner(tone: .error, message: message)
            }
        case .idle, .connected:
            EmptyView()
        }
    }
}

private struct AutomationSettingsTab: View {
    let model: GADHDAppModel

    @State private var portText: String
    @FocusState private var isPortFocused: Bool

    init(model: GADHDAppModel) {
        self.model = model
        self._portText = State(initialValue: String(model.manifest.preferences.localAPIPort))
    }

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        Form {
            Section("Local event API") {
                Toggle(
                    "Enable local event API",
                    isOn: Binding(
                        get: { model.manifest.preferences.localAPIEnabled },
                        set: model.setLocalAPIEnabled
                    )
                )

                LabeledContent("Port") {
                    TextField("Port", text: $portText)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 90)
                        .focused($isPortFocused)
                        .onSubmit(commitPort)
                        .accessibilityLabel("API port")
                }

                LabeledContent("Status") {
                    apiStatusPill
                }

                if let error = model.apiError {
                    GADHDNoticeBanner(tone: .error, message: error)
                }

                Text("Any program on this Mac can send events. Turn the API off when you do not need it.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }

            Section("Send an event") {
                Text("Run this command in Terminal to add an idea.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)

                monospacedBlock(curlSnippet)

                HStack {
                    CopyButton(title: "Copy command", text: curlSnippet)
                    Spacer()
                }
            }

            Section("Active database") {
                monospacedBlock(databasePathText)

                HStack {
                    CopyButton(title: "Copy path", text: model.activeDatabasePath)
                        .disabled(model.activeDatabasePath.isEmpty)
                    Spacer()
                }

                Text("Use the --db-path launch option to open another database file.")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }

            Section("Workspace bindings") {
                if model.workspaceBindings.isEmpty {
                    Text("No workspace folders saved yet.")
                        .foregroundStyle(.secondary)
                    Text("Choose Bind folder on an item that you act on.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.md) {
                            ForEach(model.workspaceBindings, id: \.scope) { binding in
                                bindingRow(binding)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: isPortFocused) { _, isFocused in
            if !isFocused {
                commitPort()
            }
        }
        .onChange(of: model.manifest.preferences.localAPIPort) { _, port in
            portText = String(port)
        }
    }

    // MARK: - Local API

    @ViewBuilder
    private var apiStatusPill: some View {
        if let port = model.apiListeningPort {
            GADHDStatusPill(
                text: "Listening on 127.0.0.1:\(String(port))",
                symbolName: "checkmark.circle.fill",
                tone: .success
            )
        } else if model.apiError != nil {
            GADHDStatusPill(
                text: "Not running",
                symbolName: "exclamationmark.circle.fill",
                tone: .error
            )
        } else if model.manifest.preferences.localAPIEnabled {
            GADHDStatusPill(
                text: "Starting…",
                symbolName: "ellipsis.circle.fill",
                tone: .info
            )
        } else {
            GADHDStatusPill(
                text: "Off",
                symbolName: "circle.slash",
                tone: .neutral
            )
        }
    }

    /// The listening port wins over the saved port, so the command works when a launch option changed it.
    private var curlSnippet: String {
        let port = model.apiListeningPort.map { Int($0) } ?? model.manifest.preferences.localAPIPort
        return """
        curl -X POST http://127.0.0.1:\(String(port))/v1/signals \\
          -H 'Content-Type: application/json' \\
          -d '{"type":"upsert","title":"Call the dentist","labels":["errand"]}'
        """
    }

    /// An invalid port reverts to the saved port. The model shows the reason in `apiError`.
    private func commitPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let port = Int(trimmed), port != model.manifest.preferences.localAPIPort {
            model.setLocalAPIPort(port)
        }
        portText = String(model.manifest.preferences.localAPIPort)
    }

    // MARK: - Database

    private var databasePathText: String {
        model.activeDatabasePath.isEmpty ? "Not loaded yet" : model.activeDatabasePath
    }

    private func monospacedBlock(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
        return Text(verbatim: text)
            .font(typeScale.rowCode)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(GADHDTheme.Spacing.md)
            .background(shape.fill(GADHDTheme.fieldSurface))
            .overlay(shape.strokeBorder(GADHDTheme.crispBorder, lineWidth: 1))
    }

    // MARK: - Workspace Bindings

    private func bindingRow(_ binding: WorkspaceBinding) -> some View {
        HStack(alignment: .top, spacing: GADHDTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: bindingName(binding.scope))
                    .font(typeScale.rowTitle)
                    .lineLimit(1)

                if let folder = binding.workspaceFolderURL {
                    let displayPath = (folder.path as NSString).abbreviatingWithTildeInPath
                    Text(verbatim: "\(bindingScopeLabel(binding.scope)) · \(displayPath)")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                } else {
                    Text(verbatim: bindingScopeLabel(binding.scope))
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                }

                if let command = binding.terminalCommand, !command.isEmpty {
                    Text(verbatim: command)
                        .font(typeScale.rowCode)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: GADHDTheme.Spacing.sm)

            Button("Remove") {
                model.deleteWorkspaceBinding(scope: binding.scope)
            }
            .buttonStyle(.bordered)
        }
    }

    private func bindingName(_ scope: WorkspaceBindingScope) -> String {
        switch scope {
        case .item(let taskID):
            return model.tasks.first { $0.id == taskID }.map { GitHubTextFormatting.plainTitle($0.title) } ?? "Unknown item"
        case .repository(let canonicalKey):
            return canonicalKey.split(separator: ":", maxSplits: 1).last.map(String.init) ?? canonicalKey
        }
    }

    private func bindingScopeLabel(_ scope: WorkspaceBindingScope) -> String {
        switch scope {
        case .item:
            return "This item"
        case .repository:
            return "Repository"
        }
    }
}

/// Copies text and shows `Copied` for two seconds.
struct CopyButton: View {
    let title: String
    let text: String

    @State private var didCopy = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            didCopy = true
        } label: {
            Label(didCopy ? "Copied" : title, systemImage: didCopy ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}
