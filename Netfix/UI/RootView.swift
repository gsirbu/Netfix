import SwiftUI
import AppKit

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            // The tabs stay alive underneath a detail page so scroll positions survive going back.
            // While the player is up the pages under it are switched off, so Return or Esc meant
            // for the film cannot press their Play and Back buttons.
            MainTabsView()
                .opacity(nav.detailStack.isEmpty ? 1 : 0)
                .allowsHitTesting(nav.detailStack.isEmpty)
                .disabled(nav.player != nil)

            if let id = nav.detailStack.last, let title = library.titles[id] {
                DetailView(title: title)
                    .id(id)
                    .transition(.opacity)
                    .disabled(nav.player != nil)
            }

            if let session = nav.player {
                PlayerView(session: session)
                    .id(session.id)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: nav.detailStack)
        .animation(.easeInOut(duration: 0.2), value: nav.player?.id)
        .ignoresSafeArea()
        .onAppear {
            library.start()
            Updater.shared.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await library.pullSync() }
        }
    }
}

struct MainTabsView: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if !nav.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    GridView(heading: "Results for “\(nav.searchText)”", titles: library.search(nav.searchText))
                } else {
                    switch nav.tab {
                    case .home: HomeView()
                    case .movies: BrowseView(kind: .movie)
                    case .series: BrowseView(kind: .show)
                    }
                }
            }
            TopBar()
        }
    }
}

struct TopBar: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var nav = nav
        HStack(spacing: 26) {
            Text("NETFIX")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(Theme.accent)

            HStack(spacing: 20) {
                ForEach(MainTab.allCases) { tab in
                    Button {
                        nav.searchText = ""
                        nav.tab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 14, weight: nav.tab == tab ? .bold : .medium))
                            .foregroundStyle(nav.tab == tab ? Color.white : Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if let status = library.status {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            } else if !library.offlineSources.isEmpty {
                Label("Disk offline", systemImage: "externaldrive.badge.xmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.orange)
                    .help("The network disk is not reachable. The library is shown from memory; films cannot be played until it is back.")
            }

            UpdateBadge()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.secondaryText)
                TextField("Search", text: $nav.searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .frame(width: 170)
                if !nav.searchText.isEmpty {
                    Button { nav.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(searchFocused ? 0.5 : 0.15)))

            Button {
                Task { await library.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .disabled(library.isScanning || library.isDiscovering)
            .help("Scan for new films")

            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help("Settings")
        }
        .font(.system(size: 15, weight: .medium))
        // The logo starts on the same line as the rows below it, so the bar sits just under the
        // window's traffic lights instead of beside them.
        .padding(.horizontal, Theme.sidePadding)
        .frame(height: 64)
        .padding(.top, Theme.topBarInset)
        .background {
            LinearGradient(colors: [Theme.background, Theme.background.opacity(0.85), Theme.background.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 96 + Theme.topBarInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(Library.self) private var library

    var body: some View {
        let rows = library.homeRows()
        if rows.isEmpty {
            EmptyLibraryView()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    ForEach(rows) { row in
                        ShelfRow(row: row)
                    }
                }
                .padding(.top, 84 + Theme.topBarInset)
                .padding(.bottom, 48)
            }
        }
    }
}

struct EmptyLibraryView: View {
    @Environment(Library.self) private var library
    @State private var address = ""

    var body: some View {
        VStack(spacing: 18) {
            if library.isDiscovering || library.isScanning {
                ProgressView().controlSize(.large)
                Text(library.status ?? "Working…")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                Image(systemName: library.sources.isEmpty ? "externaldrive.badge.questionmark" : "film.stack")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(Theme.tertiaryText)
                Text(headline)
                    .font(.system(size: 22, weight: .bold))
                Text(explanation)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)

                HStack(spacing: 10) {
                    Button("Search the Network Again") { Task { await library.discoverAndAdd() } }
                        .buttonStyle(PillButtonStyle(prominent: true))
                    Button("Choose a Folder…") { SourcePicker.pickFolder(library: library) }
                        .buttonStyle(PillButtonStyle())
                }
                .padding(.top, 6)

                HStack(spacing: 8) {
                    TextField("smb://192.168.0.1/Share", text: $address)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .frame(width: 260, height: 34)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                        .onSubmit(connect)
                    Button("Connect", action: connect)
                        .buttonStyle(PillButtonStyle())
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error = library.lastError {
                    Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headline: String {
        if library.sources.isEmpty { return "No films found yet" }
        if !library.offlineSources.isEmpty { return "The disk is offline" }
        return "No films in your folders"
    }

    private var explanation: String {
        if library.sources.isEmpty {
            return "Netfix looked for shared disks on your home network and did not find any videos. Check that the disk is on, or point Netfix at a folder or a network address."
        }
        if !library.offlineSources.isEmpty {
            return "Netfix could not reach the network disk. Check that the router and the disk are on, then scan again."
        }
        return "The folders Netfix watches have no video files in them."
    }

    private func connect() {
        let parts = SourcePicker.split(address: address)
        guard let parts else { return }
        Task { await library.addShare(url: parts.share, subpath: parts.subpath) }
    }
}

enum SourcePicker {
    @MainActor
    static func pickFolder(library: Library) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Choose the folder that holds your films"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await library.addFolder(url) }
        }
    }

    /// "smb://host/Share/Folder/Sub" → the share address and the folder inside it.
    static func split(address: String) -> (share: String, subpath: String)? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "smb://" + text.trimmingCharacters(in: CharacterSet(charactersIn: "/\\")) }
        text = text.replacingOccurrences(of: "\\", with: "/")
        guard let url = URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? text),
              let host = url.host else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard let share = components.first else { return nil }
        let subpath = components.dropFirst().joined(separator: "/")
        return ("\(url.scheme ?? "smb")://\(host)/\(share)", subpath)
    }
}

// MARK: - Grids

struct BrowseView: View {
    let kind: MediaKind
    @Environment(Library.self) private var library
    @State private var genre: String?
    @State private var sort = SortOrder.name
    @State private var hideWatched = false

    enum SortOrder: String, CaseIterable, Identifiable {
        case name = "Name", added = "Recently Added", year = "Year", rating = "Rating"
        var id: String { rawValue }
    }

    var body: some View {
        let all = library.search("", kind: kind)
        let genres = Array(Set(all.flatMap(\.genres))).sorted()
        GridView(heading: kind == .movie ? "Movies" : "Series", titles: filtered(all)) {
            HStack(spacing: 14) {
                Picker("Genre", selection: $genre) {
                    Text("All Genres").tag(String?.none)
                    ForEach(genres, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .frame(width: 170)
                Picker("Sort", selection: $sort) {
                    ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 190)
                Toggle("Hide watched", isOn: $hideWatched)
                    .toggleStyle(.checkbox)
            }
            .labelsHidden()
            .font(.system(size: 13))
        }
    }

    private func filtered(_ all: [Title]) -> [Title] {
        var list = all
        if let genre { list = list.filter { $0.genres.contains(genre) } }
        if hideWatched { list = list.filter { !library.state(of: $0).watched } }
        switch sort {
        case .name: break
        case .added: list.sort { library.dateAdded($0) > library.dateAdded($1) }
        case .year: list.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        case .rating:
            func score(_ t: Title) -> Double { Double(t.imdbRating ?? "") ?? t.tmdbRating ?? 0 }
            list.sort { score($0) > score($1) }
        }
        return list
    }
}

struct GridView<Controls: View>: View {
    var heading: String
    var titles: [Title]
    @ViewBuilder var controls: () -> Controls

    init(heading: String, titles: [Title], @ViewBuilder controls: @escaping () -> Controls) {
        self.heading = heading
        self.titles = titles
        self.controls = controls
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center) {
                    Text(heading)
                        .font(.system(size: 26, weight: .bold))
                    Spacer()
                    controls()
                }
                if titles.isEmpty {
                    Text("Nothing here.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 164, maximum: 190), spacing: 18, alignment: .top)],
                              alignment: .leading, spacing: 26) {
                        ForEach(titles) { title in
                            PosterCard(title: title)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.sidePadding)
            .padding(.top, 92 + Theme.topBarInset)
            .padding(.bottom, 48)
        }
    }
}

extension GridView where Controls == EmptyView {
    init(heading: String, titles: [Title]) {
        self.init(heading: heading, titles: titles) { EmptyView() }
    }
}

/// Appears in the top bar when a newer Netfix is waiting; one click installs it and restarts.
struct UpdateBadge: View {
    private let updater = Updater.shared

    var body: some View {
        switch updater.phase {
        case .available(let version):
            Button {
                Task { await updater.install() }
            } label: {
                Label("Update to \(version)", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .foregroundStyle(.white)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Download the new version and restart Netfix")
        case .downloading(let fraction):
            HStack(spacing: 8) {
                ProgressView(value: fraction).frame(width: 70)
                Text("Downloading update…")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Installing update…")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
        default:
            EmptyView()
        }
    }
}
