import AppKit
import Observation

/// Checks GitHub Releases for a newer version of Faders.
@MainActor
@Observable
final class UpdateChecker {
    static let repository = "0x1p0/faders"

    struct Release: Equatable {
        let version: String
        let pageURL: URL
        let downloadURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var lastChecked: Date? {
        didSet { defaults.set(lastChecked, forKey: "updates.lastChecked") }
    }

    var checksAutomatically: Bool {
        didSet {
            defaults.set(checksAutomatically, forKey: "updates.automatic")
            if checksAutomatically { checkIfDue() }
        }
    }

    /// A version the user dismissed; its banner stays hidden until a newer one ships.
    private var dismissedVersion: String? {
        didSet { defaults.set(dismissedVersion, forKey: "updates.dismissed") }
    }

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// A newer release worth showing a banner for.
    var availableRelease: Release? {
        guard case .available(let release) = state, release.version != dismissedVersion else { return nil }
        return release
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private static let interval: TimeInterval = 6 * 60 * 60

    init() {
        defaults.register(defaults: ["updates.automatic": true])
        checksAutomatically = defaults.bool(forKey: "updates.automatic")
        lastChecked = defaults.object(forKey: "updates.lastChecked") as? Date
        dismissedVersion = defaults.string(forKey: "updates.dismissed")

        // Offscreen renders (snapshots, demo video) must never show real update state.
        let env = ProcessInfo.processInfo.environment
        guard env["FADERS_SNAPSHOT"] == nil, env["FADERS_DEMO_VIDEO"] == nil, env["FADERS_PANEL_TEST"] == nil else { return }

        // Give launch a moment, then keep checking in the background.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.checkIfDue(force: true) }
        let timer = Timer(timeInterval: 60 * 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func checkIfDue(force: Bool = false) {
        guard checksAutomatically, state != .checking else { return }
        if !force, let lastChecked, Date().timeIntervalSince(lastChecked) < Self.interval { return }
        Task { await check() }
    }

    func check() async {
        guard state != .checking else { return }
        state = .checking
        do {
            state = try await fetchLatest().map { .available($0) } ?? .upToDate
            lastChecked = Date()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func download() {
        guard case .available(let release) = state else { return }
        NSWorkspace.shared.open(release.downloadURL ?? release.pageURL)
    }

    func dismiss() {
        if case .available(let release) = state { dismissedVersion = release.version }
    }

    // MARK: Networking

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    /// Returns the latest release if it's newer than this build, `nil` if we're current.
    private func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Faders/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil } // No releases published yet.
        guard status == 200 else { throw URLError(.badServerResponse) }

        let latest = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !latest.draft, !latest.prerelease else { return nil }
        let version = latest.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard Self.isVersion(version, newerThan: currentVersion) else { return nil }
        let dmg = latest.assets.first { $0.name.lowercased().hasSuffix(".dmg") }?.browser_download_url
        return Release(version: version, pageURL: latest.html_url, downloadURL: dmg)
    }

    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        candidate.compare(current, options: .numeric) == .orderedDescending
    }
}
