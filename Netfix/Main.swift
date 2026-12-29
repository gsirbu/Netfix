import SwiftUI
import AppKit

@main
enum Main {
    static func main() {
        // Diagnostic modes, run from Terminal: Netfix --scan <folder>, --probe <file>, --discover, --selftest.
        if Diagnostics.run(CommandLine.arguments) { return }
        NetfixApp.main()
    }
}

struct NetfixApp: App {
    @State private var library = Library.shared
    @State private var navigator = Navigator()

    var body: some Scene {
        Window("Netfix", id: "main") {
            RootView()
                .environment(library)
                .environment(navigator)
                .frame(minWidth: 1020, minHeight: 660)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { UpdatePrompt.checkNow() }
                    .disabled(!Updater.shared.isConfigured)
            }
            CommandMenu("Library") {
                Button("Scan for New Films") { Task { await library.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Search the Network for Disks") { Task { await library.discoverAndAdd() } }
                Button("Add Folder…") { SourcePicker.pickFolder(library: library) }
            }
        }

        Settings {
            SettingsView()
                .environment(library)
                .preferredColorScheme(.dark)
        }
    }
}

/// The answer to "Check for Updates…" from the menu, as a dialog.
@MainActor
enum UpdatePrompt {
    static func checkNow() {
        Task {
            let updater = Updater.shared
            if updater.availableVersion == nil { await updater.check() }
            let alert = NSAlert()
            switch updater.phase {
            case .available(let version):
                alert.messageText = "Netfix \(version) is available"
                alert.informativeText = "You have \(updater.currentVersion). Netfix will download the new version and restart."
                alert.addButton(withTitle: "Update Now")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { await updater.install() }
                if case .failed(let message) = updater.phase { show(message) }
            case .failed(let message):
                show(message)
            case .downloading, .installing:
                break
            default:
                alert.messageText = "Netfix is up to date"
                alert.informativeText = "Version \(updater.currentVersion) is the newest one."
                alert.runModal()
            }
        }
    }

    private static func show(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Update"
        alert.informativeText = message
        alert.runModal()
    }
}

/// Command-line checks that exercise the scanner, the parser and mpv without opening a window.
enum Diagnostics {
    static func run(_ arguments: [String]) -> Bool {
        guard arguments.count >= 2 else { return false }
        let value = arguments.count >= 3 ? arguments[2] : ""
        switch arguments[1] {
        case "--scan":
            let root = URL(fileURLWithPath: value, isDirectory: true)
            let source = Source(name: root.lastPathComponent, localPath: root.path)
            let files = Scanner.scan(source: source, root: root)
            print("\(files.count) video(s) in \(root.path)")
            for file in files.sorted(by: { $0.relativePath < $1.relativePath }) {
                let p = file.parsed
                let episode = p.isShow ? " S\(p.season!)E\(p.episode!)" : ""
                let tech = [p.resolution, p.videoCodec, p.hdr, p.audio, p.source].compactMap { $0 }.joined(separator: ", ")
                print("• \(p.title)\(p.year.map { " (\($0))" } ?? "")\(episode)  [\(tech)]  \(Format.fileSize(file.size))")
                print("    \(file.relativePath)")
                for sub in file.sidecarSubs { print("    sub: \(sub.path) [\(sub.language ?? "?")]") }
            }
            return true
        case "--probe":
            print(MediaProbe.rawDump(path: value))
            return true
        case "--parse":
            let p = NameParser.parse(fileName: value, parentFolder: arguments.count >= 4 ? arguments[3] : nil)
            print(String(data: (try? JSONEncoder.pretty.encode(p)) ?? Data(), encoding: .utf8) ?? "")
            return true
        case "--discover":
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                let hosts = await NetworkDiscovery.findServers()
                for host in hosts {
                    print("\(host.address) \(host.name ?? "") guest=\(host.guestAllowed) shares=\(host.shares)")
                }
                print("mounted:", NetworkDiscovery.mountedNetworkVolumes().map { "\($0.remountURL.absoluteString) at \($0.mountPoint.path)" })
                semaphore.signal()
            }
            semaphore.wait()
            return true
        case "--verify-update":
            // Checks an app bundle the way the updater would before installing it.
            print(Updater.verificationResult(for: URL(fileURLWithPath: value)))
            return true
        case "--selftest":
            SelfTest.run()
            return true
        default:
            return false
        }
    }
}
