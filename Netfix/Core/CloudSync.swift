import Foundation

/// Keeps preferences (API keys included) and watch progress the same on every Mac signed in to the
/// same iCloud account, through plain files in iCloud Drive → Netfix.
///
/// As with the files on the network disk, each Mac writes only files that carry its own id, so two
/// Macs never overwrite each other and iCloud has no conflicts to resolve; reading merges all of
/// them and the most recent change to each value wins.
enum CloudSync {

    struct Stamped: Codable, Equatable {
        var value: String
        var updatedAt: Date
    }

    struct SettingsState: Codable {
        var device: String
        var deviceID: String
        var updated: Date
        var values: [String: Stamped]
    }

    /// The Netfix folder in iCloud Drive, or nil when iCloud Drive is turned off on this Mac.
    /// Touches the disk, so call it away from the main thread.
    static var directory: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: drive.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        let dir = drive.appendingPathComponent("Netfix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
    }

    /// Asks iCloud to fetch files that exist in the account but are not on this Mac yet. They show
    /// up as hidden ".name.icloud" placeholders; the real file is there on a later pass.
    static func requestDownloads(in dir: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(".") && name.hasSuffix(".icloud") {
            let real = String(name.dropFirst().dropLast(".icloud".count))
            try? FileManager.default.startDownloadingUbiquitousItem(at: dir.appendingPathComponent(real))
        }
    }

    static func readOtherSettings(in dir: URL, ownDeviceID: String) -> [SettingsState] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("settings-"), name.hasSuffix(".json"), !name.contains(ownDeviceID) else { return nil }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder.iso.decode(SettingsState.self, from: data)
        }
    }

    @discardableResult
    static func write(_ state: SettingsState, in dir: URL) -> Bool {
        let url = dir.appendingPathComponent("settings-\(state.deviceID).json")
        // Rewriting an unchanged file would make iCloud upload it again for nothing.
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONDecoder.iso.decode(SettingsState.self, from: data),
           existing.values == state.values {
            return true
        }
        guard let data = try? JSONEncoder.pretty.encode(state) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
