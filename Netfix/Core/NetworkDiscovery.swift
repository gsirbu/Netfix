import Foundation
import Network
import NetFS

struct DiscoveredShare: Identifiable, Hashable {
    var host: String
    var hostName: String?
    var share: String
    var id: String { "\(host)/\(share)" }
    var url: String { "smb://\(host)/\(share.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? share)" }
}

struct DiscoveredHost: Identifiable, Hashable {
    var address: String
    var name: String?
    var shares: [String]
    /// False when the server refused a guest listing and wants a login.
    var guestAllowed: Bool
    var id: String { address }
}

enum NetworkDiscovery {

    // MARK: - Finding servers

    /// Every machine on the local subnets that answers on the SMB port, with the shares it offers to guests.
    static func findServers() async -> [DiscoveredHost] {
        let candidates = localCandidates()
        var open: [String] = []
        await withTaskGroup(of: String?.self) { group in
            for address in candidates {
                group.addTask { await isPortOpen(host: address, port: 445, timeout: 0.9) ? address : nil }
            }
            for await hit in group {
                if let hit { open.append(hit) }
            }
        }
        open.sort { $0.compare($1, options: .numeric) == .orderedAscending }

        var hosts: [DiscoveredHost] = []
        for address in open {
            let listing = listShares(host: address)
            hosts.append(DiscoveredHost(address: address, name: reverseName(address),
                                        shares: listing ?? [], guestAllowed: listing != nil))
        }
        return hosts
    }

    /// Addresses of the /24 around each of this Mac's private IPv4 addresses, minus its own.
    private static func localCandidates() -> [String] {
        var own: Set<String> = []
        var result: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }

        var prefixes: Set<String> = []
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(interface.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = interface.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".")
            guard parts.count == 4 else { continue }
            let isPrivate = ip.hasPrefix("192.168.") || ip.hasPrefix("10.") ||
                (ip.hasPrefix("172.") && (16...31).contains(Int(parts[1]) ?? 0))
            guard isPrivate else { continue }
            own.insert(ip)
            prefixes.insert(parts[0...2].joined(separator: "."))
        }
        for prefix in prefixes.sorted() {
            for last in 1...254 {
                let ip = "\(prefix).\(last)"
                if !own.contains(ip) { result.append(ip) }
            }
        }
        return result
    }

    /// Resumes a continuation exactly once, whichever of several callbacks gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private static func isPortOpen(host: String, port: UInt16, timeout: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let once = Once()
            let finish: @Sendable (Bool) -> Void = { value in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled, .waiting: finish(false)
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    private static func reverseName(_ address: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &info) == 0, let first = info else { return nil }
        defer { freeaddrinfo(info) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        let name = String(cString: host)
        return name.isEmpty ? nil : name.replacingOccurrences(of: ".local", with: "")
    }

    // MARK: - Listing shares

    /// Disk shares a server shows to a guest; nil when it refuses guests.
    static func listShares(host: String) -> [String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        process.arguments = ["view", "-g", "//\(host)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else { return nil }
        return parseShareListing(output)
    }

    static func parseShareListing(_ output: String) -> [String] {
        var shares: [String] = []
        for line in output.components(separatedBy: .newlines) {
            guard let m = NameParser.regexMatch(#"^(.+?)\s{2,}(Disk|Pipe|Printer)\b"#, in: line) else { continue }
            let name = m.groups[0].trimmingCharacters(in: .whitespaces)
            if m.groups[1] == "Disk" && !name.hasSuffix("$") { shares.append(name) }
        }
        return shares
    }

    // MARK: - Mounted volumes

    struct MountedVolume: Hashable {
        var mountPoint: URL
        var remountURL: URL
    }

    /// Network shares the Mac already has mounted (in Finder or by us).
    static func mountedNetworkVolumes() -> [MountedVolume] {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey, .volumeIsLocalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { volume in
            guard let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == false,
                  let remount = values.volumeURLForRemounting else { return nil }
            return MountedVolume(mountPoint: volume, remountURL: remount)
        }
    }

    /// "smb://host/share" without user names, lowercased host, for comparisons.
    static func canonical(_ url: URL) -> String {
        let scheme = (url.scheme ?? "smb").lowercased()
        let host = (url.host ?? "").lowercased()
        let share = url.pathComponents.first(where: { $0 != "/" }) ?? ""
        return "\(scheme)://\(host)/\(share)"
    }

    static func canonical(_ string: String) -> String {
        guard let url = URL(string: string) else { return string.lowercased() }
        return canonical(url)
    }

    static func mountPoint(for remountURL: String) -> URL? {
        let wanted = canonical(remountURL).lowercased()
        return mountedNetworkVolumes().first { canonical($0.remountURL).lowercased() == wanted }?.mountPoint
    }

    // MARK: - Mounting

    enum MountError: LocalizedError {
        case badURL
        case failed(Int32)
        var errorDescription: String? {
            switch self {
            case .badURL: return "That network address is not valid."
            case .failed(let code): return "The disk could not be connected (error \(code))."
            }
        }
    }

    /// Mounts a share (or returns where it already is). Tries guest silently first,
    /// then lets macOS ask for a name and password if `allowUI` is set.
    static func mount(_ remountURL: String, allowUI: Bool) async throws -> URL {
        if let existing = mountPoint(for: remountURL) { return existing }
        guard let url = URL(string: canonical(remountURL)) else { throw MountError.badURL }

        do {
            return try await mountOnce(url, guest: true, allowUI: false)
        } catch {
            if let existing = mountPoint(for: remountURL) { return existing }
            guard allowUI else { throw error }
            return try await mountOnce(url, guest: false, allowUI: true)
        }
    }

    private static func mountOnce(_ url: URL, guest: Bool, allowUI: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let openOptions = NSMutableDictionary()
            openOptions["UIOption"] = allowUI ? "AllowUI" : "NoUI"
            if guest { openOptions["Guest"] = true }
            let mountOptions = NSMutableDictionary()
            mountOptions["SoftMount"] = true

            var requestID: AsyncRequestID?
            let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil,
                                            openOptions as CFMutableDictionary,
                                            mountOptions as CFMutableDictionary,
                                            &requestID, DispatchQueue.global(qos: .userInitiated)) { status, _, mountPoints in
                if status == 0 || status == EEXIST,
                   let paths = mountPoints as? [String], let first = paths.first {
                    continuation.resume(returning: URL(fileURLWithPath: first))
                } else if let existing = mountPoint(for: url.absoluteString) {
                    continuation.resume(returning: existing)
                } else {
                    continuation.resume(throwing: MountError.failed(status))
                }
            }
            if status != 0 {
                continuation.resume(throwing: MountError.failed(status))
            }
        }
    }
}
