import CoreAudio
import Foundation

/// Captures one app's audio with a Core Audio process tap, silences the original, and replays it
/// through a private aggregate device on the chosen output, passing every buffer through a `TapRenderer`.
final class AppTap {
    let deviceUID: String
    let deviceID: AudioObjectID
    private(set) var processes: [AudioObjectID]
    private let renderer: TapRenderer
    private let tapDescription: CATapDescription

    private var tapID: AudioObjectID = .unknown
    private var aggregateID: AudioObjectID = .unknown
    private var ioProcID: AudioDeviceIOProcID?

    init(name: String, processes: [AudioObjectID], device: OutputDevice, renderer: TapRenderer) throws {
        self.deviceUID = device.uid
        self.deviceID = device.id
        self.processes = processes
        self.renderer = renderer

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "Faders · \(name)"
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        tapDescription = description

        do {
            try start(name: name)
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    private func start(name: String) throws {
        try check(AudioHardwareCreateProcessTap(tapDescription, &tapID), "Create process tap")

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Faders · \(name)",
            kAudioAggregateDeviceUIDKey: AudioDevices.privateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "Create aggregate device")

        let renderer = renderer
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, input, _, output, _ in
            renderer.render(input: input, output: output)
        }, "Create IO proc")

        disablePhysicalInputs()
        try check(AudioDeviceStart(aggregateID, ioProcID), "Start aggregate device")
    }

    /// The aggregate lists the output device's own input streams (e.g. a headset mic) ahead of the tap.
    /// Turning them off keeps Bluetooth headsets out of their low-quality call profile and skips work.
    private func disablePhysicalInputs() {
        let physical = CA.objectIDs(deviceID, .init(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)).count
        let total = CA.objectIDs(aggregateID, .init(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)).count
        renderer.inputStreamOffset = total > physical ? physical : 0
        guard physical > 0, total > physical, let ioProcID else { return }

        let headerSize = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 12
        let byteCount = max(headerSize + total * MemoryLayout<UInt32>.size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(total)
        let flags = (raw + headerSize).assumingMemoryBound(to: UInt32.self)
        for index in 0..<total { flags[index] = index < physical ? 0 : 1 }

        var address = AudioObjectPropertyAddress(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(byteCount), raw)
    }

    /// Swaps the set of tapped processes in place, without tearing down the audio path.
    func update(processes newProcesses: [AudioObjectID]) throws {
        guard newProcesses != processes else { return }
        tapDescription.processes = newProcesses
        var address = AudioObjectPropertyAddress(kAudioTapPropertyDescription)
        var description = tapDescription
        let size = UInt32(MemoryLayout<CATapDescription>.size)
        // The property value is the object reference itself, so pass a pointer to the reference.
        let status = withUnsafeMutablePointer(to: &description) {
            AudioObjectSetPropertyData(tapID, &address, 0, nil, size, $0)
        }
        try check(status, "Update tap processes")
        processes = newProcesses
    }

    func stop() {
        if aggregateID.isValid, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID.isValid { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = .unknown
        if tapID.isValid { AudioHardwareDestroyProcessTap(tapID) }
        tapID = .unknown
    }
}

/// Owns every `AppTap` and performs all HAL setup/teardown on a private serial queue,
/// since creating aggregate devices can block for tens of milliseconds.
final class TapEngine {
    struct Configuration: Equatable {
        var name: String
        var processes: [AudioObjectID]
        var device: OutputDevice
    }

    private let queue = DispatchQueue(label: "dev.faders.tap-engine", qos: .userInitiated)
    private var taps: [String: AppTap] = [:]

    func apply(_ configuration: Configuration?, for id: String, renderer: TapRenderer, completion: @escaping @MainActor (Error?) -> Void) {
        queue.async { [self] in
            let result: Error?
            do {
                try reconcile(configuration, for: id, renderer: renderer)
                result = nil
            } catch {
                NSLog("Faders: \(id): \(error)")
                result = error
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    private func reconcile(_ configuration: Configuration?, for id: String, renderer: TapRenderer) throws {
        guard let configuration else {
            taps.removeValue(forKey: id)?.stop()
            return
        }
        if let tap = taps[id] {
            if tap.deviceUID == configuration.device.uid, tap.deviceID == configuration.device.id {
                do {
                    try tap.update(processes: configuration.processes)
                    return
                } catch {
                    NSLog("Faders: \(id): in-place update failed, rebuilding: \(error)")
                }
            }
            tap.stop()
            taps[id] = nil
        }
        taps[id] = try AppTap(name: configuration.name, processes: configuration.processes, device: configuration.device, renderer: renderer)
    }

    func stopAll() {
        queue.sync {
            taps.values.forEach { $0.stop() }
            taps.removeAll()
        }
    }
}
