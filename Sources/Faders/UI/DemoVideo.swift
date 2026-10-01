#if DEBUG
import AppKit
import CoreAudio
import SwiftUI

/// Renders the promo video frame by frame from the real UI.
///
///     FADERS_DEMO_VIDEO=/path/to/frames swift run
///     FADERS_DEMO_FRAMES=0,300,600   (optional: render only these frames, for previews)
///
/// Every frame is a pure function of time: the director sets the mixer's state for `t`, the scene
/// lays out, and the canvas is written as a PNG. Implicit SwiftUI animations are disabled so
/// nothing depends on wall-clock time.
@MainActor
enum DemoVideo {
    static let fps = 60.0
    static let duration = 14.5
    static let canvas = CGSize(width: 1280, height: 720)
    static let pixelSize = CGSize(width: 1920, height: 1080)

    static func runIfRequested(model: MixerModel) {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["FADERS_DEMO_VIDEO"] else { return }
        let only = env["FADERS_DEMO_FRAMES"].map { Set($0.split(separator: ",").compactMap { Int($0) }) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            render(model: model, to: URL(fileURLWithPath: directory), only: only)
            exit(0)
        }
    }

    private static func render(model: MixerModel, to directory: URL, only: Set<Int>?) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let director = DemoDirector(model: model)

        let host = NSHostingView(rootView: DemoScene(t: 0, director: director))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: canvas)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()

        let frames = Int(duration * fps)
        let started = Date()
        for index in 0..<frames {
            let t = Double(index) / fps
            // State for this instant, without implicit animations.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                director.apply(t)
                host.rootView = DemoScene(t: t, director: director)
            }
            guard only == nil || only!.contains(index) else {
                host.layoutSubtreeIfNeeded() // keep reported element frames current
                continue
            }
            // Two passes: measured sizes (the app list's scroll height, element frames) settle a pass late.
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.003))
            }

            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(pixelSize.width), pixelsHigh: Int(pixelSize.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            rep.size = canvas
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = directory.appendingPathComponent(String(format: "frame_%05d.png", index))
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            if index % 60 == 0 {
                print(String(format: "frame %d/%d  (%.0fs)", index, frames, Date().timeIntervalSince(started)))
            }
        }
        print("done in \(Int(Date().timeIntervalSince(started)))s")
    }
}

// MARK: - Timing helpers

private func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
private func progress(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp01((t - a) / (b - a)) }
private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
private func easeIn(_ x: Double) -> Double { x * x * x }
private func easeInOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
private func backOut(_ x: Double) -> Double {
    let c1 = 1.70158, c3 = c1 + 1
    return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
}
private func lerp(_ a: Double, _ b: Double, _ x: Double) -> Double { a + (b - a) * x }
private func lerp(_ a: CGPoint, _ b: CGPoint, _ x: Double) -> CGPoint {
    CGPoint(x: lerp(a.x, b.x, x), y: lerp(a.y, b.y, x))
}
/// Fades in over [a, b], holds, fades out over [c, d].
private func envelope(_ t: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
    min(easeOut(progress(t, a, b)), 1 - easeIn(progress(t, c, d)))
}

private func appIcon(_ bundleID: String, _ fallbackName: String) -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    for root in ["/Applications", "/System/Applications"] {
        let path = "\(root)/\(fallbackName).app"
        if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
    }
    return NSWorkspace.shared.icon(for: .application)
}

// MARK: - Director (the script)

@MainActor
final class DemoDirector {
    struct Cue {
        let time: Double
        let target: () -> CGPoint
    }

    let model: MixerModel
    /// Element frames reported by the UI on the previous frame, in the scene's coordinate space.
    var frames: [String: CGRect] = [:]

    let spotify, brave, chrome, safari, discord, vlc, facetime: AppChannel
    let speakers: OutputDevice
    let cloud: [NSImage]
    let logo: NSImage

    static let menuIconPoint = CGPoint(x: 1000, y: 14)
    static let panelTop: CGFloat = 34

    init(model: MixerModel) {
        self.model = model
        let airpods = OutputDevice(id: 9001, uid: "demo.airpods", name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth)
        speakers = OutputDevice(id: 9002, uid: "demo.speakers", name: "MacBook Air Speakers", transport: kAudioDeviceTransportTypeBuiltIn)
        let display = OutputDevice(id: 9003, uid: "demo.display", name: "Studio Display", transport: kAudioDeviceTransportTypeDisplayPort)
        model.debugBeginDemo(devices: [airpods, speakers, display])

        func channel(_ id: String, _ name: String, _ volume: Float) -> AppChannel {
            let app = ResolvedApp(key: id, name: name, pid: 1, icon: appIcon(id, name))
            let channel = AppChannel(app: app, settings: ChannelSettings(volume: volume), maxVolume: 1)
            channel.hasPlayed = true
            channel.isTapped = true
            channel.isPlaying = true
            return channel
        }
        spotify = channel("com.spotify.client", "Spotify", 0.85)
        brave = channel("com.brave.Browser", "Brave Browser", 0.7)
        chrome = channel("com.google.Chrome", "Google Chrome", 1)
        safari = channel("com.apple.Safari", "Safari", 0.6)
        discord = channel("com.hnc.Discord", "Discord", 0.8)
        vlc = channel("org.videolan.vlc", "VLC", 1)
        facetime = channel("com.apple.FaceTime", "FaceTime", 1)

        cloud = [
            ("com.spotify.client", "Spotify"), ("com.google.Chrome", "Google Chrome"), ("com.apple.Safari", "Safari"),
            ("com.brave.Browser", "Brave Browser"), ("org.mozilla.firefox", "Firefox"), ("com.hnc.Discord", "Discord"),
            ("org.videolan.vlc", "VLC"), ("com.colliderli.iina", "IINA"), ("ru.keepcoder.Telegram", "Telegram"),
            ("net.whatsapp.WhatsApp", "WhatsApp"), ("com.apple.Music", "Music"), ("com.apple.FaceTime", "FaceTime"),
        ].map { appIcon($0.0, $0.1) }
        logo = NSImage(contentsOfFile: "Resources/AppIcon.icns") ?? NSWorkspace.shared.icon(for: .application)
    }

    func center(_ id: String) -> CGPoint? {
        frames[id].map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// Where the knob of `channel`'s slider sits.
    func knob(_ channel: AppChannel) -> CGPoint {
        guard let frame = frames["slider.\(channel.id)"] else { return CGPoint(x: 1050, y: 300) }
        let fraction = CGFloat(channel.volume)
        return CGPoint(x: frame.minX + 7 + (frame.width - 14) * fraction, y: frame.midY)
    }

    // Story beats.
    static let chromeDrag = (start: 4.75, end: 5.55)
    static let discordMute = 6.05
    static let soloMenuOpen = 6.95
    static let soloOn = 7.45
    static let soloOff = 8.55
    static let callStart = 8.8
    static let callEnd = 10.65
    static let routeMenuOpen = 11.0
    static let routeOn = 11.45

    func apply(_ t: Double) {
        // Volumes.
        chrome.volume = Float(lerp(1, 0.3, easeInOut(progress(t, Self.chromeDrag.start, Self.chromeDrag.end))))
        discord.isMuted = t >= Self.discordMute
        vlc.deviceUID = t >= Self.routeOn ? speakers.uid : nil

        // Who's on the mixer.
        var list = [brave, discord, chrome, safari, spotify, vlc]
        let onCall = t >= Self.callStart && t < Self.callEnd
        if onCall { list.insert(facetime, at: 2) }
        facetime.isUsingMic = onCall
        model.debugSetChannels(list)
        model.debugSetSolo(t >= Self.soloOn && t < Self.soloOff ? spotify.id : nil)
        model.debugApplyMix()

        // Meters: a few detuned sines per app read like real program material.
        var loudest: Float = 0
        for (index, channel) in list.enumerated() {
            let seed = Double(index) * 1.7
            var level = 0.62 + 0.22 * sin(t * 7.3 + seed) * sin(t * 2.1 + seed * 0.7) + 0.12 * sin(t * 15.7 + seed * 3)
            if !channel.isAudible { level = 0 }
            if channel.isDucked { level *= 0.62 }
            channel.level = Float(clamp01(level))
            if channel.isAudible { loudest = max(loudest, channel.level * min(channel.volume, 1)) }
        }
        model.debugSetSystem(volume: 0.62, level: loudest)
    }

    // MARK: Cursor

    /// Cursor path: (time, position) keyframes, eased between.
    func cursor(at t: Double) -> (point: CGPoint, opacity: Double, pressed: Bool) {
        let start = CGPoint(x: 760, y: 420)
        let keys: [(Double, CGPoint)] = [
            (2.55, start),
            (3.05, Self.menuIconPoint),
            (3.6, Self.menuIconPoint),
            (4.55, knob(chrome)),
            (Self.chromeDrag.end, knob(chrome)),
            (5.85, center("mute.\(discord.id)") ?? start),
            (6.6, center("mute.\(discord.id)") ?? start),
            (Self.soloMenuOpen - 0.05, center("more.\(spotify.id)") ?? start),
            (Self.soloOn - 0.15, soloItemPoint ?? start),
            (8.1, (soloItemPoint ?? start).applying(.init(translationX: -40, y: 90))),
            (10.4, center("more.\(vlc.id)").map { $0.applying(.init(translationX: -80, y: -60)) } ?? start),
            (Self.routeMenuOpen - 0.05, center("more.\(vlc.id)") ?? start),
            (Self.routeOn - 0.15, routeItemPoint ?? start),
            (12.0, (routeItemPoint ?? start).applying(.init(translationX: -60, y: 50))),
        ]
        var point = keys[0].1
        for (a, b) in zip(keys, keys.dropFirst()) where t >= a.0 {
            point = t >= b.0 ? b.1 : lerp(a.1, b.1, easeInOut(progress(t, a.0, b.0)))
        }
        let opacity = envelope(t, 2.5, 2.7, 11.8, 12.1)
        let pressed = clicks.contains { t >= $0 && t < $0 + 0.12 }
            || (t >= Self.chromeDrag.start - 0.1 && t < Self.chromeDrag.end + 0.05)
        return (point, opacity, pressed)
    }

    var clicks: [Double] {
        [3.05, Self.chromeDrag.start - 0.1, Self.discordMute, Self.soloMenuOpen, Self.soloOn - 0.1, Self.routeMenuOpen, Self.routeOn - 0.1]
    }

    func clickPoint(_ time: Double) -> CGPoint { cursor(at: time + 0.001).point }

    var soloItemPoint: CGPoint? {
        center("more.\(spotify.id)").map { CGPoint(x: $0.x - 90, y: $0.y + 29) }
    }

    var routeItemPoint: CGPoint? {
        center("more.\(vlc.id)").map { CGPoint(x: $0.x - 90, y: $0.y + 77) }
    }
}

// MARK: - Scene

struct DemoScene: View {
    let t: Double
    let director: DemoDirector

    var body: some View {
        ZStack(alignment: .topLeading) {
            Backdrop(t: t)
            Intro(t: t, logo: director.logo)
            Captions(t: t)
            IconCloud(t: t, icons: director.cloud)
            Panel(t: t, director: director)
            MenuBar(t: t)
            FakeMenus(t: t, director: director)
            CursorLayer(t: t, director: director)
            Outro(t: t, logo: director.logo)
            Color.black.opacity(1 - envelope(t, 0, 0.35, 14.15, 14.5))
        }
        .frame(width: DemoVideo.canvas.width, height: DemoVideo.canvas.height, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: "demo")
        .environment(\.colorScheme, .dark)
        .onPreferenceChange(DemoFramesKey.self) { director.frames = $0 }
    }
}

private let brandGradient = LinearGradient(
    colors: [Color(red: 0.45, green: 0.62, blue: 1), Color(red: 0.72, green: 0.5, blue: 1), Color(red: 1, green: 0.5, blue: 0.72)],
    startPoint: .leading, endPoint: .trailing
)

private struct Backdrop: View {
    let t: Double

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.03, blue: 0.06)
            blob(Color(red: 0.42, green: 0.25, blue: 1), x: 300 + 120 * sin(t * 0.5), y: 200 + 80 * cos(t * 0.4), r: 520, a: 0.55)
            blob(Color(red: 0.15, green: 0.4, blue: 1), x: 1050 + 100 * cos(t * 0.45), y: 520 + 90 * sin(t * 0.55), r: 560, a: 0.45)
            blob(Color(red: 1, green: 0.3, blue: 0.6), x: 700 + 160 * sin(t * 0.35 + 2), y: 760 + 60 * cos(t * 0.6), r: 480, a: 0.35)
            // Fine dot grid for depth.
            Canvas { context, size in
                let spacing: CGFloat = 32
                for x in stride(from: spacing / 2, to: size.width, by: spacing) {
                    for y in stride(from: spacing / 2, to: size.height, by: spacing) {
                        context.fill(Path(ellipseIn: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.06)))
                    }
                }
            }
            RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center, startRadius: 380, endRadius: 900)
        }
        .frame(width: DemoVideo.canvas.width, height: DemoVideo.canvas.height)
    }

    private func blob(_ color: Color, x: Double, y: Double, r: Double, a: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(a), color.opacity(0)], center: .center, startRadius: 0, endRadius: r))
            .frame(width: r * 2, height: r * 2)
            .position(x: x, y: y)
    }
}

private struct Intro: View {
    let t: Double
    let logo: NSImage

    var body: some View {
        let appear = progress(t, 0.15, 0.85)
        let exit = easeIn(progress(t, 1.95, 2.5))
        let title = "Faders"
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.55, green: 0.4, blue: 1).opacity(0.7), .clear], center: .center, startRadius: 0, endRadius: 150))
                    .frame(width: 300, height: 300)
                    .scaleEffect(0.8 + 0.25 * sin(t * 3))
                    .opacity(easeOut(progress(t, 0.3, 0.9)))
                Image(nsImage: logo)
                    .resizable()
                    .frame(width: 170, height: 170)
                    .scaleEffect(0.35 + 0.65 * backOut(appear))
                    .rotationEffect(.degrees(-12 * (1 - easeOut(appear))))
                    .opacity(easeOut(progress(t, 0.15, 0.4)))
            }
            .frame(height: 190)

            HStack(spacing: 0) {
                ForEach(Array(title.enumerated()), id: \.offset) { index, letter in
                    let p = easeOut(progress(t, 0.55 + Double(index) * 0.05, 1.0 + Double(index) * 0.05))
                    Text(String(letter))
                        .offset(y: 34 * (1 - p))
                        .opacity(p)
                }
            }
            .font(.system(size: 84, weight: .heavy))
            .fontWidth(.expanded)
            .foregroundStyle(.white)
            .overlay(Shimmer(t: t, start: 1.25, end: 1.95).mask(Text(title).font(.system(size: 84, weight: .heavy)).fontWidth(.expanded)))

            Text("Per-app volume for your Mac.")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .offset(y: 14 * (1 - easeOut(progress(t, 1.05, 1.55))))
                .opacity(easeOut(progress(t, 1.05, 1.55)))
        }
        .scaleEffect(1 - 0.12 * exit)
        .offset(y: -50 * exit)
        .opacity(1 - exit)
        .frame(width: DemoVideo.canvas.width, height: DemoVideo.canvas.height)
        .opacity(t < 2.6 ? 1 : 0)
    }
}

/// A bright band sweeping left to right between `start` and `end`.
private struct Shimmer: View {
    let t: Double
    let start: Double
    let end: Double

    var body: some View {
        GeometryReader { proxy in
            let p = progress(t, start, end)
            LinearGradient(colors: [.clear, Color(red: 0.75, green: 0.65, blue: 1).opacity(0.95), .white, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 0.45)
                .offset(x: lerp(-proxy.size.width * 0.5, proxy.size.width * 1.1, easeInOut(p)))
                .opacity(p > 0 && p < 1 ? 1 : 0)
        }
    }
}

private struct MenuBar: View {
    let t: Double

    var body: some View {
        let show = envelope(t, 2.3, 2.7, 11.95, 12.35)
        let open = t >= 3.05 && t < 11.95
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.black.opacity(0.42))
                .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5) }
                .frame(height: 28)

            HStack(spacing: 22) {
                Image(systemName: "apple.logo").font(.system(size: 15, weight: .medium))
                Text("Finder").font(.system(size: 13.5, weight: .bold))
                ForEach(["File", "Edit", "View", "Go", "Window", "Help"], id: \.self) { Text($0).font(.system(size: 13.5)) }
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.leading, 20)
            .frame(height: 28)

            Group {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(open ? 0.22 : 0))
                    .frame(width: 32, height: 22)
                    .position(DemoDirector.menuIconPoint)
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 14, weight: .semibold))
                    .position(DemoDirector.menuIconPoint)
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).position(x: 1046, y: 14)
                Image(systemName: "wifi").font(.system(size: 13, weight: .semibold)).position(x: 1082, y: 14)
                Image(systemName: "battery.100percent").font(.system(size: 15)).position(x: 1122, y: 14)
                Text("Thu 1 Oct  9:41 PM").font(.system(size: 13.5, weight: .medium)).position(x: 1210, y: 14)
            }
            .foregroundStyle(.white.opacity(0.92))
        }
        .frame(width: DemoVideo.canvas.width, height: 28, alignment: .topLeading)
        .offset(y: -30 * (1 - show))
        .opacity(show)
    }
}

private struct Panel: View {
    let t: Double
    let director: DemoDirector

    var body: some View {
        let appear = easeOut(progress(t, 3.1, 3.5))
        let exit = easeIn(progress(t, 11.8, 12.25))
        MixerView()
            .environment(director.model)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.115, green: 0.115, blue: 0.145).opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.13), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.6), radius: 40, y: 24)
                    .shadow(color: Color(red: 0.5, green: 0.4, blue: 1).opacity(0.25), radius: 60)
            )
            .overlay(highlight)
            .fixedSize()
            .scaleEffect(0.96 + 0.04 * appear - 0.06 * exit, anchor: .top)
            .offset(x: DemoDirector.menuIconPoint.x - 180, y: DemoDirector.panelTop - 12 * (1 - appear))
            .opacity(appear * (1 - exit))
            .opacity(t >= 3.1 ? 1 : 0)
    }

    /// A glow that washes over the panel when a mode switches on.
    private var highlight: some View {
        let beats = [DemoDirector.soloOn, DemoDirector.callStart, DemoDirector.routeOn]
        let flash = beats.map { 1 - progress(t, $0, $0 + 0.6) }.enumerated()
            .map { beats[$0.offset] <= t ? $0.element : 0 }.max() ?? 0
        return RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(brandGradient, lineWidth: 2)
            .opacity(flash)
            .shadow(color: Color(red: 0.6, green: 0.45, blue: 1).opacity(flash * 0.8), radius: 18)
            .allowsHitTesting(false)
    }
}

private struct Captions: View {
    let t: Double

    private struct Caption {
        let start: Double
        let end: Double
        let line1: String
        let line2: String
        let detail: String
    }

    private let captions = [
        Caption(start: 3.35, end: 6.35, line1: "Every app.", line2: "Its own volume.",
                detail: "Music, browsers, calls, games. If it makes a sound, it gets a slider."),
        Caption(start: 6.55, end: 8.6, line1: "Solo one app.", line2: "Silence the rest.",
                detail: "Hear only what matters, with one click."),
        Caption(start: 8.75, end: 10.7, line1: "On a call?", line2: "Everything steps back.",
                detail: "Other apps duck automatically while your mic is live."),
        Caption(start: 10.85, end: 11.95, line1: "Any app.", line2: "Any speaker.",
                detail: "Send each app to its own output."),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(captions.enumerated()), id: \.offset) { _, caption in
                if t >= caption.start - 0.01 && t <= caption.end + 0.4 {
                    block(caption)
                }
            }
        }
        .padding(.leading, 96)
        .padding(.top, 170)
    }

    private func block(_ caption: Caption) -> some View {
        let out = easeIn(progress(t, caption.end, caption.end + 0.35))
        return VStack(alignment: .leading, spacing: 4) {
            line(caption.line1, delay: 0, caption: caption, gradient: false)
            line(caption.line2, delay: 0.09, caption: caption, gradient: true)
            Text(caption.detail)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white.opacity(0.66))
                .frame(width: 520, alignment: .leading)
                .padding(.top, 16)
                .offset(y: 16 * (1 - easeOut(progress(t, caption.start + 0.2, caption.start + 0.65))))
                .opacity(easeOut(progress(t, caption.start + 0.2, caption.start + 0.65)))
        }
        .offset(y: -22 * out)
        .opacity(1 - out)
    }

    private func line(_ text: String, delay: Double, caption: Caption, gradient: Bool) -> some View {
        let p = easeOut(progress(t, caption.start + delay, caption.start + delay + 0.5))
        return Text(text)
            .font(.system(size: 58, weight: .heavy))
            .foregroundStyle(gradient ? AnyShapeStyle(brandGradient) : AnyShapeStyle(Color.white))
            .offset(y: 46 * (1 - p))
            .opacity(p)
            .clipped()
    }
}

private struct IconCloud: View {
    let t: Double
    let icons: [NSImage]

    var body: some View {
        let out = easeIn(progress(t, 6.2, 6.5))
        let columns = 6
        ZStack(alignment: .topLeading) {
            ForEach(Array(icons.enumerated()), id: \.offset) { index, icon in
                let p = progress(t, 3.95 + Double(index) * 0.065, 4.45 + Double(index) * 0.065)
                let column = index % columns, row = index / columns
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 62, height: 62)
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                    .scaleEffect(0.2 + 0.8 * backOut(p))
                    .rotationEffect(.degrees(18 * (1 - easeOut(p)) * (index.isMultiple(of: 2) ? 1 : -1)))
                    .opacity(easeOut(p))
                    .offset(y: 4 * sin(t * 2.4 + Double(index)))
                    .offset(x: CGFloat(column) * 78, y: CGFloat(row) * 78)
            }
        }
        .padding(.leading, 96)
        .padding(.top, 452)
        .opacity(1 - out)
        .scaleEffect(1 - 0.05 * out, anchor: .topLeading)
    }
}

/// Stand-ins for the ⋯ menus the cursor opens.
private struct FakeMenus: View {
    let t: Double
    let director: DemoDirector

    var body: some View {
        ZStack(alignment: .topLeading) {
            if t >= DemoDirector.soloMenuOpen && t < DemoDirector.soloOn, let anchor = director.center("more.\(director.spotify.id)") {
                menu(at: anchor, items: ["Solo: Hear Only Spotify", "Mute", "Play Through", "Reset to 100%"],
                     highlighted: t >= DemoDirector.soloOn - 0.2 ? 0 : nil, opened: DemoDirector.soloMenuOpen)
            }
            if t >= DemoDirector.routeMenuOpen && t < DemoDirector.routeOn, let anchor = director.center("more.\(director.vlc.id)") {
                menu(at: anchor, items: ["Solo: Hear Only VLC", "Mute", "Play on MacBook Air Speakers", "Reset to 100%"],
                     highlighted: t >= DemoDirector.routeOn - 0.2 ? 2 : nil, opened: DemoDirector.routeMenuOpen)
            }
        }
    }

    static let menuWidth: CGFloat = 246

    private func menu(at anchor: CGPoint, items: [String], highlighted: Int?, opened: Double) -> some View {
        let p = easeOut(progress(t, opened, opened + 0.12))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                Text(item)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(width: 236, height: 24, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(index == highlighted ? Color.accentColor : .clear)
                    )
            }
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.2, green: 0.2, blue: 0.23).opacity(0.98))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
        )
        .scaleEffect(0.94 + 0.06 * p, anchor: .topTrailing)
        .opacity(p)
        .offset(x: anchor.x + 14 - Self.menuWidth, y: anchor.y + 12)
    }
}

private struct CursorLayer: View {
    let t: Double
    let director: DemoDirector

    var body: some View {
        let cursor = director.cursor(at: t)
        ZStack(alignment: .topLeading) {
            ForEach(Array(director.clicks.enumerated()), id: \.offset) { _, time in
                let p = progress(t, time, time + 0.45)
                if p > 0 && p < 1 {
                    let point = director.clickPoint(time)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.85 * (1 - p)), lineWidth: 2)
                        .frame(width: 12 + 46 * easeOut(p), height: 12 + 46 * easeOut(p))
                        .position(point)
                    Circle()
                        .fill(Color(red: 0.6, green: 0.5, blue: 1).opacity(0.35 * (1 - p)))
                        .frame(width: 12 + 30 * easeOut(p), height: 12 + 30 * easeOut(p))
                        .position(point)
                }
            }
            Image(nsImage: NSCursor.arrow.image)
                .resizable()
                .frame(width: NSCursor.arrow.image.size.width * 1.15, height: NSCursor.arrow.image.size.height * 1.15)
                .scaleEffect(cursor.pressed ? 0.88 : 1, anchor: .topLeading)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                .offset(x: cursor.point.x - NSCursor.arrow.hotSpot.x, y: cursor.point.y - NSCursor.arrow.hotSpot.y)
                .opacity(cursor.opacity)
        }
        .frame(width: DemoVideo.canvas.width, height: DemoVideo.canvas.height, alignment: .topLeading)
    }
}

private struct Outro: View {
    let t: Double
    let logo: NSImage

    var body: some View {
        let appear = progress(t, 12.25, 12.95)
        VStack(spacing: 18) {
            Image(nsImage: logo)
                .resizable()
                .frame(width: 140, height: 140)
                .shadow(color: Color(red: 0.55, green: 0.4, blue: 1).opacity(0.6), radius: 40)
                .scaleEffect(0.4 + 0.6 * backOut(appear))
                .opacity(easeOut(progress(t, 12.25, 12.5)))

            Text("Faders")
                .font(.system(size: 76, weight: .heavy))
                .fontWidth(.expanded)
                .foregroundStyle(.white)
                .overlay(Shimmer(t: t, start: 13.0, end: 13.7).mask(Text("Faders").font(.system(size: 76, weight: .heavy)).fontWidth(.expanded)))
                .offset(y: 24 * (1 - easeOut(progress(t, 12.45, 12.95))))
                .opacity(easeOut(progress(t, 12.45, 12.95)))

            Text("Per-app volume for macOS. Free and open source.")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .opacity(easeOut(progress(t, 12.7, 13.1)))

            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 15, weight: .bold))
                Text("github.com/0x1p0/faders")
                    .font(.system(size: 18, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
            .background(
                Capsule()
                    .fill(.white.opacity(0.08))
                    .overlay(Capsule().strokeBorder(brandGradient, lineWidth: 1.5))
            )
            .padding(.top, 10)
            .scaleEffect(0.9 + 0.1 * backOut(progress(t, 12.9, 13.35)))
            .opacity(easeOut(progress(t, 12.9, 13.3)))
        }
        .frame(width: DemoVideo.canvas.width, height: DemoVideo.canvas.height)
        .opacity(t >= 12.2 ? 1 : 0)
    }
}
#endif
