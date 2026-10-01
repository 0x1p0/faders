import SwiftUI

struct ChannelRow: View {
    @Environment(MixerModel.self) private var model
    @Bindable var channel: AppChannel

    @State private var isHovering = false

    private var routedDevice: OutputDevice? { model.device(for: channel) }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: channel.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .saturation(channel.isAudible ? 1 : 0)
                .opacity(channel.isAudible ? 1 : 0.5)
                .animation(.easeOut(duration: 0.2), value: channel.isAudible)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(channel.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .layoutPriority(1)
                    StatusLabel(channel: channel, routedDevice: routedDevice)
                    Spacer(minLength: 4)
                    PercentLabel(
                        value: channel.isMuted ? 0 : channel.volume,
                        isBoosted: channel.volume > 1 && !channel.isMuted
                    )
                }

                HStack(spacing: 4) {
                    FaderSlider(
                        value: Binding(
                            get: { channel.volume },
                            set: { channel.volume = min(max($0, 0), model.maxVolume) }
                        ),
                        range: 0...model.maxVolume,
                        unity: 1,
                        level: channel.isPlaying ? channel.level : 0,
                        isMuted: !channel.isAudible
                    )
                    .help("Drag, or scroll while hovering. Double-click for 100%.")
                    .demoFrame("slider.\(channel.id)")
                    .padding(.trailing, 4)

                    IconButton(
                        systemName: speakerSymbol(volume: channel.volume, muted: channel.isMuted),
                        tint: channel.isMuted ? .red : .secondary,
                        help: channel.isMuted ? "Unmute \(channel.name)" : "Mute \(channel.name)"
                    ) {
                        channel.isMuted.toggle()
                    }
                    .demoFrame("mute.\(channel.id)")

                    MoreMenu(help: "More for \(channel.name)") { menuContent }
                        .demoFrame("more.\(channel.id)")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(channel.isSoloed ? Color.accentColor.opacity(0.12) : Color.primary.opacity(isHovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .contextMenu { menuContent }
    }

    @ViewBuilder
    private var menuContent: some View {
        Button {
            model.toggleSolo(channel)
        } label: {
            Label(channel.isSoloed ? "Stop Solo" : "Solo: Hear Only \(channel.name)", systemImage: "headphones")
        }
        Button {
            channel.isMuted.toggle()
        } label: {
            Label(channel.isMuted ? "Unmute" : "Mute", systemImage: channel.isMuted ? "speaker.wave.2" : "speaker.slash")
        }

        Divider()

        Picker(selection: $channel.deviceUID) {
            Text("Same as System (\(model.defaultDevice?.name ?? "default"))").tag(String?.none)
            Divider()
            ForEach(model.devices) { device in
                Text(device.name).tag(Optional(device.uid))
            }
        } label: {
            Label("Play Through", systemImage: "hifispeaker.2")
        }

        Divider()

        Button {
            channel.reset()
        } label: {
            Label("Reset to 100%", systemImage: "arrow.counterclockwise")
        }
        .disabled(channel.settings.isDefault)
    }
}

/// One short, colour-coded phrase saying what's happening to this app right now.
private struct StatusLabel: View {
    let channel: AppChannel
    let routedDevice: OutputDevice?

    private struct Status {
        var symbol: String
        var text: String
        var color: Color
        var animated = false
    }

    private var status: Status? {
        if channel.tapError != nil {
            return Status(symbol: "exclamationmark.triangle.fill", text: "Can't control", color: .yellow)
        }
        if channel.isSoloed { return Status(symbol: "headphones", text: "Solo", color: .accentColor) }
        if channel.isMuted { return Status(symbol: "speaker.slash.fill", text: "Muted", color: .red) }
        if channel.isSilencedBySolo { return Status(symbol: "speaker.slash", text: "Silenced by solo", color: .secondary) }
        if channel.isUsingMic { return Status(symbol: "mic.fill", text: "On a call", color: .green) }
        if channel.isDucked, channel.isPlaying { return Status(symbol: "arrow.down", text: "Lowered", color: .orange) }
        if channel.isPlaying, let routedDevice {
            return Status(symbol: routedDevice.symbol, text: "Playing on \(routedDevice.name)", color: .accentColor)
        }
        if channel.isPlaying { return Status(symbol: "waveform", text: "Playing", color: .accentColor, animated: true) }
        if let routedDevice { return Status(symbol: routedDevice.symbol, text: routedDevice.name, color: .secondary) }
        return nil
    }

    var body: some View {
        if let status {
            HStack(spacing: 3) {
                Image(systemName: status.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: status.animated)
                Text(status.text)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(status.color)
            .help(helpText)
            .transition(.opacity)
        }
    }

    private var helpText: String {
        var parts: [String] = []
        if let error = channel.tapError { parts.append("Faders couldn't attach to this app's audio: \(error)") }
        if channel.isDucked { parts.append("Turned down while another app is on a call.") }
        if let routedDevice { parts.append("Plays through \(routedDevice.name).") }
        return parts.joined(separator: " ")
    }
}
