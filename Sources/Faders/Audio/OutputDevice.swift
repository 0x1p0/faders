import AudioToolbox
import CoreAudio
import Foundation

/// An audio output device the user can route to.
struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var symbol: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("homepod") { return "homepod.fill" }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "tv"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire:
            return "hifispeaker.fill"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            return "waveform"
        case kAudioDeviceTransportTypeBuiltIn:
            return lower.contains("headphone") ? "headphones" : "laptopcomputer"
        default:
            return "speaker.wave.2.fill"
        }
    }
}

enum AudioDevices {
    /// Prefix for aggregate devices Faders creates, so they never show up as user-facing outputs.
    static let privateUIDPrefix = "dev.faders.aggregate."

    static func outputDevices() -> [OutputDevice] {
        CA.objectIDs(.system, .init(kAudioHardwarePropertyDevices)).compactMap { id in
            guard CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 0,
                  let uid = CA.string(id, .init(kAudioDevicePropertyDeviceUID)),
                  !uid.hasPrefix(privateUIDPrefix),
                  let name = CA.string(id, .init(kAudioObjectPropertyName))
            else { return nil }
            let canBeDefault = (try? CA.get(id, .init(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeOutput), default: UInt32(0))) ?? 0
            guard canBeDefault != 0 else { return nil }
            let transport = (try? CA.get(id, .init(kAudioDevicePropertyTransportType), default: UInt32(0))) ?? 0
            return OutputDevice(id: id, uid: uid, name: name, transport: transport)
        }
    }

    static var defaultOutputID: AudioObjectID {
        (try? CA.get(.system, .init(kAudioHardwarePropertyDefaultOutputDevice), default: AudioObjectID.unknown)) ?? .unknown
    }

    static func setDefaultOutput(_ id: AudioObjectID) {
        try? CA.set(.system, .init(kAudioHardwarePropertyDefaultOutputDevice), id)
        // Keep alerts and system sounds following the main output, like the Sound settings pane does.
        try? CA.set(.system, .init(kAudioHardwarePropertyDefaultSystemOutputDevice), id)
    }

    static func uid(of id: AudioObjectID) -> String? {
        CA.string(id, .init(kAudioDevicePropertyDeviceUID))
    }

    // MARK: Main volume

    private static let volumeAddress = AudioObjectPropertyAddress(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
    private static let muteAddress = AudioObjectPropertyAddress(
        kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)

    static func volume(of id: AudioObjectID) -> Float? {
        guard CA.has(id, volumeAddress) else { return nil }
        return try? CA.get(id, volumeAddress, default: Float32(0))
    }

    static func canSetVolume(of id: AudioObjectID) -> Bool {
        CA.has(id, volumeAddress) && CA.isSettable(id, volumeAddress)
    }

    static func setVolume(_ volume: Float, of id: AudioObjectID) {
        try? CA.set(id, volumeAddress, Float32(min(max(volume, 0), 1)))
    }

    static func isMuted(_ id: AudioObjectID) -> Bool {
        guard CA.has(id, muteAddress) else { return false }
        return ((try? CA.get(id, muteAddress, default: UInt32(0))) ?? 0) != 0
    }

    static func setMuted(_ muted: Bool, of id: AudioObjectID) {
        guard CA.has(id, muteAddress) else { return }
        try? CA.set(id, muteAddress, UInt32(muted ? 1 : 0))
    }

    static var volumeListenerAddresses: [AudioObjectPropertyAddress] { [volumeAddress, muteAddress] }
}
