import Foundation
import Observation

/// User preferences, kept in UserDefaults and shared with the other Macs through iCloud Drive.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    var tmdbKey: String { didSet { save("tmdbKey", tmdbKey) } }
    var omdbKey: String { didSet { save("omdbKey", omdbKey) } }
    var openSubtitlesKey: String { didSet { save("openSubtitlesKey", openSubtitlesKey) } }
    var openSubtitlesUser: String { didSet { save("openSubtitlesUser", openSubtitlesUser) } }
    var openSubtitlesPassword: String { didSet { save("openSubtitlesPassword", openSubtitlesPassword) } }
    /// Comma-separated two-letter codes, most wanted first.
    var subtitleLanguages: String { didSet { save("subtitleLanguages", subtitleLanguages) } }
    var autoDownloadSubtitles: Bool { didSet { save("autoDownloadSubtitles", autoDownloadSubtitles) } }
    var autoPlayNextEpisode: Bool { didSet { save("autoPlayNextEpisode", autoPlayNextEpisode) } }
    var volume: Double { didSet { save("volume", volume) } }
    /// 1 is the normal subtitle size. Kept per Mac, since screens differ.
    var subtitleScale: Double { didSet { save("subtitleScale", subtitleScale) } }

    let deviceID: String
    let deviceName: String

    /// Preferences that travel between Macs. Volume and the device id stay local.
    static let syncedKeys = ["tmdbKey", "omdbKey", "openSubtitlesKey", "openSubtitlesUser", "openSubtitlesPassword",
                             "subtitleLanguages", "autoDownloadSubtitles", "autoPlayNextEpisode"]
    private static let defaults: [String: String] = ["subtitleLanguages": "en,ro", "autoDownloadSubtitles": "true",
                                                     "autoPlayNextEpisode": "true"]

    /// Called after a synced preference was changed on this Mac.
    @ObservationIgnored var onSyncedChange: (() -> Void)?
    /// When each synced preference was last changed (seconds since 1970); the newest change wins between Macs.
    @ObservationIgnored private var stamps: [String: Double] = [:]
    @ObservationIgnored private var applyingRemote = false

    private init() {
        let d = UserDefaults.standard
        tmdbKey = d.string(forKey: "tmdbKey") ?? ""
        omdbKey = d.string(forKey: "omdbKey") ?? ""
        openSubtitlesKey = d.string(forKey: "openSubtitlesKey") ?? ""
        openSubtitlesUser = d.string(forKey: "openSubtitlesUser") ?? ""
        openSubtitlesPassword = d.string(forKey: "openSubtitlesPassword") ?? ""
        subtitleLanguages = d.string(forKey: "subtitleLanguages") ?? "en,ro"
        autoDownloadSubtitles = d.object(forKey: "autoDownloadSubtitles") as? Bool ?? true
        autoPlayNextEpisode = d.object(forKey: "autoPlayNextEpisode") as? Bool ?? true
        volume = d.object(forKey: "volume") as? Double ?? 100
        subtitleScale = d.object(forKey: "subtitleScale") as? Double ?? 1

        if let existing = d.string(forKey: "deviceID") {
            deviceID = existing
        } else {
            deviceID = UUID().uuidString.lowercased()
            d.set(deviceID, forKey: "deviceID")
        }
        deviceName = Host.current().localizedName ?? "Mac"

        stamps = d.dictionary(forKey: "syncStamps") as? [String: Double] ?? [:]
        // Values entered before syncing existed count as changed now, so they reach the other Mac.
        var stamped = false
        for key in Self.syncedKeys where stamps[key] == nil && string(for: key) != (Self.defaults[key] ?? "") {
            stamps[key] = Date().timeIntervalSince1970
            stamped = true
        }
        if stamped { d.set(stamps, forKey: "syncStamps") }
    }

    private func save(_ key: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: key)
        guard !applyingRemote, Self.syncedKeys.contains(key) else { return }
        stamps[key] = Date().timeIntervalSince1970
        UserDefaults.standard.set(stamps, forKey: "syncStamps")
        onSyncedChange?()
    }

    // MARK: - Sync between Macs

    private func string(for key: String) -> String {
        switch key {
        case "tmdbKey": return tmdbKey
        case "omdbKey": return omdbKey
        case "openSubtitlesKey": return openSubtitlesKey
        case "openSubtitlesUser": return openSubtitlesUser
        case "openSubtitlesPassword": return openSubtitlesPassword
        case "subtitleLanguages": return subtitleLanguages
        case "autoDownloadSubtitles": return autoDownloadSubtitles ? "true" : "false"
        case "autoPlayNextEpisode": return autoPlayNextEpisode ? "true" : "false"
        default: return ""
        }
    }

    private func set(_ key: String, to value: String) {
        switch key {
        case "tmdbKey": tmdbKey = value
        case "omdbKey": omdbKey = value
        case "openSubtitlesKey": openSubtitlesKey = value
        case "openSubtitlesUser": openSubtitlesUser = value
        case "openSubtitlesPassword": openSubtitlesPassword = value
        case "subtitleLanguages": subtitleLanguages = value
        case "autoDownloadSubtitles": autoDownloadSubtitles = value == "true"
        case "autoPlayNextEpisode": autoPlayNextEpisode = value == "true"
        default: break
        }
    }

    /// Every synced preference that was ever changed, with the time of the change.
    func syncedValues() -> [String: CloudSync.Stamped] {
        var result: [String: CloudSync.Stamped] = [:]
        for key in Self.syncedKeys {
            guard let stamp = stamps[key] else { continue }
            result[key] = CloudSync.Stamped(value: string(for: key), updatedAt: Date(timeIntervalSince1970: stamp))
        }
        return result
    }

    /// Takes over values another Mac changed more recently. Returns the keys that changed here.
    @discardableResult
    func apply(remote: [String: CloudSync.Stamped]) -> Set<String> {
        var changed = Set<String>()
        applyingRemote = true
        defer { applyingRemote = false }
        for (key, incoming) in remote where Self.syncedKeys.contains(key) {
            // The files keep whole seconds, so a value read back must not look newer than itself.
            let theirs = incoming.updatedAt.timeIntervalSince1970
            guard theirs > (stamps[key] ?? 0) + 1 else { continue }
            stamps[key] = theirs
            if string(for: key) != incoming.value {
                set(key, to: incoming.value)
                changed.insert(key)
            }
        }
        UserDefaults.standard.set(stamps, forKey: "syncStamps")
        return changed
    }

    var preferredLanguages: [String] {
        let codes = subtitleLanguages
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .compactMap { Format.languageCode(String($0)) }
        return codes.isEmpty ? ["en", "ro"] : codes
    }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Netfix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Netfix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
