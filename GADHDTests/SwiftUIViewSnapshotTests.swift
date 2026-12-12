import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GADHD

@Suite("B2 SwiftUI snapshots")
@MainActor
struct SwiftUIViewSnapshotTests {
    @Test(arguments: SnapshotAppearance.allCases)
    func rendersMergeAndAgentSurfaces(_ appearance: SnapshotAppearance) async throws {
        let fixture = try await makeFixture(appearance: appearance)
        #expect(
            fixture.model.rolledUpItemCounts[fixture.lead.id]
                == ItemCounts(
                    act: 3,
                    defer: 2,
                    agent: 5
                )
        )
        #expect(
            Set(fixture.model.presentation.displayedItems.map(\.id))
                == Set([fixture.lead.id, fixture.candidate.id])
        )
        #expect(fixture.model.mergeSuggestions.count == 1)
        #expect(fixture.model.pendingAgentActions.count == 1)
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        try render(
            "collapsed-lead-\(appearance.rawValue)",
            width: 400,
            appearance: appearance,
            root: root
        ) {
            fixture.row(
                for: fixture.lead,
                suggestion: nil
            )
        }

        try render(
            "expanded-bundle-\(appearance.rawValue)",
            width: 400,
            appearance: appearance,
            root: root
        ) {
            MergeBundleDrawer(
                lead: fixture.lead,
                members: fixture.members,
                counts: fixture.model.itemCounts,
                now: fixture.now,
                onMakeLead: { _ in },
                onRelease: { _ in }
            )
        }

        try renderHostingView(
            "merge-picker-\(appearance.rawValue)",
            width: 400,
            height: 300,
            appearance: appearance,
            root: root
        ) {
            MergePicker(
                source: fixture.candidate,
                targets: fixture.model.mergeTargets(for: fixture.candidate.id),
                onMerge: { _ in },
                onCancel: {}
            )
        }

        try render(
            "merge-suggestion-\(appearance.rawValue)",
            width: 400,
            appearance: appearance,
            root: root
        ) {
            let suggestion = try #require(
                fixture.model.mergeSuggestions.first {
                    $0.itemID == fixture.candidate.id
                }
            )
            VStack(alignment: .leading, spacing: GADHDTheme.Spacing.sm) {
                fixture.row(
                    for: fixture.candidate,
                    suggestion: suggestion
                )
                MergeSuggestionDrawer(
                    suggestion: suggestion,
                    item: fixture.candidate,
                    lead: fixture.lead,
                    onMerge: {},
                    onDismiss: {}
                )
            }
        }

        try render(
            "pending-agent-\(appearance.rawValue)",
            width: 400,
            appearance: appearance,
            root: root
        ) {
            PendingAgentActionStrip(
                model: fixture.model,
                action: try #require(fixture.model.pendingAgentActions.first)
            )
        }

        fixture.model.merge(
            taskID: fixture.candidate.id,
            into: fixture.lead.id,
            at: fixture.now
        )
        let notice = try #require(fixture.model.mergeUndoNotice)
        try render(
            "undo-strip-\(appearance.rawValue)",
            width: 400,
            appearance: appearance,
            root: root
        ) {
            MergeUndoStrip(
                notice: notice,
                onUndo: {},
                onDismiss: {}
            )
        }

        try renderHostingView(
            "agents-settings-\(appearance.rawValue)",
            width: 620,
            height: 2_200,
            appearance: appearance,
            root: root
        ) {
            SettingsView(
                model: fixture.model,
                initialTab: .agents,
                initialAgentToken: fixture.token
            )
        }

        await fixture.model.flushPendingWrites()
    }

    private func render<V: View>(
        _ name: String,
        width: CGFloat,
        appearance: SnapshotAppearance,
        root: URL,
        @ViewBuilder content: () throws -> V
    ) throws {
        let view = try content()
        let renderer = ImageRenderer(
            content: view
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.colorScheme, appearance.colorScheme)
                .background(GADHDTheme.windowSurface)
        )
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        guard let image = renderer.cgImage else {
            throw SnapshotRenderError.noImage(name)
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(
            using: .png,
            properties: [:]
        ) else {
            throw SnapshotRenderError.noPNG(name)
        }
        try data.write(
            to: root.appendingPathComponent("\(name).png"),
            options: .atomic
        )
    }

    private func renderHostingView<V: View>(
        _ name: String,
        width: CGFloat,
        height: CGFloat,
        appearance: SnapshotAppearance,
        root: URL,
        @ViewBuilder content: () throws -> V
    ) throws {
        let hosting = NSHostingView(
            rootView: try content()
                .frame(width: width, height: height, alignment: .topLeading)
                .environment(\.colorScheme, appearance.colorScheme)
                .background(GADHDTheme.windowSurface)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(
            named: appearance == .dark ? .darkAqua : .aqua
        )
        hosting.layoutSubtreeIfNeeded()

        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * 2),
            pixelsHigh: Int(height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw SnapshotRenderError.noImage(name)
        }
        bitmap.size = NSSize(width: width, height: height)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw SnapshotRenderError.noImage(name)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        hosting.displayIgnoringOpacity(hosting.bounds, in: context)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(
            using: .png,
            properties: [:]
        ) else {
            throw SnapshotRenderError.noPNG(name)
        }
        try data.write(
            to: root.appendingPathComponent("\(name).png"),
            options: .atomic
        )
    }

    private func makeFixture(
        appearance: SnapshotAppearance
    ) async throws -> SnapshotFixture {
        let now = Date()
        let store = try makeMemoryGraphStore()
        let registry = AgentRegistry(randomBytes: { count in
            Array(repeating: UInt8(17), count: count)
        })
        let minted = try registry.mint(
            name: "Claude",
            scopes: [.read, .meta, .work, .lifecycle, .merge],
            confirmScopes: [.merge],
            now: now.addingTimeInterval(-3_600)
        )
        var preferences = AppPreferences.initial
        preferences.appearance = appearance.appAppearance
        preferences.localAPIEnabled = false
        let manifest = AppManifest(
            preferences: preferences,
            agents: [minted.grant]
        )

        var lead = testWorkTask(
            id: "github:issue-71",
            source: .github,
            kind: .issue,
            owner: "acme",
            repoName: "gadhd",
            number: 71,
            title: "Record agent work on one item",
            updatedAt: now.addingTimeInterval(-600)
        )
        lead.createdAt = now.addingTimeInterval(-86_400)
        lead.rankTimestamp = now.addingTimeInterval(30)

        var idea = AutodoStateMachine.createLocalIdea(
            title: "Record agent work as an idea",
            at: now.addingTimeInterval(-172_800),
            id: "local:idea-agent-work"
        ).task
        idea.mergedInto = lead.id

        var adoMember = testWorkTask(
            id: "ado:pull-request-42",
            source: .azureDevOps,
            kind: .pullRequest,
            owner: "acme",
            repoName: "Platform",
            number: 42,
            title: "Add agent activity records",
            updatedAt: now.addingTimeInterval(-43_200)
        )
        adoMember.project = "Platform"
        adoMember.createdAt = now.addingTimeInterval(-43_200)
        adoMember.mergedInto = lead.id

        var candidate = testWorkTask(
            id: "github:pull-request-75",
            source: .github,
            kind: .pullRequest,
            owner: "acme",
            repoName: "gadhd",
            number: 75,
            title: "Record Agent Work on One Item",
            updatedAt: now.addingTimeInterval(-300)
        )
        candidate.createdAt = now.addingTimeInterval(-7_200)
        candidate.rankTimestamp = now.addingTimeInterval(-1)
        candidate.latestActivity = RemoteActivity(
            externalEventID: "snapshot-mention",
            kind: .comment,
            actorLogin: "reviewer",
            actorKind: .human,
            occurredAt: now.addingTimeInterval(-300),
            deepLinkURL: URL(string: "https://github.com/acme/gadhd/pull/75#issuecomment-1")!,
            preview: "This continues acme/gadhd#71."
        )

        let touchOutputs = [
            snapshotOutput(
                task: lead,
                userEvents: [
                    ("touch_act", lead.createdAt.addingTimeInterval(10)),
                    ("touch_act", lead.createdAt.addingTimeInterval(20)),
                    ("touch_defer", lead.createdAt.addingTimeInterval(30))
                ]
            ),
            snapshotOutput(
                task: idea,
                userEvents: [
                    ("touch_act", idea.createdAt.addingTimeInterval(10)),
                    ("touch_defer", idea.createdAt.addingTimeInterval(20))
                ]
            ),
            snapshotOutput(task: adoMember, userEvents: []),
            snapshotOutput(task: candidate, userEvents: [])
        ]
        try await store.saveTransitions(touchOutputs)

        for (index, task) in [lead, lead, adoMember, adoMember, adoMember].enumerated() {
            _ = try await store.appendAgentEvent(
                taskID: task.id,
                eventType: .work,
                agentID: minted.grant.id,
                idempotencyKey: "snapshot-agent-\(index)",
                metadata: ItemMetadataBundle(
                    sessionId: "snapshot-session-\(index + 1)",
                    summary: "Claude checked the item."
                ),
                summary: "Claude checked the item.",
                at: now.addingTimeInterval(TimeInterval(-index * 240))
            )
        }

        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: manifest),
            graphStore: store,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            agentRegistry: AgentRegistry(randomBytes: { count in
                Array(repeating: UInt8(23), count: count)
            }),
            agentClock: { now }
        )
        await model.loadGraphState()
        let outcome = try await model.performAgentOperation(
            .merge(
                itemId: candidate.id,
                leadId: lead.id,
                key: "snapshot-pending-merge"
            ),
            token: minted.token
        )
        if case .pending = outcome {
        } else {
            throw SnapshotRenderError.missingPendingAction
        }
        model.selectedItemID = lead.id

        return SnapshotFixture(
            model: model,
            now: now,
            lead: lead,
            members: [idea, adoMember],
            candidate: candidate,
            token: minted.token
        )
    }

    private func snapshotOutput(
        task: WorkTask,
        userEvents: [(String, Date)]
    ) -> AutodoTransitionOutput {
        AutodoTransitionOutput(
            task: task,
            sealedLines: [],
            createdLines: [],
            supersededEdges: [],
            graphEvents: userEvents.map { eventType, at in
                AutodoGraphEventRecord(
                    taskID: task.id,
                    provider: task.source,
                    externalEventID: nil,
                    eventType: eventType,
                    actorLogin: nil,
                    actorKind: .viewer,
                    deepLinkURL: nil,
                    summary: eventType,
                    occurredAt: at
                )
            }
        )
    }
}

private struct SnapshotFixture {
    let model: GADHDAppModel
    let now: Date
    let lead: WorkTask
    let members: [WorkTask]
    let candidate: WorkTask
    let token: String

    @MainActor
    func row(
        for task: WorkTask,
        suggestion: MergeSuggestion?
    ) -> WorkTaskRow {
        let forest = MergeForest(tasks: model.tasks)
        return WorkTaskRow(
            task: task,
            typeScale: GADHDTypeScale(
                preference: model.manifest.preferences.textSize
            ),
            scopedOrganization: model.manifest.filters.organization,
            now: now,
            isSelected: task.id == lead.id,
            isPinned: false,
            isEmphasized: false,
            counts: model.rolledUpItemCounts[task.id] ?? .zero,
            mergedCount: task.id == lead.id ? forest.members(of: task.id).count : 0,
            hiddenSearchMatch: nil,
            suggestion: suggestion,
            onAct: {},
            onDefer: {},
            onForget: {},
            onFinish: {},
            onReopen: {},
            onBindFolder: {},
            onDeleteIdea: {},
            onOpenItem: {},
            onOpenComment: {},
            onTogglePin: {},
            onCopyLink: {},
            onOpenMerge: {},
            onOpenBundle: {},
            onOpenAgentActivity: {},
            onOpenSuggestion: { _ in }
        )
    }
}

enum SnapshotAppearance: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case light
    case dark

    var testDescription: String { rawValue }
    var colorScheme: ColorScheme {
        self == .light ? .light : .dark
    }

    var appAppearance: AppAppearance {
        self == .light ? .light : .dark
    }
}

private enum SnapshotRenderError: Error {
    case noImage(String)
    case noPNG(String)
    case missingPendingAction
}
