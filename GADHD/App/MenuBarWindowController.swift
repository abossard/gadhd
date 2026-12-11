import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class MenuBarWindowController: NSObject, NSWindowDelegate {
    private(set) var isWindowed = false
    @ObservationIgnored var openSettings: (() -> Void)?

    private let model: GADHDAppModel
    private let statusItem: NSStatusItem
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var popoverSize = NSSize(width: 640, height: 760)

    init(model: GADHDAppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleFromMenuBar)
        statusItem.button?.setAccessibilityIdentifier("gadhd-menu-bar")
        updateStatusItem()
    }

    func openInWindow() {
        let window = contentWindow()
        let contentSize = window.contentLayoutRect.size
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        isWindowed = true
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.level = .normal
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .windowBackgroundColor
        window.contentView?.layer?.cornerRadius = 0
        window.contentView?.layer?.masksToBounds = false
        window.setAccessibilityIdentifier("gadhd-main-window")
        window.setContentSize(contentSize)
        window.setFrameTopLeftPoint(topLeft)
        if let screen = window.screen {
            let bounds = screen.visibleFrame
            var frame = window.frame
            frame.size.width = min(frame.width, bounds.width)
            frame.size.height = min(frame.height, bounds.height)
            frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
            window.setFrame(frame, display: true)
        }
        bringToFront(window)
    }

    func showSettings() {
        if !isWindowed { window?.orderOut(nil) }
        NSApplication.shared.activate(ignoringOtherApps: true)
        openSettings?()
    }

    @objc private func toggleFromMenuBar() {
        let window = contentWindow()
        if isWindowed {
            bringToFront(window)
        } else if window.isVisible {
            window.orderOut(nil)
        } else {
            showPopover(window)
        }
    }

    private func contentWindow() -> NSWindow {
        if let window { return window }
        let window = WorkWindow(
            contentRect: NSRect(origin: .zero, size: popoverSize),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingController(rootView: MenuBarView(model: model, presentation: self))
        hosting.sizingOptions = []
        window.title = "GADHD"
        window.contentViewController = hosting
        window.contentMinSize = NSSize(width: 600, height: 420)
        window.setContentSize(popoverSize)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.hasShadow = true
        window.appearance = appearance
        window.delegate = self
        self.window = window
        return window
    }

    private func showPopover(_ window: NSWindow) {
        guard let button = statusItem.button, let anchorWindow = button.window,
            let screen = anchorWindow.screen
        else { return }
        window.styleMask = [.borderless, .resizable]
        window.level = .popUpMenu
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.backgroundColor = .clear
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.cornerRadius = 12
        window.contentView?.layer?.masksToBounds = true
        window.setAccessibilityIdentifier("gadhd-popover")
        let anchor = anchorWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let bounds = screen.visibleFrame
        let size = NSSize(
            width: min(popoverSize.width, bounds.width),
            height: min(popoverSize.height, bounds.height - 8)
        )
        let origin = NSPoint(
            x: min(max(anchor.maxX - size.width, bounds.minX), bounds.maxX - size.width),
            y: max(anchor.minY - size.height - 8, bounds.minY)
        )
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        bringToFront(window)
    }

    private func bringToFront(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private var appearance: NSAppearance? {
        switch model.manifest.preferences.appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    private func updateStatusItem() {
        withObservationTracking {
            statusItem.button?.image = NSImage(
                systemSymbolName: model.menuBarSymbol,
                accessibilityDescription: model.menuBarAccessibilityLabel
            )
            statusItem.button?.image?.isTemplate = true
            statusItem.button?.setAccessibilityLabel(model.menuBarAccessibilityLabel)
            window?.appearance = appearance
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateStatusItem()
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        if !isWindowed, let window { popoverSize = window.contentLayoutRect.size }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isWindowed, let window, window.attachedSheet == nil,
            NSApplication.shared.currentEvent?.window !== statusItem.button?.window
        else { return }
        window.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        isWindowed = false
    }
}

private final class WorkWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { styleMask.contains(.titled) }

    override func cancelOperation(_ sender: Any?) {
        if !styleMask.contains(.titled) { orderOut(sender) }
    }
}
