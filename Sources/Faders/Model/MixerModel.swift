import AppKit
import CoreAudio
import Observation
import ServiceManagement

@MainActor
@Observable
final class MixerModel {
    /// Every app connected to audio that's worth showing, alphabetical.
    private(set) var channels: [AppChannel] = []
    private(set) var devices: [OutputDevice] = []
    private(set) var defaultDevice: OutputDevice?
    private(set) var permission: AudioCapturePermission.Status = .unknown

    private(set) var systemVolume: Float = 1
    private(set) var systemMuted = false
    private(set) var systemVolumeAdjustable = true
    var systemLevel: Float = 0
    private(set) var isPanelVisible = false
    let updates = UpdateChecker()

    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled

    // MARK: Preferences

    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Lets faders go past 100 %, with a soft limiter.
    var allowBoost: Bool {
        didSet {
            defaults.set(allowBoost, forKey: "allowBoost")
            if !allowBoost { channels.filter { $0.volume > 1 }.forEach { $0.volume = 1 } }
        }
    }

    /// Lower everything else while an app uses the microphone.
    var duckDuringCalls: Bool {
        didSet { defaults.set(duckDuringCalls, forKey: "duckDuringCalls"); applyMix() }
    }

    /// How loud other apps stay during a call, 0…1.
    var duckLevel: Float {
        didSet { defaults.set(duckLevel, forKey: "duckLevel"); applyMix() }
    }

    /// Show apps that haven't made a sound yet.
    var showOtherApps: Bool {
        didSet { defaults.set(showOtherApps, forKey: "showOtherApps") }
    }

    var maxVolume: Float { allowBoost ? 1.5 : 1 }

    // MARK: Mix state

    private(set) var soloID: String?
    /// Apps currently using the microphone.
    private(set) var callers: [AppChannel] = []
    /// The user chose "Don't lower" for the current call.
    private(set) var duckingPaused = false
    var isDucking: Bool { duckDuringCalls && !duckingPaused && !callers.isEmpty }

    var playingChannels: [AppChannel] { channels.filter(\.hasPlayed) }
    var otherChannels: [AppChannel] { channels.filter { !$0.hasPlayed } }
    var soloChannel: AppChannel? { soloID.flatMap { id in channels.first { $0.id == id } } }

    @ObservationIgnored private let monitor = ProcessMonitor()
    @ObservationIgnored private let engine = TapEngine()
    @ObservationIgnored private let store = SettingsStore()
    @ObservationIgnored private var channelsByID: [String: AppChannel] = [:]
    @ObservationIgnored private var heardFrom: Set<String> = []
    @ObservationIgnored private var hardwareListeners: [PropertyListener] = []
    @ObservationIgnored private var volumeListeners: [PropertyListener] = []
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var isDraggingSystemVolume = false
    @ObservationIgnored private var isDemo = false
    #if DEBUG
    @ObservationIgnored private var debugAllChannels: [AppChannel] = []
    #endif

    init() {
        defaults.register(defaults: [
            "allowBoost": false,
            "duckDuringCalls": true,
            "duckLevel": Float(0.3),
            "showOtherApps": true,
        ])
        allowBoost = defaults.bool(forKey: "allowBoost")
        duckDuringCalls = defaults.bool(forKey: "duckDuringCalls")
        duckLevel = defaults.float(forKey: "duckLevel")
        showOtherApps = defaults.bool(forKey: "showOtherApps")
        permission = AudioCapturePermission.status

        hardwareListeners = [
            PropertyListener(.system, .init(kAudioHardwarePropertyDevices)) { [weak self] in
                MainActor.assumeIsolated { self?.refreshDevices() }
            },
            PropertyListener(.system, .init(kAudioHardwarePropertyDefaultOutputDevice)) { [weak self] in
                MainActor.assumeIsolated { self?.refreshDevices() }
            },
        ]
        refreshDevices()

        monitor.onChange = { [weak self] processes in self?.processesChanged(processes) }
        monitor.start()
    }

    func shutdown() {
        store.save()
        engine.stopAll()
    }

    // MARK: - Permission

    func refreshPermission() {
        let status = AudioCapturePermission.status
        // The SPI can report "unknown" after a grant from System Settings until relaunch; never downgrade.
        guard status != permission, !(permission == .authorized && status == .unknown) else { return }
        permission = status
        if status == .authorized { channels.forEach(configureTap) }
    }

    func requestPermission() {
        if permission == .denied {
            AudioCapturePermission.openSystemSettings()
            return
        }
        AudioCapturePermission.request { [weak self] granted in
            guard let self else { return }
            permission = granted ? .authorized : .denied
            if granted { channels.forEach(configureTap) }
        }
    }

    // MARK: - Processes → channels

    private struct Group {
        var app: ResolvedApp
        var objects: [AudioObjectID] = []
        var playing = false
        var usingMic = false
    }

    private func processesChanged(_ processes: [AudioProcess]) {
        guard !isDemo else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier

        var groups: [String: Group] = [:]
        for process in processes where process.pid != ownPID {
            guard let app = AppResolver.resolve(process), app.key != ownBundleID else { continue }
            groups[app.key, default: Group(app: app)].objects.append(process.objectID)
            if process.isRunningOutput { groups[app.key]!.playing = true }
            if process.isRunningInput { groups[app.key]!.usingMic = true }
        }
        AppResolver.prune(keeping: Set(processes.map(\.pid)))

        for (id, group) in groups where group.playing { heardFrom.insert(id) }
        heardFrom.formIntersection(groups.keys)

        // Show apps that have played, that have saved settings, or that are ordinary Dock apps.
        let visible = groups.filter { id, group in
            heardFrom.contains(id) || store.hasCustomSettings(id) || group.app.isRegular
        }

        for (id, channel) in channelsByID where visible[id] == nil {
            engine.apply(nil, for: id, renderer: channel.renderer) { _ in }
            channelsByID[id] = nil
        }

        for (id, group) in visible {
            let isNew = channelsByID[id] == nil
            let channel = channelsByID[id] ?? makeChannel(for: group.app)
            channelsByID[id] = channel
            if channel.name != group.app.name { channel.name = group.app.name }
            if channel.isPlaying != group.playing { channel.isPlaying = group.playing }
            if channel.isUsingMic != group.usingMic { channel.isUsingMic = group.usingMic }
            let played = heardFrom.contains(id)
            let objects = group.objects.sorted()
            if isNew || channel.processObjectIDs != objects || channel.hasPlayed != played {
                channel.processObjectIDs = objects
                if channel.hasPlayed != played { channel.hasPlayed = played }
                configureTap(channel)
            }
        }

        let sorted = channelsByID.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        if sorted.map(\.id) != channels.map(\.id) { channels = sorted }
        applyMix()
    }

    private func makeChannel(for app: ResolvedApp) -> AppChannel {
        let channel = AppChannel(app: app, settings: store[app.key], maxVolume: maxVolume)
        channel.onSettingsChange = { [weak self] channel in
            guard let self else { return }
            let hadSettings = store.hasCustomSettings(channel.id)
            store[channel.id] = channel.settings
            // Touching an app that hasn't played yet arms its tap so the setting applies from its first sound.
            if hadSettings != store.hasCustomSettings(channel.id) { configureTap(channel) }
            applyMix(channel)
        }
        channel.onRouteChange = { [weak self] channel in self?.configureTap(channel) }
        return channel
    }

    /// Taps apps that have played or have custom settings; everything else is left untouched.
    private func configureTap(_ channel: AppChannel) {
        guard permission == .authorized, !isDemo else { return }
        let wanted = channel.hasPlayed || store.hasCustomSettings(channel.id)
        let device = channel.deviceUID.flatMap { uid in devices.first { $0.uid == uid } } ?? defaultDevice
        let configuration: TapEngine.Configuration? = {
            guard wanted, let device, !channel.processObjectIDs.isEmpty else { return nil }
            return .init(name: channel.name, processes: channel.processObjectIDs, device: device)
        }()
        engine.apply(configuration, for: channel.id, renderer: channel.renderer) { [weak channel] error in
            channel?.tapError = error.map { "\($0)" }
            channel?.isTapped = error == nil && configuration != nil
        }
    }

    func device(for channel: AppChannel) -> OutputDevice? {
        channel.deviceUID.flatMap { uid in devices.first { $0.uid == uid } }
    }

    // MARK: - Solo & ducking

    func toggleSolo(_ channel: AppChannel) {
        soloID = soloID == channel.id ? nil : channel.id
        applyMix()
    }

    func endSolo() {
        soloID = nil
        applyMix()
    }

    func pauseDuckingForThisCall() {
        duckingPaused = true
        applyMix()
    }

    /// Recomputes solo/duck state and pushes the resulting gain to every renderer.
    private func applyMix() {
        if let soloID, channelsByID[soloID] == nil { self.soloID = nil }
        let newCallers = channels.filter(\.isUsingMic)
        if newCallers.map(\.id) != callers.map(\.id) { callers = newCallers }
        if callers.isEmpty, duckingPaused { duckingPaused = false }
        channelsByID.values.forEach(applyMix)
    }

    private func applyMix(_ channel: AppChannel) {
        let soloed = soloID == channel.id
        let silenced = soloID != nil && !soloed
        let ducked = isDucking && !channel.isUsingMic && !soloed
        if channel.isSoloed != soloed { channel.isSoloed = soloed }
        if channel.isSilencedBySolo != silenced { channel.isSilencedBySolo = silenced }
        if channel.isDucked != ducked { channel.isDucked = ducked }
        channel.renderer.gain = channel.isMuted || silenced ? 0 : channel.volume
        channel.renderer.duck = ducked ? duckLevel : 1
    }

    func resetAllChannels() {
        endSolo()
        channels.forEach { $0.reset() }
        store.removeAll()
    }

    // MARK: - Devices & system volume

    private func refreshDevices() {
        let newDevices = AudioDevices.outputDevices()
        let defaultID = AudioDevices.defaultOutputID
        let newDefault = newDevices.first { $0.id == defaultID }
        let changed = newDevices != devices || newDefault != defaultDevice
        devices = newDevices
        defaultDevice = newDefault
        guard changed else { return }

        volumeListeners = (newDefault.map { device in
            AudioDevices.volumeListenerAddresses.map { address in
                PropertyListener(device.id, address) { [weak self] in
                    MainActor.assumeIsolated { self?.refreshSystemVolume() }
                }
            }
        }) ?? []
        refreshSystemVolume()
        channels.forEach(configureTap)
    }

    private func refreshSystemVolume() {
        guard let device = defaultDevice else { return }
        systemVolumeAdjustable = AudioDevices.canSetVolume(of: device.id)
        systemMuted = AudioDevices.isMuted(device.id)
        if !isDraggingSystemVolume {
            systemVolume = AudioDevices.volume(of: device.id) ?? 1
        }
    }

    func setSystemVolume(_ volume: Float) {
        guard let device = defaultDevice else { return }
        systemVolume = min(max(volume, 0), 1)
        AudioDevices.setVolume(systemVolume, of: device.id)
        if systemMuted, systemVolume > 0 { setSystemMuted(false) }
    }

    func setSystemVolumeDragging(_ dragging: Bool) {
        isDraggingSystemVolume = dragging
        if !dragging { refreshSystemVolume() }
    }

    func setSystemMuted(_ muted: Bool) {
        guard let device = defaultDevice else { return }
        AudioDevices.setMuted(muted, of: device.id)
        systemMuted = muted
    }

    func selectDefaultOutput(_ device: OutputDevice) {
        AudioDevices.setDefaultOutput(device.id)
    }

    // MARK: - Meters

    func setPanelVisible(_ visible: Bool) {
        isPanelVisible = visible
        meterTimer?.invalidate()
        meterTimer = nil
        guard visible else {
            channels.forEach { $0.level = 0 }
            systemLevel = 0
            return
        }
        refreshPermission()
        refreshSystemVolume()
        updates.checkIfDue()
        channels.forEach { _ = $0.renderer.takePeak() }
        let timer = Timer(timeInterval: 1 / 40, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickMeters() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func tickMeters() {
        var loudest: Float = 0
        for channel in channels {
            let peak = channel.renderer.takePeak()
            let post = peak * channel.renderer.gain * channel.renderer.duck
            loudest = max(loudest, post)
            let target = Self.meterPosition(peak)
            let next = target > channel.level ? target : max(0, channel.level - 0.035)
            if abs(next - channel.level) > 0.001 { channel.level = next }
        }
        let target = Self.meterPosition(loudest)
        let next = target > systemLevel ? target : max(0, systemLevel - 0.035)
        if abs(next - systemLevel) > 0.001 { systemLevel = next }
    }

    /// Maps a linear peak to a 0…1 meter position over a 54 dB window.
    private static func meterPosition(_ peak: Float) -> Float {
        guard peak > 0 else { return 0 }
        let db = 20 * log10(peak)
        return min(max((db + 54) / 54, 0), 1)
    }

    // MARK: - Launch at login

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Faders: launch at login: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    #if DEBUG
    /// Fills the mixer with fake channels for UI snapshots. Never touches the HAL.
    func debugInjectDemoChannels() {
        isDemo = true
        permission = .authorized
        let demo: [(String, Float, Bool, Float, Bool, String?)] = [
            ("com.apple.Safari", 0.72, false, 0.82, true, nil),
            ("com.apple.Music", 1.0, false, 0.64, true, devices.last?.uid),
            ("com.tinyspeck.slackmacgap", 0.35, true, 0, false, nil),
            ("com.apple.TV", 1.32, false, 0.9, true, nil),
            ("com.apple.FaceTime", 0.9, false, 0, false, nil),
        ]
        channels = demo.enumerated().map { index, item in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.0)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? item.0
            let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
            let app = ResolvedApp(key: item.0, name: name, pid: pid_t(index + 1), icon: icon)
            let channel = AppChannel(app: app, settings: ChannelSettings(volume: item.1, isMuted: item.2, deviceUID: item.5), maxVolume: maxVolume)
            channel.level = item.3
            channel.isPlaying = item.4
            channel.hasPlayed = index < 4
            channel.isTapped = channel.hasPlayed
            channel.isUsingMic = item.0 == "com.apple.FaceTime" && ProcessInfo.processInfo.environment["FADERS_DEMO_CALL"] != nil
            channelsByID[channel.id] = channel
            return channel
        }
        if ProcessInfo.processInfo.environment["FADERS_DEMO_SOLO"] != nil { soloID = "com.apple.Music" }
        applyMix()
    }

    /// Puts the model into a scripted state for the demo renderer. Never touches the HAL.
    func debugBeginDemo(devices: [OutputDevice]) {
        isDemo = true
        permission = .authorized
        duckDuringCalls = true
        allowBoost = false
        showOtherApps = false
        self.devices = devices
        defaultDevice = devices.first
        channels = []
    }

    func debugSetChannels(_ list: [AppChannel]) {
        channelsByID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        if list.map(\.id) != channels.map(\.id) { channels = list }
    }

    func debugSetSystem(volume: Float, level: Float) {
        systemVolume = volume
        systemLevel = level
    }

    func debugSetSolo(_ id: String?) {
        soloID = id
    }

    func debugApplyMix() { applyMix() }

    func debugSetChannels(count: Int) {
        if debugAllChannels.isEmpty { debugAllChannels = channels }
        channels = Array(debugAllChannels.prefix(count))
        systemLevel = 0.7
    }
    #endif
}
