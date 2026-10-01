import SwiftUI

struct MixerView: View {
    @Environment(MixerModel.self) private var model
    @State private var showingSettings = false

    var body: some View {
        ZStack(alignment: .top) {
            if showingSettings {
                SettingsPage { showingSettings = false }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                MixerPage { showingSettings = true }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(width: 360)
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: showingSettings)
        .onChange(of: model.isPanelVisible) { _, visible in
            if !visible { showingSettings = false }
        }
    }
}

// MARK: - Mixer page

private struct MixerPage: View {
    @Environment(MixerModel.self) private var model
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                AppGlyph()
                Text("Faders")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                IconButton(systemName: "gearshape", help: "Settings", action: openSettings)
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 8)

            banners
                .padding(.horizontal, 10)

            SectionHeader(title: "Sound Output")
                .padding(.horizontal, 16)
                .padding(.bottom, 5)
            OutputCard()
                .padding(.horizontal, 10)

            if model.permission == .authorized {
                AppsSection()
            } else {
                SectionHeader(title: "Apps")
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 5)
                PermissionCard()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 6) {
            if let update = model.updates.availableRelease {
                Banner(
                    symbol: "arrow.down",
                    tint: .purple,
                    title: "Faders \(update.version) is available",
                    detail: "You have \(model.updates.currentVersion). It's a quick download.",
                    actionTitle: "Download",
                    action: { model.updates.download() },
                    dismiss: { model.updates.dismiss() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let solo = model.soloChannel {
                Banner(
                    symbol: "headphones",
                    tint: .accentColor,
                    title: "Only \(solo.name) is playing",
                    detail: "Every other app is silenced.",
                    actionTitle: "Stop Solo"
                ) { model.endSolo() }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.isDucking, let caller = model.callers.first {
                Banner(
                    symbol: "phone.fill",
                    tint: .green,
                    title: "\(caller.name) is using the mic",
                    detail: "Other apps lowered to \(Int((model.duckLevel * 100).rounded()))%",
                    actionTitle: "Don't Lower"
                ) { model.pauseDuckingForThisCall() }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.bottom, model.soloChannel != nil || model.isDucking || model.updates.availableRelease != nil ? 10 : 0)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.soloID)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.isDucking)
    }
}

private struct AppGlyph: View {
    var body: some View {
        Image(systemName: "slider.vertical.3")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.3, green: 0.45, blue: 1), Color(red: 0.6, green: 0.3, blue: 0.9)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            )
    }
}

// MARK: - Output

private struct OutputCard: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        let device = model.defaultDevice
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(model.devices) { option in
                            Toggle(isOn: Binding(
                                get: { option.id == device?.id },
                                set: { if $0 { model.selectDefaultOutput(option) } }
                            )) {
                                Label(option.name, systemImage: option.symbol)
                            }
                        }
                        Divider()
                        Button("Sound Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                        }
                    } label: {
                        (Text(Image(systemName: device?.symbol ?? "speaker.slash"))
                            .foregroundColor(.accentColor)
                         + Text("  ")
                         + Text(device?.name ?? "No output device")
                            .font(.system(size: 12.5, weight: .semibold))
                         + Text("  ")
                         + Text(Image(systemName: "chevron.up.chevron.down"))
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.secondary))
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose where your Mac plays sound")

                    Spacer(minLength: 4)
                    PercentLabel(value: model.systemMuted ? 0 : model.systemVolume)
                }

                HStack(spacing: 4) {
                    FaderSlider(
                        value: Binding(get: { model.systemVolume }, set: { model.setSystemVolume($0) }),
                        range: 0...1,
                        level: model.systemLevel,
                        isMuted: model.systemMuted,
                        isEnabled: model.systemVolumeAdjustable,
                        onEditingChanged: { model.setSystemVolumeDragging($0) }
                    )
                    .help(model.systemVolumeAdjustable ? "Your Mac's main volume" : "This device's volume can't be changed from the Mac")
                    .padding(.trailing, 4)

                    IconButton(
                        systemName: speakerSymbol(volume: model.systemVolume, muted: model.systemMuted),
                        tint: model.systemMuted ? .red : .secondary,
                        help: model.systemMuted ? "Unmute your Mac" : "Mute your Mac"
                    ) {
                        model.setSystemMuted(!model.systemMuted)
                    }
                    // Keeps the slider the same width as the app sliders below.
                    Color.clear.frame(width: 24, height: 22)
                }
            }
        }
    }
}

// MARK: - Apps

private struct AppsSection: View {
    @Environment(MixerModel.self) private var model
    @AppStorage("otherAppsExpanded") private var otherExpanded = false
    @State private var contentHeight: CGFloat = 0

    private let maxHeight: CGFloat = 430

    var body: some View {
        let playing = model.playingChannels
        let others = model.showOtherApps ? model.otherChannels : []

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Apps") {
                    if !playing.isEmpty {
                        Text(summary(playing))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 3)

                if playing.isEmpty {
                    NothingPlaying()
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                } else {
                    VStack(spacing: 0) {
                        ForEach(playing) { channel in
                            ChannelRow(channel: channel)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.horizontal, 6)
                }

                if !others.isEmpty {
                    OtherAppsHeader(count: others.count, isExpanded: $otherExpanded)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)

                    if otherExpanded {
                        VStack(spacing: 0) {
                            ForEach(others) { channel in
                                ChannelRow(channel: channel)
                            }
                        }
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                    }
                }
            }
            .padding(.bottom, 6)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: HeightKey.self, value: proxy.size.height)
                }
            )
        }
        .scrollIndicators(contentHeight > maxHeight ? .automatic : .never)
        .scrollDisabled(contentHeight <= maxHeight)
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .onPreferenceChange(HeightKey.self) { contentHeight = $0 }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: playing.map(\.id))
        .animation(.easeInOut(duration: 0.2), value: otherExpanded)
    }

    private func summary(_ playing: [AppChannel]) -> String {
        let count = playing.filter(\.isPlaying).count
        return count == 0 ? "All quiet" : "\(count) playing"
    }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct OtherAppsHeader: View {
    let count: Int
    @Binding var isExpanded: Bool
    @State private var isHovering = false

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text("Other apps")
                    .font(.system(size: 12, weight: .medium))
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                Spacer()
                Text(isExpanded ? "Not playing right now" : "Set volume before they play")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct NothingPlaying: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.tertiary)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, options: .repeating)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Nothing is playing")
                    .font(.system(size: 12, weight: .medium))
                Text("Start audio in any app and its slider appears here.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }
}

// MARK: - Permission

private struct PermissionCard: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        let denied = model.permission == .denied
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: denied ? "lock.fill" : "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill((denied ? Color.orange : .accentColor).gradient))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(denied ? "Faders needs permission" : "Control each app's volume")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("One-time setup")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }

                if denied {
                    VStack(alignment: .leading, spacing: 4) {
                        Step(number: 1, text: "Open Privacy & Security settings")
                        Step(number: 2, text: "Go to Screen & System Audio Recording")
                        Step(number: 3, text: "Turn on Faders under System Audio Recording Only")
                    }
                } else {
                    Text("To change an app's volume, Faders reroutes its sound. macOS calls this **System Audio Recording**. Nothing is recorded or saved.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    model.requestPermission()
                } label: {
                    Text(denied ? "Open Privacy Settings" : "Allow Access")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private struct Step: View {
        let number: Int
        let text: String

        var body: some View {
            HStack(spacing: 7) {
                Text("\(number)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
