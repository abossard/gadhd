import AppKit
import SwiftUI

extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

struct GADHDTypeScale: Sendable {
    let preference: TextSizePreference

    private var delta: CGFloat { preference.delta }

    var headerTitle: Font { .system(size: 18 + delta, weight: .semibold) }
    var sectionHeading: Font { .system(size: 14.5 + delta * 0.6, weight: .semibold) }
    var focusTitle: Font { .system(size: 18 + delta, weight: .semibold) }
    var focusCode: Font { .system(size: 16 + delta, weight: .medium, design: .monospaced) }
    var rowTitle: Font { .system(size: 16 + delta, weight: .medium) }
    var rowCode: Font { .system(size: 14.5 + delta, weight: .regular, design: .monospaced) }
    var meta: Font { .system(size: 13.5 + delta * 0.5, weight: .regular) }
    var metaMedium: Font { .system(size: 13.5 + delta * 0.5, weight: .medium) }
    var search: Font { .system(size: 15.5 + delta, weight: .regular) }
    var buttonLabel: Font { .system(size: buttonLabelSize, weight: .medium) }
    var preview: Font { .system(size: 14 + delta * 0.5, weight: .regular) }
    var formBody: Font { .system(size: 15 + delta, weight: .regular) }

    /// The size of `buttonLabel`, for AppKit controls that take a point size.
    var buttonLabelSize: CGFloat { 14 + delta * 0.5 }
}

enum GADHDTheme {
    // MARK: - Calm Semantic Accents (Crisp in Light, Dark, Vibrancy, and High Contrast)

    static let accent = dynamicColor(
        light: 0x2563EB,
        lightHighContrast: 0x1A49B8,
        dark: 0x6EA0FF,
        darkHighContrast: 0x93BAFF
    )

    static let issueOpen = dynamicColor(
        light: 0x1E7E53,
        lightHighContrast: 0x135C3B,
        dark: 0x5ED19B,
        darkHighContrast: 0x86E4B7
    )

    static let pullRequestOpen = dynamicColor(
        light: 0x6D4AFF,
        lightHighContrast: 0x4E2ED4,
        dark: 0xA78BFA,
        darkHighContrast: 0xC4B2FF
    )

    static let itemCompleted = dynamicColor(
        light: 0x7048B8,
        lightHighContrast: 0x532F96,
        dark: 0xC19EFF,
        darkHighContrast: 0xD8C2FF
    )

    static let itemClosedPR = dynamicColor(
        light: 0xA64234,
        lightHighContrast: 0x802A1E,
        dark: 0xE68F80,
        darkHighContrast: 0xF5B1A5
    )

    static let parentAccent = dynamicColor(
        light: 0xA65E12,
        lightHighContrast: 0x7D4308,
        dark: 0xF0B45A,
        darkHighContrast: 0xF9CE87
    )

    static let adoAccent = dynamicColor(
        light: 0x0066B8,
        lightHighContrast: 0x00498A,
        dark: 0x58B4FF,
        darkHighContrast: 0x8ACDFF
    )

    static let ideaAccent = dynamicColor(
        light: 0x9A5B13,
        lightHighContrast: 0x704008,
        dark: 0xF2B963,
        darkHighContrast: 0xFAD393
    )

    static let surgeAccent = dynamicColor(
        light: 0xC25E00,
        lightHighContrast: 0x8F4300,
        dark: 0xF5A855,
        darkHighContrast: 0xFCC383
    )

    // Choosing to defer or forget is a calm step. These hues stay cool and quiet, never red or amber.
    static let externalAccent = dynamicColor(
        light: 0x0A6B7E,
        lightHighContrast: 0x084C5C,
        dark: 0x58C7D6,
        darkHighContrast: 0x8BE0EC
    )

    static let deferredAccent = dynamicColor(
        light: 0x4B5698,
        lightHighContrast: 0x363F82,
        dark: 0xA3AFEE,
        darkHighContrast: 0xC7CFF8
    )

    static let forgottenAccent = dynamicColor(
        light: 0x5F636D,
        lightHighContrast: 0x42454D,
        dark: 0xA2A6B1,
        darkHighContrast: 0xCBCED6
    )

    static let warning = parentAccent
    static let success = issueOpen
    static let error = itemClosedPR

    /// Label color on a solid accent or amber fill. White reads on the dark Light-mode fills.
    /// Dark ink reads on the light Dark-mode fills.
    static let onFillLabel = dynamicColor(
        light: 0xFFFFFF,
        lightHighContrast: 0xFFFFFF,
        dark: 0x0B0F1A,
        darkHighContrast: 0x000000
    )

    // MARK: - Crisp Native Surfaces (Solid and High Contrast in Light and Dark)

    /// Top dock, bottom bar, and window floors.
    static let windowSurface = Color(nsColor: .windowBackgroundColor)

    /// Content well behind the cards. It differs from the cards, so every card edge stays clear.
    static let wellSurface = Color(nsColor: .underPageBackgroundColor)

    /// Cards and list rows.
    static let cardSurface = Color(nsColor: .controlBackgroundColor)

    /// Text fields.
    static let fieldSurface = Color(nsColor: .textBackgroundColor)

    /// Pointer hover on a solid surface.
    static let hoverFill = Color(nsColor: .quaternaryLabelColor)

    /// One crisp edge for cards, fields, and buttons. It stays visible on every solid surface.
    static let crispBorder = Color(nsColor: .tertiaryLabelColor)

    /// A tight lift for the one card that holds the item in work.
    static let elevationShadow = Color(nsColor: .shadowColor).opacity(0.25)

    // MARK: - Spacing & Geometry

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let tag: CGFloat = 6
        static let chip: CGFloat = 8
        static let row: CGFloat = 10
        static let card: CGFloat = 12
    }

    // MARK: - Dynamic Color Factory (Matches Standard & Vibrant macOS Appearances)

    private static func dynamicColor(
        light: UInt32,
        lightHighContrast: UInt32,
        dark: UInt32,
        darkHighContrast: UInt32
    ) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let best = appearance.bestMatch(from: [
                    .aqua,
                    .vibrantLight,
                    .darkAqua,
                    .vibrantDark,
                    .accessibilityHighContrastAqua,
                    .accessibilityHighContrastVibrantLight,
                    .accessibilityHighContrastDarkAqua,
                    .accessibilityHighContrastVibrantDark
                ])
                switch best {
                case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
                    return nsColor(hex: darkHighContrast)
                case .darkAqua, .vibrantDark:
                    return nsColor(hex: dark)
                case .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight:
                    return nsColor(hex: lightHighContrast)
                default:
                    return nsColor(hex: light)
                }
            }
        )
    }

    private static func nsColor(hex: UInt32) -> NSColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }
}

// MARK: - Item Visual Semantics

struct ItemVisualStyle {
    let symbolName: String
    let foreground: Color
    let kindLabel: String
    let stateLabel: String

    static func style(for task: WorkTask) -> ItemVisualStyle {
        style(for: task.kind, state: task.remoteState, source: task.source, lifecycle: task.lifecycle)
    }

    static func style(
        for kind: WorkItemKind,
        state: WorkItemState,
        source: WorkSource = .github,
        lifecycle: AutodoLifecycleState = .idle
    ) -> ItemVisualStyle {
        if source == .external {
            let isFinished = lifecycle == .done || state != .open
            return ItemVisualStyle(
                symbolName: isFinished ? "checkmark.circle.fill" : "tray.and.arrow.down.fill",
                foreground: isFinished ? GADHDTheme.itemCompleted : GADHDTheme.externalAccent,
                kindLabel: "External item",
                stateLabel: isFinished ? "Done" : (lifecycle == .acting ? "Acting" : "Open")
            )
        }

        if kind == .idea || source == .local {
            if lifecycle == .done || state == .closed {
                return ItemVisualStyle(
                    symbolName: "checkmark.circle.fill",
                    foreground: GADHDTheme.itemCompleted,
                    kindLabel: "Idea",
                    stateLabel: "Done"
                )
            }
            return ItemVisualStyle(
                symbolName: "lightbulb.fill",
                foreground: GADHDTheme.ideaAccent,
                kindLabel: "Idea",
                stateLabel: lifecycle == .acting ? "Acting" : "Open"
            )
        }

        switch (kind, state) {
        case (.issue, .open):
            return ItemVisualStyle(
                symbolName: "circle.inset.filled",
                foreground: GADHDTheme.issueOpen,
                kindLabel: "Issue",
                stateLabel: "Open"
            )
        case (.issue, .closed), (.issue, .merged):
            return ItemVisualStyle(
                symbolName: "checkmark.circle.fill",
                foreground: GADHDTheme.itemCompleted,
                kindLabel: "Issue",
                stateLabel: "Closed"
            )
        case (.pullRequest, .open):
            return ItemVisualStyle(
                symbolName: "arrow.triangle.pull",
                foreground: source == .azureDevOps ? GADHDTheme.adoAccent : GADHDTheme.pullRequestOpen,
                kindLabel: source == .azureDevOps ? "ADO pull request" : "Pull request",
                stateLabel: "Open"
            )
        case (.pullRequest, .merged):
            return ItemVisualStyle(
                symbolName: "arrow.triangle.merge",
                foreground: GADHDTheme.itemCompleted,
                kindLabel: source == .azureDevOps ? "ADO pull request" : "Pull request",
                stateLabel: "Merged"
            )
        case (.pullRequest, .closed):
            return ItemVisualStyle(
                symbolName: "xmark.circle.fill",
                foreground: GADHDTheme.itemClosedPR,
                kindLabel: source == .azureDevOps ? "ADO pull request" : "Pull request",
                stateLabel: "Closed"
            )
        case (.idea, _):
            return ItemVisualStyle(
                symbolName: "lightbulb.fill",
                foreground: GADHDTheme.ideaAccent,
                kindLabel: "Idea",
                stateLabel: "Open"
            )
        }
    }
}

// MARK: - Quiet Notice Surface

enum GADHDNoticeTone {
    case info
    case warning
    case error
    case success
    case neutral

    var iconName: String {
        switch self {
        case .info:
            return "info.circle.fill"
        case .warning:
            return "info.circle.fill"
        case .error:
            return "exclamationmark.circle.fill"
        case .success:
            return "checkmark.circle.fill"
        case .neutral:
            return "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info:
            return GADHDTheme.accent
        case .warning:
            return GADHDTheme.warning
        case .error:
            return GADHDTheme.error
        case .success:
            return GADHDTheme.success
        case .neutral:
            return GADHDTheme.forgottenAccent
        }
    }
}

struct GADHDNoticeBanner<Trailing: View>: View {
    let tone: GADHDNoticeTone
    let message: String
    let detail: String?
    @ViewBuilder let trailing: () -> Trailing

    init(
        tone: GADHDNoticeTone,
        message: String,
        detail: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.tone = tone
        self.message = message
        self.detail = detail
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: GADHDTheme.Spacing.md) {
            Image(systemName: tone.iconName)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(tone.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(.primary)

                if let detail {
                    Text(detail)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(.horizontal, GADHDTheme.Spacing.md)
        .padding(.vertical, GADHDTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .fill(tone.tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.row, style: .continuous)
                .strokeBorder(tone.tint, lineWidth: 1.5)
        )
        .accessibilityElement(children: .contain)
    }
}

extension GADHDNoticeBanner where Trailing == EmptyView {
    init(
        tone: GADHDNoticeTone,
        message: String,
        detail: String? = nil
    ) {
        self.init(tone: tone, message: message, detail: detail) {
            EmptyView()
        }
    }
}

// MARK: - Hover Button Styles (36 pt Minimum Hit Target)

struct GADHDIconButtonStyle: ButtonStyle {
    let isActive: Bool

    init(isActive: Bool = false) {
        self.isActive = isActive
    }

    func makeBody(configuration: Configuration) -> some View {
        HoverSurfaceButtonBody(
            configuration: configuration,
            isActive: isActive,
            showsRestBorder: false,
            minSize: 36,
            horizontalPadding: 6
        )
    }
}

struct GADHDPillButtonStyle: ButtonStyle {
    let isActive: Bool

    init(isActive: Bool = false) {
        self.isActive = isActive
    }

    func makeBody(configuration: Configuration) -> some View {
        HoverSurfaceButtonBody(
            configuration: configuration,
            isActive: isActive,
            showsRestBorder: true,
            minSize: 36,
            horizontalPadding: 12
        )
    }
}

private struct HoverSurfaceButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let showsRestBorder: Bool
    let minSize: CGFloat
    let horizontalPadding: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
    }

    var body: some View {
        configuration.label
            .foregroundStyle(isActive ? GADHDTheme.accent : .primary)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minSize, minHeight: minSize)
            .background(shape.fill(backgroundFill))
            .overlay(shape.strokeBorder(borderColor, lineWidth: isActive ? 1.5 : 1))
            .contentShape(shape)
            .opacity(isEnabled ? 1.0 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }

    private var backgroundFill: Color {
        if configuration.isPressed {
            return GADHDTheme.hoverFill
        }
        if isActive {
            return GADHDTheme.accent.opacity(isHovered ? 0.22 : 0.14)
        }
        if isHovered {
            return GADHDTheme.hoverFill
        }
        return showsRestBorder ? GADHDTheme.cardSurface : Color.clear
    }

    private var borderColor: Color {
        if isActive {
            return GADHDTheme.accent
        }
        return showsRestBorder || isHovered ? GADHDTheme.crispBorder : Color.clear
    }
}

// MARK: - Native Bordered Button Sizing and Chrome

extension GADHDTheme {
    /// Label height that makes a native bordered button 32 pt tall at `.regular` and 36 pt tall at `.large`.
    static let buttonLabelHeight: CGFloat = 24
}

private struct GADHDButtonChrome: ViewModifier {
    let tint: Color?
    let isProminent: Bool

    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(.roundedRectangle(radius: GADHDTheme.Radius.chip))
            .overlay {
                if !isProminent {
                    RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                        .strokeBorder(tint ?? GADHDTheme.crispBorder, lineWidth: 1)
                        .opacity(isEnabled ? 1.0 : 0.4)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct GADHDButtonLabelStyle: ViewModifier {
    let font: Font
    let minWidth: CGFloat?
    let tint: Color?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlActiveState) private var controlActiveState

    @ViewBuilder
    func body(content: Content) -> some View {
        let sized = content
            .font(font)
            .frame(minWidth: minWidth, minHeight: GADHDTheme.buttonLabelHeight)
        if let tint, isEnabled, controlActiveState != .inactive {
            sized.foregroundStyle(tint)
        } else {
            sized
        }
    }
}

extension View {
    /// Sizes the label of a native button. A `tint` colors the icon and the title. A disabled button keeps the system color.
    func gadhdButtonLabel(_ font: Font, minWidth: CGFloat? = nil, tint: Color? = nil) -> some View {
        modifier(GADHDButtonLabelStyle(font: font, minWidth: minWidth, tint: tint))
    }

    /// Gives a native bordered button one crisp edge and the same shape in Light and Dark.
    /// Apply it before `.disabled`, so the edge fades with the button.
    func gadhdButtonChrome(tint: Color? = nil, isProminent: Bool = false) -> some View {
        modifier(GADHDButtonChrome(tint: tint, isProminent: isProminent))
    }
}

// MARK: - Full-Width Native Segmented Control

/// A native segmented control that fills the row. A SwiftUI segmented `Picker` keeps its fitted width,
/// so this wraps `NSSegmentedControl`. Size it with `.controlSize`: `.large` is 28 pt and `.extraLarge` is 36 pt tall.
struct GADHDSegmentedControl<Value: Hashable>: NSViewRepresentable {
    let options: [Value]
    @Binding var selection: Value
    let fontSize: CGFloat
    let accessibilityLabel: String
    let title: (Value) -> String

    func makeCoordinator() -> GADHDSegmentedControlTarget {
        GADHDSegmentedControlTarget()
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(title),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(GADHDSegmentedControlTarget.selectionChanged(_:))
        )
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(accessibilityLabel)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        let options = options
        let binding = $selection
        context.coordinator.select = { index in
            if options.indices.contains(index) {
                binding.wrappedValue = options[index]
            }
        }
        control.font = .systemFont(ofSize: fontSize, weight: .medium)
        for (index, option) in options.enumerated() {
            control.setLabel(title(option), forSegment: index)
        }
        control.selectedSegment = options.firstIndex(of: binding.wrappedValue) ?? -1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.fittingSize.width, height: nsView.fittingSize.height)
    }
}

@MainActor
final class GADHDSegmentedControlTarget: NSObject {
    var select: (Int) -> Void = { _ in }

    @objc func selectionChanged(_ sender: NSSegmentedControl) {
        select(sender.selectedSegment)
    }
}

// MARK: - Clearable Filter Chip

struct ActiveFilterChipView: View {
    let token: ActiveFilterToken
    let font: Font
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onRemove) {
            HStack(spacing: 6) {
                Text(verbatim: "\(token.prefix): \(token.value)")
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovered ? GADHDTheme.accent : .secondary)
                    .accessibilityHidden(true)
            }
            .font(font)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .fill(GADHDTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .fill(GADHDTheme.accent.opacity(isHovered ? 0.20 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                    .strokeBorder(GADHDTheme.accent, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(token.accessibilityRemoveLabel)
        .help(token.accessibilityRemoveLabel)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Cached Monotonic Flow Layout (For Filter & Organization Chips Only)

struct WrappingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    struct Cache {
        var idealSizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let maxWidth = proposal.width.map { max($0, 1) } ?? .infinity
        let layout = computeRows(maxWidth: maxWidth, sizes: resolvedSizes(subviews: subviews, cache: cache))
        return CGSize(
            width: proposal.width ?? layout.width,
            height: layout.height
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let maxWidth = max(bounds.width, 1)
        let sizes = resolvedSizes(subviews: subviews, cache: cache)
        let layout = computeRows(maxWidth: maxWidth, sizes: sizes)

        for (index, subview) in subviews.enumerated() where index < layout.origins.count {
            let origin = layout.origins[index]
            let size = sizes[index]
            let clampedWidth = min(size.width, maxWidth)
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
        }
    }

    private func resolvedSizes(subviews: Subviews, cache: Cache) -> [CGSize] {
        if cache.idealSizes.count == subviews.count {
            return cache.idealSizes
        }
        return subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func computeRows(
        maxWidth: CGFloat,
        sizes: [CGSize]
    ) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        origins.reserveCapacity(sizes.count)

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0

        for size in sizes {
            let itemWidth = min(size.width, maxWidth)
            if currentX > 0, currentX + itemWidth > maxWidth {
                maxLineWidth = max(maxLineWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: currentX, y: currentY))
            currentX += itemWidth + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }

        if currentX > 0 {
            maxLineWidth = max(maxLineWidth, currentX - horizontalSpacing)
        }
        return (origins, maxLineWidth, currentY + lineHeight)
    }
}

// MARK: - Status Pill

struct GADHDStatusPill: View {
    let text: String
    let symbolName: String
    let tone: GADHDNoticeTone

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tone.tint)
        .padding(.horizontal, 12)
        .frame(minHeight: 28)
        .background(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .fill(GADHDTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .fill(tone.tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: GADHDTheme.Radius.chip, style: .continuous)
                .strokeBorder(tone.tint, lineWidth: 1)
        )
    }
}
