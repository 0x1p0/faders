#if DEBUG
import AppKit
import SwiftUI

/// `FADERS_SNAPSHOT=/path/prefix swift run` renders the panel in light and dark to PNGs, then exits.
@MainActor
enum DebugSnapshot {
    static func runIfRequested(model: MixerModel) {
        guard let prefix = ProcessInfo.processInfo.environment["FADERS_SNAPSHOT"] else { return }
        if ProcessInfo.processInfo.environment["FADERS_DEMO"] != nil { model.debugInjectDemoChannels() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let pages: [(String, AnyView)] = [
                ("", AnyView(MixerView())),
                ("-settings", AnyView(SettingsPage {}.frame(width: 360))),
            ]
            for (page, view) in pages {
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let name = theme + page
                let root = view
                    .environment(model)
                    .background(VisualEffect())
                let host = NSHostingView(rootView: root)
                host.appearance = NSAppearance(named: appearance)
                host.frame.size = host.fittingSize
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = host.appearance
                window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
                window.orderFrontRegardless()
                // Let preference-driven sizes (the measured scroll area) settle, then refit.
                for _ in 0..<3 {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                    host.frame.size = host.fittingSize
                    window.setContentSize(host.fittingSize)
                }
                host.display()

                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
                window.orderOut(nil)
            }
            }
            print("channels:", model.channels.map { "\($0.name) playing=\($0.isPlaying) procs=\($0.processObjectIDs)" })
            print("devices:", model.devices.map { "\($0.name) [\($0.symbol)]" }, "default:", model.defaultDevice?.name ?? "-")
            print("permission:", model.permission)
            exit(0)
        }
    }

    private struct VisualEffect: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.state = .active
            return view
        }
        func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
    }
}
#endif
