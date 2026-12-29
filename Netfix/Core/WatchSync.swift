import Foundation

/// Shares "where did I stop" between Macs through small files, kept both on the network disk itself
/// (`.netfix` folder) and in iCloud Drive (see `CloudSync`).
///
/// Each Mac writes only its own file (`watch-<device>.json`), so two Macs never fight over
/// one file; reading merges every file and keeps the most recent entry for each film.
enum WatchSync {

    struct DeviceState: Codable {
        var device: String
        var deviceID: String
        var updated: Date
        var entries: [String: WatchEntry]
        /// File key → title id chosen by hand ("Fix match").
        var matches: [String: String]
    }

    static func directory(volumeRoot: URL) -> URL {
        volumeRoot.appendingPathComponent(".netfix", isDirectory: true)
    }

    /// Entries written by the other Macs.
    static func readOthers(directory dir: URL, ownDeviceID: String) -> [DeviceState] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("watch-"), name.hasSuffix(".json"), !name.contains(ownDeviceID) else { return nil }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder.iso.decode(DeviceState.self, from: data)
        }
    }

    @discardableResult
    static func write(_ state: DeviceState, directory dir: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder.pretty.encode(state)
            try data.write(to: dir.appendingPathComponent("watch-\(state.deviceID).json"), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Merges `incoming` into `local`; the newer entry wins. Returns true if anything changed.
    static func merge(_ incoming: [String: WatchEntry], into local: inout [String: WatchEntry]) -> Bool {
        var changed = false
        for (key, entry) in incoming {
            if let mine = local[key], mine.updatedAt >= entry.updatedAt { continue }
            local[key] = entry
            changed = true
        }
        return changed
    }
}
