import AppKit
import CoreAudio
import Observation

/// One app's strip on the mixer.
@MainActor
@Observable
final class AppChannel: Identifiable {
    let id: String
    var name: String
    var icon: NSImage

    /// Producing sound right now.
    var isPlaying = false
    /// Recording from a microphone right now (calls, voice chat, dictation).
    var isUsingMic = false
    /// Has made a sound since Faders started (or since the app launched).
    var hasPlayed = false
    /// Faders is currently routing this app's audio through a tap.
    var isTapped = false
    /// Smoothed, perceptual (dB-scaled) peak level, 0…1. Only updated while the panel is open.
    var level: Float = 0
    var tapError: String?

    // Set by the mixer.
    var isSoloed = false
    var isSilencedBySolo = false
    var isDucked = false

    /// Linear gain, 0…`MixerModel.maxVolume`. Callers clamp.
    var volume: Float {
        didSet {
            if volume > 0, isMuted, oldValue == 0 { isMuted = false }
            onSettingsChange?(self)
        }
    }

    var isMuted: Bool {
        didSet { onSettingsChange?(self) }
    }

    /// `nil` follows the system default output.
    var deviceUID: String? {
        didSet {
            guard deviceUID != oldValue else { return }
            onSettingsChange?(self)
            onRouteChange?(self)
        }
    }

    @ObservationIgnored let renderer: TapRenderer
    @ObservationIgnored var processObjectIDs: [AudioObjectID] = []
    @ObservationIgnored var onSettingsChange: ((AppChannel) -> Void)?
    @ObservationIgnored var onRouteChange: ((AppChannel) -> Void)?

    var settings: ChannelSettings {
        ChannelSettings(volume: volume, isMuted: isMuted, deviceUID: deviceUID)
    }

    /// What the listener actually hears, ignoring call ducking.
    var isAudible: Bool { !isMuted && !isSilencedBySolo && volume > 0 }

    init(app: ResolvedApp, settings: ChannelSettings, maxVolume: Float) {
        id = app.key
        name = app.name
        icon = app.icon
        volume = min(settings.volume, maxVolume)
        isMuted = settings.isMuted
        deviceUID = settings.deviceUID
        renderer = TapRenderer(gain: settings.isMuted ? 0 : min(settings.volume, maxVolume))
    }

    func reset() {
        volume = 1
        isMuted = false
        deviceUID = nil
    }
}
