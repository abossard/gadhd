import AppKit
import SwiftUI

struct AgentsSettingsTab: View {
    let model: GADHDAppModel

    @State private var agentName = ""
    @State private var selectedScopes: Set<AgentScope> = [.read, .meta, .work]
    @State private var confirmLifecycle = false
    @State private var confirmMerge = false
    @State private var mintedToken: String?
    @State private var creationError: String?

    init(
        model: GADHDAppModel,
        initialMintedToken: String? = nil
    ) {
        self.model = model
        self._mintedToken = State(initialValue: initialMintedToken)
    }

    private var typeScale: GADHDTypeScale {
        GADHDTypeScale(preference: model.manifest.preferences.textSize)
    }

    var body: some View {
        Form {
            Section("API connection") {
                LabeledContent("Status") {
                    apiStatus
                }

                LabeledContent("MCP URL") {
                    Text(verbatim: mcpURL)
                        .font(typeScale.rowCode)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("gadhd-agents-mcp-url")
                }

                Toggle(
                    "Enable local API",
                    isOn: Binding(
                        get: { model.manifest.preferences.localAPIEnabled },
                        set: model.setLocalAPIEnabled
                    )
                )
                .accessibilityIdentifier("gadhd-agents-api-toggle")

                if model.apiListeningPort == nil {
                    Text("Agents need the local API. Turn it on before an agent connects.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Agents") {
                let activeAgents = model.agents.filter { !$0.isRevoked }
                    .sorted { $0.createdAt > $1.createdAt }
                if activeAgents.isEmpty {
                    Text("No agents can connect.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(activeAgents) { agent in
                        agentRow(agent)
                    }
                }
            }

            Section("Add agent") {
                TextField("Agent name", text: $agentName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("gadhd-agent-name-field")

                scopeToggle(
                    .read,
                    title: "Read",
                    explanation: "Let the agent read items and counts."
                )
                scopeToggle(
                    .meta,
                    title: "Meta",
                    explanation: "Let the agent attach item details."
                )
                scopeToggle(
                    .work,
                    title: "Work",
                    explanation: "Let the agent record work on an item."
                )
                scopeToggle(
                    .lifecycle,
                    title: "Lifecycle",
                    explanation: "Let the agent act, defer, finish, or restore items."
                )
                if selectedScopes.contains(.lifecycle) {
                    Toggle(
                        "Confirm in GADHD",
                        isOn: $confirmLifecycle
                    )
                    .accessibilityLabel("Confirm lifecycle actions in GADHD")
                    .accessibilityIdentifier("gadhd-agent-confirm-lifecycle")
                }
                scopeToggle(
                    .merge,
                    title: "Merge",
                    explanation: "Let the agent merge, release, or change the lead."
                )
                if selectedScopes.contains(.merge) {
                    Toggle(
                        "Confirm in GADHD",
                        isOn: $confirmMerge
                    )
                    .accessibilityLabel("Confirm merge actions in GADHD")
                    .accessibilityIdentifier("gadhd-agent-confirm-merge")
                }
                scopeToggle(
                    .undo,
                    title: "Undo",
                    explanation: "Let the agent undo or redo an app action."
                )

                if let creationError {
                    GADHDNoticeBanner(tone: .error, message: creationError)
                }

                HStack {
                    Spacer()
                    Button("Create") {
                        createAgent()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(agentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("gadhd-create-agent")
                }
            }

            if let mintedToken {
                tokenSection(token: mintedToken)
            }

            Section("Skill") {
                HStack {
                    Text("Copy the GADHD skill for an agent.")
                        .font(typeScale.meta)
                        .foregroundStyle(.secondary)
                    Spacer()
                    CopyButton(
                        title: "Copy skill",
                        text: skillText ?? "The GADHD skill is not in this app build."
                    )
                    .disabled(skillText == nil)
                    .accessibilityIdentifier("gadhd-copy-skill")
                }
            }

            Section("Recent agent activity") {
                let audit = model.agentAuditLog
                    .sorted { $0.time > $1.time }
                    .prefix(10)
                if audit.isEmpty {
                    Text("No agent actions yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(audit), id: \.stableID) { entry in
                        auditRow(entry)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            mintedToken = nil
        }
    }

    @ViewBuilder
    private var apiStatus: some View {
        if let port = model.apiListeningPort {
            GADHDStatusPill(
                text: "Ready on 127.0.0.1:\(port)",
                symbolName: "checkmark.circle.fill",
                tone: .success
            )
        } else if model.apiError != nil {
            GADHDStatusPill(
                text: "Not ready",
                symbolName: "exclamationmark.circle.fill",
                tone: .error
            )
        } else if model.manifest.preferences.localAPIEnabled {
            GADHDStatusPill(
                text: "Starting",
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

    private var mcpURL: String {
        let port = model.apiListeningPort.map(Int.init)
            ?? model.manifest.preferences.localAPIPort
        return "http://127.0.0.1:\(port)/mcp"
    }

    private func agentRow(_ agent: AgentGrant) -> some View {
        HStack(alignment: .top, spacing: GADHDTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: agent.name)
                    .font(typeScale.rowTitle)
                Text(verbatim: agent.scopes.map(\.rawValue).sorted().joined(separator: ", "))
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                Text(verbatim: lastUsedText(agent.lastUsedAt))
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Revoke", role: .destructive) {
                model.revokeAgent(id: agent.id)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("gadhd-revoke-agent-\(agent.id)")
        }
        .accessibilityIdentifier("gadhd-agent-row-\(agent.id)")
    }

    private func scopeToggle(
        _ scope: AgentScope,
        title: String,
        explanation: String
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { selectedScopes.contains(scope) },
                set: { isOn in
                    if isOn {
                        selectedScopes.insert(scope)
                    } else {
                        selectedScopes.remove(scope)
                    }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(explanation)
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("gadhd-agent-scope-\(scope.rawValue)")
    }

    private func tokenSection(token: String) -> some View {
        let snippets = AgentConnectionSnippets(token: token, url: mcpURL)
        return Section("Agent token") {
            Text("GADHD shows this token once.")
                .font(typeScale.metaMedium)

            Group {
                snippetBlock(title: "Token", text: token, copyIdentifier: "gadhd-copy-agent-token")
                snippetBlock(
                    title: "Copilot CLI",
                    text: snippets.copilotCLI,
                    copyIdentifier: "gadhd-copy-copilot-snippet"
                )
                snippetBlock(
                    title: "Claude Code",
                    text: snippets.claudeCode,
                    copyIdentifier: "gadhd-copy-claude-snippet"
                )
                snippetBlock(
                    title: "VS Code .vscode/mcp.json",
                    text: snippets.vscodeJSON,
                    copyIdentifier: "gadhd-copy-vscode-snippet"
                )
                snippetBlock(
                    title: "URL and header",
                    text: snippets.urlAndHeader,
                    copyIdentifier: "gadhd-copy-url-header"
                )
            }
            .accessibilityElement(children: .contain)

            HStack {
                Spacer()
                Button("Close token") {
                    mintedToken = nil
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("gadhd-close-agent-token")
            }
            .accessibilityIdentifier("gadhd-agent-token-section")
        }
    }

    private func snippetBlock(
        title: String,
        text: String,
        copyIdentifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
            HStack {
                Text(title)
                    .font(typeScale.metaMedium)
                Spacer()
                CopyButton(title: "Copy", text: text)
                    .accessibilityIdentifier(copyIdentifier)
            }
            Text(verbatim: text)
                .font(typeScale.rowCode)
                .textSelection(.enabled)
                .lineLimit(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(GADHDTheme.Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                        .fill(GADHDTheme.fieldSurface)
                )
        }
    }

    private func auditRow(_ entry: AgentAuditEntry) -> some View {
        let name = model.agents.first { $0.id == entry.agentID }?.name ?? entry.agentID
        let action = entry.tool.replacingOccurrences(of: "gadhd_", with: "")
            .replacingOccurrences(of: "_", with: " ")
        let itemText = entry.itemID.map { itemID in
            model.tasks.first { $0.id == itemID }
                .map { GitHubTextFormatting.plainTitle($0.title) }
                ?? itemID
        }
        return HStack(alignment: .top, spacing: GADHDTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(name) · \(action)")
                    .font(typeScale.metaMedium)
                    .lineLimit(1)
                Text(verbatim: "\(entry.outcome)\(itemText.map { " · \($0)" } ?? "")")
                    .font(typeScale.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
            Text(
                verbatim: GitHubTextFormatting.relativeAge(
                    for: entry.time,
                    relativeTo: Date()
                )
            )
            .font(typeScale.meta)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private func createAgent() {
        creationError = nil
        var confirmScopes = Set<AgentScope>()
        if confirmLifecycle, selectedScopes.contains(.lifecycle) {
            confirmScopes.insert(.lifecycle)
        }
        if confirmMerge, selectedScopes.contains(.merge) {
            confirmScopes.insert(.merge)
        }
        do {
            let minted = try model.mintAgent(
                name: agentName,
                scopes: selectedScopes,
                confirmScopes: confirmScopes
            )
            mintedToken = minted.token
            agentName = ""
        } catch {
            creationError = error.localizedDescription
        }
    }

    private func lastUsedText(_ date: Date?) -> String {
        guard let date else { return "Not used yet" }
        return "Last used \(GitHubTextFormatting.relativeAge(for: date, relativeTo: Date()))"
    }

    private var skillText: String? {
        let candidates = [
            Bundle.main.url(
                forResource: "SKILL",
                withExtension: "md",
                subdirectory: "Skill/gadhd"
            ),
            Bundle.main.url(
                forResource: "SKILL",
                withExtension: "md",
                subdirectory: "Resources/Skill/gadhd"
            ),
            Bundle.main.url(forResource: "SKILL", withExtension: "md")
        ]
        return candidates.compactMap { $0 }
            .lazy
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .first
    }
}

private extension AgentAuditEntry {
    var stableID: String {
        "\(time.timeIntervalSinceReferenceDate)-\(agentID)-\(tool)-\(itemID ?? "all")-\(outcome)"
    }
}
