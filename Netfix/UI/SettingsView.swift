import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            LibrarySettings()
                .tabItem { Label("Library", systemImage: "externaldrive") }
            AccountSettings()
                .tabItem { Label("Artwork & Scores", systemImage: "photo.on.rectangle") }
            SubtitleSettings()
                .tabItem { Label("Subtitles", systemImage: "captions.bubble") }
        }
        .frame(width: 620, height: 460)
    }
}

private struct LibrarySettings: View {
    @Environment(Library.self) private var library
    @State private var address = ""

    var body: some View {
        Form {
            Section("Where Netfix looks for films") {
                if library.sources.isEmpty {
                    Text("No folders yet.").foregroundStyle(.secondary)
                }
                ForEach(library.sources) { source in
                    HStack {
                        Image(systemName: source.isNetwork ? "network" : "folder")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name)
                            Text(source.displayLocation).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if library.offlineSources.contains(source.id) {
                            Text("Offline").font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("\(library.files.values.filter { $0.sourceID == source.id }.count) videos")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button(role: .destructive) { library.removeSource(source) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Stop watching this folder (nothing is deleted from the disk)")
                    }
                }
                HStack {
                    Button("Search the Network") { Task { await library.discoverAndAdd() } }
                        .disabled(library.isDiscovering || library.isScanning)
                    Button("Add Folder…") { SourcePicker.pickFolder(library: library) }
                    Spacer()
                    if library.isDiscovering || library.isScanning {
                        ProgressView().controlSize(.small)
                        Text(library.status ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("Network address", text: $address, prompt: Text("smb://192.168.0.1/Share/Folder"))
                        .onSubmit(connect)
                    Button("Connect", action: connect)
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            if !library.discoveredHosts.isEmpty {
                Section("Found on your network") {
                    ForEach(library.discoveredHosts) { host in
                        HStack {
                            Image(systemName: "server.rack")
                            Text(host.name ?? host.address)
                            Text(host.name == nil ? "" : host.address).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(host.guestAllowed ? (host.shares.isEmpty ? "No shared disks" : host.shares.joined(separator: ", "))
                                 : "Needs a password — use Connect")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                HStack {
                    Button("Scan Now") { Task { await library.refresh() } }
                        .disabled(library.isScanning)
                    Button("Reload Artwork and Descriptions") { Task { await library.refreshMetadata() } }
                        .disabled(library.isScanning)
                }
            } footer: {
                Text(cloudText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Updates") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Netfix \(Updater.shared.currentVersion)")
                        Text(updateText).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let version = Updater.shared.availableVersion {
                        Button("Update to \(version)") { Task { await Updater.shared.install() } }
                    } else {
                        Button("Check Now") { Task { await Updater.shared.check() } }
                            .disabled(Updater.shared.isBusy || !Updater.shared.isConfigured)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var updateText: String {
        let updater = Updater.shared
        guard updater.isConfigured else { return "Updates are not set up in this copy." }
        switch updater.phase {
        case .idle: return "New versions are fetched from GitHub (\(updater.repository))."
        case .checking: return "Checking…"
        case .upToDate: return "This is the newest version."
        case .available(let version): return "Version \(version) is ready to install."
        case .downloading(let fraction): return "Downloading… \(Int(fraction * 100))%"
        case .installing: return "Installing…"
        case .failed(let message): return message
        }
    }

    private var cloudText: String {
        switch library.cloudAvailable {
        case true?:
            let when = library.lastCloudSync.map { " Last saved \($0.formatted(date: .omitted, time: .shortened))." } ?? ""
            return "Settings, API keys and watch progress sync between your Macs through iCloud Drive (folder “Netfix”)." + when
        case false?:
            return "iCloud Drive is turned off on this Mac, so settings stay here. Watch progress still syncs through a hidden “.netfix” folder on the network disk."
        case nil:
            return "Checking iCloud Drive…"
        }
    }

    private func connect() {
        guard let parts = SourcePicker.split(address: address) else { return }
        address = ""
        Task { await library.addShare(url: parts.share, subpath: parts.subpath) }
    }
}

private struct AccountSettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        @Bindable var settings = AppSettings.shared
        Form {
            Section {
                SecureField("TMDB API key", text: $settings.tmdbKey)
                Link("Get a free key at themoviedb.org → Settings → API", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                    .font(.caption)
            } header: {
                Text("Posters, descriptions and cast")
            }
            Section {
                SecureField("OMDb API key", text: $settings.omdbKey)
                Link("Get a free key at omdbapi.com", destination: URL(string: "https://www.omdbapi.com/apikey.aspx")!)
                    .font(.caption)
            } header: {
                Text("IMDb and Rotten Tomatoes scores")
            }
            Section {
                Button("Apply to Library") { Task { await library.refresh() } }
                    .disabled(library.isScanning)
            } footer: {
                Text("Keys sync to your other Macs through iCloud Drive; enter them once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SubtitleSettings: View {
    var body: some View {
        @Bindable var settings = AppSettings.shared
        Form {
            Section {
                TextField("Languages", text: $settings.subtitleLanguages, prompt: Text("en, ro"))
                Toggle("Download missing subtitles automatically", isOn: $settings.autoDownloadSubtitles)
            } header: {
                Text("Preferences")
            } footer: {
                Text("Two-letter codes, most wanted first. Netfix shows the first one it finds and looks online only when the first choice is missing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                SecureField("OpenSubtitles API key", text: $settings.openSubtitlesKey)
                TextField("User name (optional)", text: $settings.openSubtitlesUser)
                SecureField("Password (optional)", text: $settings.openSubtitlesPassword)
                Link("Create a free account and an API key at opensubtitles.com", destination: URL(string: "https://www.opensubtitles.com/consumers")!)
                    .font(.caption)
            } header: {
                Text("OpenSubtitles")
            } footer: {
                Text("Signing in raises the number of subtitles you can download per day.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Playback") {
                Toggle("Play the next episode automatically", isOn: $settings.autoPlayNextEpisode)
            }
        }
        .formStyle(.grouped)
    }
}
