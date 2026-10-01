import AppKit
import SwiftUI

/// Owns the menu bar icon and the floating panel beneath it.
///
/// We drive the panel ourselves instead of using `MenuBarExtra`, whose window keeps a stale height
/// when the content shrinks. Here the panel is resized to the SwiftUI content's exact size on every
/// change, anchored to the top edge under the icon.
@MainActor
final class StatusPanelController: NSObject, NSWindowDelegate {
    private let model: MixerModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel: Panel
    private let hostingView: NSHostingView<PanelRoot>
    private var contentSize = CGSize(width: 360, height: 300)
    private var anchorTop: CGFloat = 0
    private var clickMonitor: Any?
    private var isMenuTracking = false

    private static let cornerRadius: CGFloat = 14
    private static let gap: CGFloat = 5

    init(model: MixerModel) {
        self.model = model
        panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        hostingView = NSHostingView(rootView: PanelRoot(model: model, onSize: { _ in }))
        super.init()

        hostingView.rootView = PanelRoot(model: model) { [weak self] size in self?.contentSizeChanged(size) }
        hostingView.sizingOptions = []
        configurePanel()
        configureStatusItem()

        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isMenuTracking = true }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isMenuTracking = false }
        }
    }

    // MARK: Setup

    private func configurePanel() {
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = .roundedMask(radius: Self.cornerRadius)
        background.autoresizingMask = [.width, .height]

        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = background.bounds
        background.addSubview(hostingView)
        panel.contentView = background
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "Faders")
        image?.isTemplate = true
        button.image = image
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Faders"
    }

    // MARK: Showing & hiding

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            close()
            showContextMenu()
        } else if panel.isVisible {
            close()
        } else {
            open()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Faders", action: #selector(openFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Faders", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openFromMenu() { open() }

    func open() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        anchorTop = buttonFrame.minY - Self.gap

        model.setPanelVisible(true)
        // Lays out the SwiftUI content so its size preference is current before the first frame.
        hostingView.layoutSubtreeIfNeeded()

        let width = contentSize.width
        let screen = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let x = min(max(buttonFrame.midX - width / 2, screen.minX + 8), screen.maxX - width - 8)
        panel.setFrame(NSRect(x: x, y: anchorTop - contentSize.height, width: width, height: contentSize.height), display: true)

        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        model.setPanelVisible(false)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Opening one of the panel's own menus doesn't count as leaving.
        guard !isMenuTracking else { return }
        close()
    }

    // MARK: Sizing

    #if DEBUG
    /// `FADERS_PANEL_TEST=1`: opens the panel, shrinks and grows the content, and checks the window follows.
    func runSelfTestIfRequested() {
        guard ProcessInfo.processInfo.environment["FADERS_PANEL_TEST"] != nil else { return }
        model.debugInjectDemoChannels()
        func report(_ label: String) {
            if let path = ProcessInfo.processInfo.environment["FADERS_PANEL_SHOT"], let view = panel.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: path + "-" + label.replacingOccurrences(of: " ", with: "_") + ".png"))
            }
            print(String(format: "%@: window %.0fx%.0f, measured content %.0fx%.0f, top edge %.0f", label,
                         panel.frame.width, panel.frame.height, contentSize.width, contentSize.height, panel.frame.maxY))
        }
        let steps: [(Double, String, () -> Void)] = [
            (0.5, "open, 5 apps", { self.open() }),
            (1.0, "shrunk to 2 apps", { self.model.debugSetChannels(count: 2) }),
            (1.0, "grown to 5 apps", { self.model.debugSetChannels(count: 5) }),
            (1.0, "reopened", { self.close(); self.open() }),
        ]
        var delay = 0.0
        for (wait, label, action) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.6) { report(label) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 1) { exit(0) }
    }
    #endif

    private func contentSizeChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let rounded = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard rounded != contentSize else { return }
        contentSize = rounded
        guard panel.isVisible else { return }
        var frame = panel.frame
        frame.size = rounded
        frame.origin.y = anchorTop - rounded.height
        panel.setFrame(frame, display: true)
    }
}

/// Measures the mixer at its ideal size and reports it so the panel can match exactly.
struct PanelRoot: View {
    let model: MixerModel
    let onSize: (CGSize) -> Void

    var body: some View {
        MixerView()
            .environment(model)
            .fixedSize()
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: PanelSizeKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(PanelSizeKey.self, perform: onSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct PanelSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// A borderless panel that can take keyboard focus (for Escape, ⌘Q, and scroll-to-adjust).
private final class Panel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private extension NSImage {
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
