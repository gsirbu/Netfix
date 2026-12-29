import Foundation
import AppKit
import Observation
import Security

/// Finds newer versions of Netfix among the releases of its GitHub repository and installs them in
/// place: download the zip, check it really is Netfix, swap the app bundle, start the new one.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        /// 0…1
        case downloading(Double)
        case installing
        case failed(String)
    }

    var phase: Phase = .idle
    var lastChecked: Date?

    /// "owner/name", from the app's Info.plist. Empty means updates are not set up.
    let repository: String
    let currentVersion: String

    @ObservationIgnored private var assetURL: URL?
    @ObservationIgnored private var timer: Timer?
    /// Keeps nothing on disk, so a check never answers from an earlier, outdated reply.
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        repository = (info["NetfixUpdateRepository"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        currentVersion = info["CFBundleShortVersionString"] as? String ?? "0"
    }

    var isConfigured: Bool { repository.contains("/") }

    var availableVersion: String? {
        if case .available(let version) = phase { return version }
        return nil
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    /// Looks shortly after launch and then a few times a day.
    func start() {
        guard isConfigured, timer == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(6))
            await check()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isBusy, self.availableVersion == nil else { return }
                await self.check()
            }
        }
    }

    // MARK: - Checking

    private struct Release: Decodable {
        struct Asset: Decodable {
            var name: String
            var browser_download_url: URL
        }
        var tag_name: String
        var assets: [Asset]
    }

    func check() async {
        guard isConfigured, !isBusy else { return }
        phase = .checking
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.timeoutInterval = 20
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            lastChecked = Date()
            if status == 404 {
                // No release published yet.
                phase = .upToDate
                return
            }
            guard status == 200 else { throw UpdateError.message("GitHub answered with status \(status).") }
            let release = try JSONDecoder().decode(Release.self, from: data)
            let version = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard Self.isNewer(version, than: currentVersion),
                  let asset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }) else {
                phase = .upToDate
                return
            }
            assetURL = asset.browser_download_url
            phase = .available(version)
        } catch {
            phase = .failed("Could not check for updates: \(error.localizedDescription)")
        }
    }

    /// Compares dotted version numbers piece by piece: 1.10 is newer than 1.9.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        func numbers(_ text: String) -> [Int] {
            text.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = numbers(candidate), b = numbers(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Installing

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }

    /// Downloads the available version, replaces this copy of the app with it and restarts.
    func install() async {
        guard case .available(let version) = phase, let assetURL else { return }
        let target = Bundle.main.bundleURL
        do {
            guard target.pathExtension == "app" else {
                throw UpdateError.message("This copy of Netfix is not an app bundle and cannot update itself.")
            }
            // macOS runs an app straight out of a download from a hidden read-only copy.
            guard !target.path.contains("/AppTranslocation/"),
                  FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
                throw UpdateError.message("Move Netfix to the Applications folder first, then update.")
            }

            phase = .downloading(0)
            let zip = try await download(assetURL)
            phase = .installing

            let bundleID = Bundle.main.bundleIdentifier ?? ""
            let fresh = try await Task.detached(priority: .userInitiated) {
                try Self.unpackAndVerify(zip: zip, bundleID: bundleID, version: version)
            }.value

            Library.shared.saveNow()
            await Library.shared.pushSync()

            // Put the new app where the old one is, keeping the old one until the swap has worked.
            let old = target.deletingLastPathComponent().appendingPathComponent(".Netfix-previous-\(UUID().uuidString).app")
            try FileManager.default.moveItem(at: target, to: old)
            do {
                try FileManager.default.moveItem(at: fresh, to: target)
            } catch {
                try? FileManager.default.moveItem(at: old, to: target)
                throw error
            }
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())

            relaunch(target)
        } catch {
            phase = .failed("The update could not be installed: \(error.localizedDescription)")
        }
    }

    private func download(_ url: URL) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NetfixUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Netfix.zip")

        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        let shown = PercentBox()
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: url) { temporary, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let temporary, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    continuation.resume(throwing: UpdateError.message("The download did not start."))
                    return
                }
                do {
                    // The system deletes its temporary file as soon as this handler returns.
                    try FileManager.default.moveItem(at: temporary, to: file)
                    continuation.resume(returning: file)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                let fraction = progress.fractionCompleted
                guard shown.advance(to: Int(fraction * 100)) else { return }
                Task { @MainActor in
                    if case .downloading = self.phase { self.phase = .downloading(fraction) }
                }
            }
            task.resume()
        }
    }

    /// Lets the progress callback, which fires for every chunk, report only whole-percent steps.
    private final class PercentBox: @unchecked Sendable {
        private let lock = NSLock()
        private var last = -1

        func advance(to percent: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard percent > last else { return false }
            last = percent
            return true
        }
    }

    /// Unzips next to the download and makes sure the result is a properly signed Netfix of the
    /// expected version. Returns the unpacked app.
    private nonisolated static func unpackAndVerify(zip: URL, bundleID: String, version: String) throws -> URL {
        let dir = zip.deletingLastPathComponent().appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        let apps = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" } ?? []
        guard let app = apps.first, let bundle = Bundle(url: app) else {
            throw UpdateError.message("The download does not contain the app.")
        }
        guard bundle.bundleIdentifier == bundleID else {
            throw UpdateError.message("The download is not Netfix.")
        }
        let found = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard found == version else {
            throw UpdateError.message("The download is version \(found), not \(version).")
        }
        try verifySignature(of: app)
        return app
    }

    /// The download must be intact and, when this copy is signed with a certificate, signed with
    /// the same one: that is what makes it "the same app" to macOS, and what keeps a zip from
    /// anywhere else from being installed as an update.
    private nonisolated static func verifySignature(of app: URL) throws {
        var candidate: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess, let candidate else {
            throw UpdateError.message("The download could not be checked.")
        }

        var requirement: SecRequirement?
        var running: SecCode?
        var runningStatic: SecStaticCode?
        if SecCodeCopySelf([], &running) == errSecSuccess, let running,
           SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic {
            var information: CFDictionary?
            SecCodeCopySigningInformation(runningStatic, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
            let flags = (information as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 ?? 0
            // An ad-hoc copy has no signer to compare with; its requirement is just its own hash.
            if flags & SecCodeSignatureFlags.adhoc.rawValue == 0 {
                SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement)
            }
        }

        let checks = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(candidate, checks, requirement)
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw UpdateError.message("The download is not a valid copy of Netfix (\(reason)).")
        }
    }

    /// For the `--verify-update` diagnostic mode.
    nonisolated static func verificationResult(for app: URL) -> String {
        do {
            try verifySignature(of: app)
            return "accepted"
        } catch {
            return "refused: \(error.localizedDescription)"
        }
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.message("\((tool as NSString).lastPathComponent) failed (\(process.terminationStatus)).")
        }
    }

    /// Starts the new copy once this one has quit.
    private func relaunch(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"",
                             String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
