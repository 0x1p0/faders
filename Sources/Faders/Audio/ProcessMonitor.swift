import AppKit
import CoreAudio

/// A process known to the audio HAL.
struct AudioProcess: Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isRunningOutput: Bool
    let isRunningInput: Bool
}

/// Watches the HAL's process list and each process's output state.
@MainActor
final class ProcessMonitor {
    var onChange: (([AudioProcess]) -> Void)?

    private var listListener: PropertyListener?
    private var stateListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var reloadScheduled = false

    func start() {
        listListener = PropertyListener(.system, .init(kAudioHardwarePropertyProcessObjectList)) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        reload()
    }

    /// Coalesces bursts of HAL notifications into a single reload.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.reloadScheduled = false
                self?.reload()
            }
        }
    }

    func reload() {
        let ids = CA.objectIDs(.system, .init(kAudioHardwarePropertyProcessObjectList))
        let current = Set(ids)

        for id in stateListeners.keys where !current.contains(id) {
            stateListeners.removeValue(forKey: id)?.forEach { $0.invalidate() }
        }
        for id in ids where stateListeners[id] == nil {
            stateListeners[id] = [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput].map { selector in
                PropertyListener(id, .init(selector)) { [weak self] in
                    MainActor.assumeIsolated { self?.scheduleReload() }
                }
            }
        }

        let processes = ids.compactMap { id -> AudioProcess? in
            guard let pid = try? CA.get(id, .init(kAudioProcessPropertyPID), default: pid_t(-1)), pid > 0 else { return nil }
            let output = (try? CA.get(id, .init(kAudioProcessPropertyIsRunningOutput), default: UInt32(0))) ?? 0
            let input = (try? CA.get(id, .init(kAudioProcessPropertyIsRunningInput), default: UInt32(0))) ?? 0
            return AudioProcess(
                objectID: id,
                pid: pid,
                bundleID: CA.string(id, .init(kAudioProcessPropertyBundleID)),
                isRunningOutput: output != 0,
                isRunningInput: input != 0
            )
        }
        onChange?(processes)
    }
}

/// The user-facing app an audio process belongs to.
struct ResolvedApp {
    let key: String
    let name: String
    let pid: pid_t
    let icon: NSImage
    /// A normal Dock app (as opposed to a menu bar extra or background agent).
    var isRegular = true
}

/// Maps helper processes (Chrome Helper, WebKit.WebContent, Electron renderers…) to the app the user sees.
@MainActor
enum AppResolver {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t

    private static let responsiblePID: ResponsibleFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    private static var cache: [pid_t: ResolvedApp?] = [:]

    static func resolve(_ process: AudioProcess) -> ResolvedApp? {
        if let cached = cache[process.pid] { return cached }
        let resolved = lookup(process)
        cache[process.pid] = resolved
        return resolved
    }

    static func prune(keeping pids: Set<pid_t>) {
        cache = cache.filter { pids.contains($0.key) }
    }

    private static func lookup(_ process: AudioProcess) -> ResolvedApp? {
        // Who to credit, in order: the responsible process (what TCC and Activity Monitor attribute
        // helpers to), the process itself, then its parents (for CLI tools like `afplay` in Terminal).
        var seeds = [pid_t]()
        if let responsible = responsiblePID?(process.pid), responsible > 0, responsible != process.pid {
            seeds.append(responsible)
        }
        seeds.append(process.pid)
        var candidates = seeds
        for seed in seeds {
            var pid = seed
            for _ in 0..<8 {
                guard let parent = parentPID(of: pid) else { break }
                candidates.append(parent)
                pid = parent
            }
        }

        for pid in candidates {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            if let host = hostApp(containing: app) { return host }
            // Bare XPC services (WebKit.GPU etc.) aren't something a user would recognise.
            if app.activationPolicy != .prohibited, app.bundleURL?.pathExtension == "app" { return make(app) }
        }
        if let bundleID = process.bundleID,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
               .first(where: { $0.activationPolicy != .prohibited }) {
            return make(app)
        }
        return nil
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    /// For helpers nested inside another bundle (`Foo.app/Contents/Frameworks/Foo Helper.app`), returns the outer app.
    private static func hostApp(containing app: NSRunningApplication) -> ResolvedApp? {
        guard let path = app.bundleURL?.path, let range = path.range(of: ".app/") else { return nil }
        let hostPath = String(path[..<range.lowerBound]) + ".app"
        guard let bundleID = Bundle(path: hostPath)?.bundleIdentifier else { return nil }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return make(running)
        }
        let name = FileManager.default.displayName(atPath: hostPath).replacingOccurrences(of: ".app", with: "")
        return ResolvedApp(key: bundleID, name: name, pid: app.processIdentifier, icon: NSWorkspace.shared.icon(forFile: hostPath), isRegular: false)
    }

    private static func make(_ app: NSRunningApplication) -> ResolvedApp {
        let name = app.localizedName
            ?? app.bundleURL?.deletingPathExtension().lastPathComponent
            ?? "PID \(app.processIdentifier)"
        let icon = app.icon ?? NSWorkspace.shared.icon(for: .application)
        return ResolvedApp(
            key: app.bundleIdentifier ?? "pid.\(app.processIdentifier)",
            name: name,
            pid: app.processIdentifier,
            icon: icon,
            isRegular: app.activationPolicy == .regular
        )
    }
}
