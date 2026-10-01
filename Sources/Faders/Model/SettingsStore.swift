import Foundation

struct ChannelSettings: Codable, Equatable {
    var volume: Float = 1
    var isMuted = false
    /// `nil` follows the system default output.
    var deviceUID: String?

    var isDefault: Bool { self == ChannelSettings() }
}

/// Per-app settings keyed by bundle identifier, persisted in UserDefaults.
@MainActor
final class SettingsStore {
    private let key = "channelSettings.v1"
    private var values: [String: ChannelSettings]
    private var saveScheduled = false

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: ChannelSettings].self, from: data) {
            values = decoded
        } else {
            values = [:]
        }
    }

    subscript(id: String) -> ChannelSettings {
        get { values[id] ?? ChannelSettings() }
        set {
            let old = values[id]
            values[id] = newValue.isDefault ? nil : newValue
            if values[id] != old { scheduleSave() }
        }
    }

    func hasCustomSettings(_ id: String) -> Bool { values[id] != nil }

    func removeAll() {
        values.removeAll()
        scheduleSave()
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    func save() {
        saveScheduled = false
        guard let data = try? JSONEncoder().encode(values) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
