import SwiftUI
import AppKit

struct DetailView: View {
    let title: Title

    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @State private var selectedFileKey: String?
    @State private var selectedSeason: Int?
    @State private var showSubtitles = false
    @State private var showFixMatch = false
    @State private var isFullScreen = false

    var body: some View {
        let files = library.files(of: title)
        let state = library.state(of: title)
        let current = files.first { $0.key == selectedFileKey } ?? state.resumeFile ?? files.first

        ZStack(alignment: .topLeading) {
            Theme.background.ignoresSafeArea()
            ScrollView {
                ZStack(alignment: .top) {
                    Backdrop(title: title)
                    VStack(alignment: .leading, spacing: 40) {
                        header(files: files, state: state, current: current)
                        if title.kind == .show {
                            EpisodeList(title: title, files: files, selectedSeason: $selectedSeason)
                        }
                        if !title.cast.isEmpty { CastRow(cast: title.cast) }
                        if let current { FileFacts(file: current, title: title) }
                    }
                    .padding(.horizontal, Theme.sidePadding)
                    .padding(.top, 170)
                    .padding(.bottom, 60)
                }
            }

            Button { nav.back() } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(IconButtonStyle())
            .keyboardShortcut(.cancelAction)
            .help("Back")
            // In a window the button sits beside the traffic lights; full screen has none.
            .padding(.leading, isFullScreen ? Theme.sidePadding : 92)
            .padding(.top, isFullScreen ? 24 : 14)
        }
        .trackFullScreen($isFullScreen)
        .sheet(isPresented: $showSubtitles) {
            if let current { SubtitleSheet(file: current) }
        }
        .sheet(isPresented: $showFixMatch) {
            FixMatchSheet(title: title)
        }
        .task(id: current?.key) {
            if let key = current?.key { await library.probeIfNeeded(key) }
            await library.fetchRatings(titleID: title.id)
        }
    }

    // MARK: Header

    @ViewBuilder
    private func header(files: [MediaFile], state: TitleState, current: MediaFile?) -> some View {
        HStack(alignment: .top, spacing: 36) {
            RemoteImage(url: TMDBClient.imageURL(title.posterPath, size: "w500")) {
                ArtworkPlaceholder(name: title.name, large: true)
            }
            .frame(width: 240, height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
            .overlay(alignment: .bottom) {
                if let fraction = state.fraction {
                    ProgressStrip(fraction: fraction)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                        .padding(8)
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 24, y: 12)

            VStack(alignment: .leading, spacing: 16) {
                Text(title.name)
                    .font(.system(size: 44, weight: .heavy))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)

                metaLine(state: state, current: current)
                RatingsRow(title: title)

                if let tagline = title.tagline {
                    Text(tagline)
                        .font(.system(size: 15, weight: .medium))
                        .italic()
                        .foregroundStyle(Theme.secondaryText)
                }
                if let overview = title.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(maxWidth: 720, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !title.isIdentified {
                    Label("Not identified yet. Add a TMDB key in Settings, or use Fix Match.", systemImage: "questionmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                }

                actions(state: state, current: current)

                if let current {
                    TechGrid(file: current,
                             versions: title.kind == .movie ? files : [],
                             onPickVersion: { selectedFileKey = $0 },
                             onFindSubtitles: { showSubtitles = true })
                        .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metaLine(state: TitleState, current: MediaFile?) -> some View {
        var parts: [String] = []
        if let year = title.year { parts.append(String(year)) }
        if title.kind == .movie {
            if let seconds = current?.probe?.duration, seconds > 60 {
                parts.append(Format.duration(minutes: Int((seconds / 60).rounded())))
            } else if let runtime = title.runtime {
                parts.append(Format.duration(minutes: runtime))
            }
        } else {
            parts.append(state.totalEpisodes == 1 ? "1 episode" : "\(state.totalEpisodes) episodes")
        }
        if !title.genres.isEmpty { parts.append(title.genres.prefix(3).joined(separator: ", ")) }
        if let director = title.director { parts.append((title.kind == .movie ? "Directed by " : "Created by ") + director) }

        return HStack(spacing: 10) {
            if let certification = title.certification, !certification.isEmpty {
                Text(certification)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.5)))
            }
            Text(parts.joined(separator: "  ·  "))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder
    private func actions(state: TitleState, current: MediaFile?) -> some View {
        let available = current.map(library.isAvailable) ?? false
        HStack(spacing: 10) {
            Button {
                nav.play(title, library: library, file: title.kind == .movie ? current : nil)
            } label: {
                Label(playLabel(state), systemImage: "play.fill")
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            .disabled(!available)
            .keyboardShortcut(.defaultAction)

            if state.inProgress && state.resumePosition > 0 {
                Button {
                    nav.play(title, library: library, file: state.resumeFile, startOver: true)
                } label: {
                    Label("Start Over", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(PillButtonStyle())
                .disabled(!available)
            }

            Button {
                library.setWatched(!state.watched, title: title)
            } label: {
                Image(systemName: state.watched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(IconButtonStyle())
            .help(state.watched ? "Mark as unwatched" : "Mark as watched")

            Button { showSubtitles = true } label: {
                Image(systemName: "captions.bubble")
            }
            .buttonStyle(IconButtonStyle())
            .help("Find subtitles")

            Menu {
                Button("Fix Match…") { showFixMatch = true }
                if let current, let url = library.url(for: current) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                if state.inProgress {
                    Button("Remove from Continue Watching") { library.clearProgress(title: title) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(IconButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")

            if !available {
                Label("Disk offline", systemImage: "externaldrive.badge.xmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.top, 4)
    }

    private func playLabel(_ state: TitleState) -> String {
        if title.kind == .show, let file = state.resumeFile, let s = file.parsed.season, let e = file.parsed.episode {
            let verb = state.resumePosition > 0 ? "Resume" : "Play"
            return "\(verb) S\(s) · E\(e)"
        }
        if state.inProgress { return "Resume from \(Format.clock(state.resumePosition))" }
        return state.watched ? "Play Again" : "Play"
    }
}

// MARK: - Backdrop

/// The film's wide artwork, washed out and faded into the page background.
private struct Backdrop: View {
    let title: Title

    var body: some View {
        RemoteImage(url: TMDBClient.imageURL(title.backdropPath, size: "w1280")) {
            LinearGradient(colors: [Color(white: 0.16), Theme.background], startPoint: .top, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 620)
        .clipped()
        .opacity(0.55)
        .overlay {
            LinearGradient(stops: [
                .init(color: Theme.background.opacity(0.35), location: 0),
                .init(color: Theme.background.opacity(0.1), location: 0.25),
                .init(color: Theme.background.opacity(0.75), location: 0.7),
                .init(color: Theme.background, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
        .overlay {
            LinearGradient(colors: [Theme.background.opacity(0.7), .clear], startPoint: .leading, endPoint: .trailing)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Ratings

private struct RatingsRow: View {
    let title: Title

    var body: some View {
        HStack(spacing: 12) {
            if let url = title.imdbURL {
                Link(destination: url) {
                    HStack(spacing: 8) {
                        Text("IMDb")
                            .font(.system(size: 12, weight: .black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .frame(height: 20)
                            .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: RoundedRectangle(cornerRadius: 4))
                        if let rating = title.imdbRating {
                            Text(rating).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                    // The yellow badge keeps the same 6 points of space on its left as above and below it.
                    .padding(.leading, 6)
                    .padding(.trailing, title.imdbRating == nil ? 6 : 10)
                    .chipBackground()
                }
                .buttonStyle(.plain)
                .help("Open on IMDb")
            }

            if let tomatoes = title.rottenTomatoes, let url = title.rottenTomatoesURL {
                Link(destination: url) {
                    HStack(spacing: 7) {
                        Text((Int(tomatoes.replacingOccurrences(of: "%", with: "")) ?? 0) >= 60 ? "🍅" : "🤢")
                            .font(.system(size: 14))
                        Text(tomatoes).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        Text("Rotten Tomatoes").font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                    }
                    .chip()
                }
                .buttonStyle(.plain)
                .help("Open on Rotten Tomatoes")
            }

            if let meta = title.metascore {
                HStack(spacing: 7) {
                    Text(meta).font(.system(size: 15, weight: .bold))
                    Text("Metacritic").font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                }
                .chip()
            }

            if title.imdbRating == nil, let score = title.tmdbRating {
                HStack(spacing: 7) {
                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(.yellow)
                    Text(String(format: "%.1f", score)).font(.system(size: 15, weight: .bold))
                    Text("TMDB").font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                }
                .chip()
            }
        }
    }
}

private extension View {
    func chip() -> some View {
        padding(.horizontal, 10).chipBackground()
    }

    func chipBackground() -> some View {
        frame(height: 32)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .contentShape(Rectangle())
    }
}

// MARK: - Video / audio / subtitles

struct TechGrid: View {
    let file: MediaFile
    /// Other copies of the same film (a 4K and a 1080p one, say); empty for episodes.
    var versions: [MediaFile] = []
    var onPickVersion: (String) -> Void = { _ in }
    var onFindSubtitles: () -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let choice = library.trackChoices[file.key]
        let audio = file.probe?.audio ?? []
        let subtitles = SubtitleOption.all(for: file)

        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                label("Video")
                if versions.count > 1 {
                    Dropdown(text: Self.videoText(file)) {
                        ForEach(versions) { version in
                            item("\(Self.videoText(version)) · \(Format.fileSize(version.size))", selected: version.key == file.key) {
                                onPickVersion(version.key)
                            }
                        }
                    }
                } else {
                    value(Self.videoText(file))
                }
            }
            GridRow {
                label("Audio")
                if audio.count > 1 {
                    let selected = Self.audioIndex(choice: choice, tracks: audio)
                    Dropdown(text: audio[selected].label) {
                        ForEach(Array(audio.enumerated()), id: \.offset) { index, track in
                            item(track.label + (track.title.map { " · \($0)" } ?? ""), selected: index == selected) {
                                library.setAudioChoice(index, fileKey: file.key)
                            }
                        }
                    }
                } else {
                    value(audio.first?.label ?? file.parsed.audio ?? "Unknown")
                }
            }
            GridRow {
                label("Subtitles")
                if subtitles.isEmpty {
                    HStack(spacing: 10) {
                        Text(file.probe == nil ? "Checking…" : "None")
                        Button("Find subtitles", action: onFindSubtitles)
                            .buttonStyle(.link)
                    }
                    .frame(height: 28)
                } else {
                    let automatic = SubtitleOption.automatic(among: subtitles, preferred: AppSettings.shared.preferredLanguages)
                    let picked = choice?.subtitle
                    // A pick that no longer exists (the file was removed) falls back to the automatic one.
                    let current = picked.flatMap { wanted in subtitles.first { $0.choice == wanted } }
                    let isOff = picked == .off || (current == nil && automatic == nil)
                    Dropdown(text: isOff ? "Off" : (current ?? automatic)?.label ?? "Off") {
                        item("Off", selected: isOff) {
                            library.setSubtitleChoice(.off, fileKey: file.key)
                        }
                        Divider()
                        ForEach(subtitles) { option in
                            item(option.label, selected: !isOff && option.choice == (current ?? automatic)?.choice) {
                                library.setSubtitleChoice(option.choice, fileKey: file.key)
                            }
                        }
                        Divider()
                        Button("Find More Online…", action: onFindSubtitles)
                    }
                }
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.9))
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(Theme.tertiaryText)
            .frame(width: 80, alignment: .leading)
    }

    private func value(_ text: String) -> some View {
        Text(text).frame(height: 28)
    }

    private func item(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(text, systemImage: "checkmark")
            } else {
                Text(text)
            }
        }
    }

    /// The track that plays when nothing was picked: the one the file marks as its default, else the first.
    static func audioIndex(choice: TrackChoice?, tracks: [AudioTrack]) -> Int {
        if let picked = choice?.audio, tracks.indices.contains(picked) { return picked }
        return tracks.firstIndex(where: \.isDefault) ?? 0
    }

    static func videoText(_ file: MediaFile) -> String {
        var parts: [String] = []
        if let probe = file.probe, probe.width > 0 {
            parts.append(Format.resolutionLabel(width: probe.width, height: probe.height))
            if !probe.videoCodec.isEmpty { parts.append(Format.videoCodec(probe.videoCodec)) }
            if let hdr = probe.hdr ?? file.parsed.hdr { parts.append(hdr) }
        } else {
            if let resolution = Format.resolutionLabel(parsed: file.parsed.resolution) { parts.append(resolution) }
            if let codec = file.parsed.videoCodec { parts.append(codec) }
            if let hdr = file.parsed.hdr { parts.append(hdr) }
        }
        if let source = file.parsed.source { parts.append(source) }
        return parts.isEmpty ? "Unknown" : parts.joined(separator: " · ")
    }
}

/// A value that opens a menu of alternatives. The text lines up with the plain values in the other rows.
private struct Dropdown<Items: View>: View {
    let text: String
    @ViewBuilder var items: () -> Items
    @State private var hovering = false

    var body: some View {
        Menu {
            items()
        } label: {
            HStack(spacing: 7) {
                Text(text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(hovering ? Theme.surfaceStrong : Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .padding(.leading, -10)
    }
}

private struct FileFacts: View {
    let file: MediaFile
    let title: Title
    @Environment(Library.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FILE")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Theme.tertiaryText)
            Text(file.fileName)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .textSelection(.enabled)
            Text("\(Format.fileSize(file.size))  ·  \(library.sources.first { $0.id == file.sourceID }?.displayLocation ?? "")")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiaryText)
        }
    }
}

// MARK: - Cast

private struct CastRow: View {
    let cast: [CastMember]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Cast").font(.system(size: 20, weight: .bold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(cast) { member in
                        VStack(spacing: 8) {
                            RemoteImage(url: TMDBClient.imageURL(member.profilePath, size: "w185")) {
                                ZStack {
                                    Color(white: 0.18)
                                    Image(systemName: "person.fill").font(.system(size: 30)).foregroundStyle(Theme.tertiaryText)
                                }
                            }
                            .frame(width: 92, height: 92)
                            .clipShape(Circle())
                            Text(member.name)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                            if let character = member.character, !character.isEmpty {
                                Text(character)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(width: 104)
                    }
                }
            }
        }
    }
}

// MARK: - Episodes

private struct EpisodeList: View {
    let title: Title
    let files: [MediaFile]
    @Binding var selectedSeason: Int?
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav

    var body: some View {
        let seasons = Array(Set(files.compactMap(\.parsed.season))).sorted()
        let season = selectedSeason ?? library.state(of: title).resumeFile?.parsed.season ?? seasons.first ?? 1
        let episodes = files.filter { $0.parsed.season == season }

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Text("Episodes").font(.system(size: 20, weight: .bold))
                if seasons.count > 1 {
                    Picker("Season", selection: Binding(get: { season }, set: { selectedSeason = $0 })) {
                        ForEach(seasons, id: \.self) { Text("Season \($0)").tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                } else {
                    Text("Season \(season)").font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                }
            }
            VStack(spacing: 6) {
                ForEach(episodes) { file in
                    EpisodeRow(title: title, file: file)
                }
            }
        }
    }
}

private struct EpisodeRow: View {
    let title: Title
    let file: MediaFile
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @State private var hovering = false

    var body: some View {
        let meta = title.episodeMeta(season: file.parsed.season ?? 0, episode: file.parsed.episode ?? 0)
        let entry = library.entry(for: file)
        Button {
            nav.play(title, library: library, file: file)
        } label: {
            HStack(alignment: .top, spacing: 16) {
                RemoteImage(url: TMDBClient.imageURL(meta?.stillPath, size: "w300")) {
                    ZStack {
                        Color(white: 0.15)
                        Image(systemName: "play.rectangle").font(.system(size: 22)).foregroundStyle(Theme.tertiaryText)
                    }
                }
                .frame(width: 176, height: 99)
                .clipped()
                .overlay {
                    if hovering {
                        ZStack {
                            Color.black.opacity(0.4)
                            Image(systemName: "play.fill").font(.system(size: 22, weight: .bold))
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let entry, entry.inProgress { ProgressStrip(fraction: entry.fraction) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("\(file.parsed.episode ?? 0). \(meta?.name ?? "Episode \(file.parsed.episode ?? 0)")")
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        if entry?.watched == true {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    Text(runtimeText(meta: meta, entry: entry))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiaryText)
                    if let overview = meta?.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(2)
                            .lineSpacing(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(hovering ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!library.isAvailable(file))
        .onHover { hovering = $0 }
        .contextMenu {
            if entry?.watched == true {
                Button("Mark as Unwatched") { library.setWatched(false, file: file) }
            } else {
                Button("Mark as Watched") { library.setWatched(true, file: file) }
            }
        }
    }

    private func runtimeText(meta: EpisodeMeta?, entry: WatchEntry?) -> String {
        var parts: [String] = []
        if let seconds = file.probe?.duration, seconds > 60 {
            parts.append(Format.duration(minutes: Int((seconds / 60).rounded())))
        } else if let runtime = meta?.runtime, runtime > 0 {
            parts.append(Format.duration(minutes: runtime))
        }
        if let entry, entry.inProgress {
            parts.append("\(Format.duration(minutes: max(1, Int((entry.duration - entry.position) / 60)))) left")
        }
        return parts.joined(separator: "  ·  ")
    }
}

// MARK: - Subtitle search

struct SubtitleSheet: View {
    let file: MediaFile
    /// Called with the saved subtitle so the player can show it straight away.
    var onDownloaded: ((SubtitleFile) -> Void)?

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var results: [SubtitleCandidate] = []
    @State private var isSearching = false
    @State private var downloading: Int?
    @State private var downloaded: Set<Int> = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Subtitles").font(.system(size: 18, weight: .bold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(file.fileName)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if isSearching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Searching OpenSubtitles…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if let message {
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(results) { candidate in
                    HStack(spacing: 10) {
                        Text(candidate.language.uppercased())
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 30)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.release.isEmpty ? "Subtitle" : candidate.release)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(detail(candidate))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if downloaded.contains(candidate.fileID) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if downloading == candidate.fileID {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Download") { download(candidate) }
                                .disabled(downloading != nil)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 280)
            }
        }
        .padding(20)
        .frame(width: 620, height: 440)
        .task { await search() }
    }

    private func detail(_ c: SubtitleCandidate) -> String {
        var parts = ["\(c.downloads) downloads"]
        if c.hashMatch { parts.insert("Exact match for this file", at: 0) }
        if c.hearingImpaired { parts.append("Hearing impaired") }
        if c.machineTranslated { parts.append("Machine translated") }
        return parts.joined(separator: " · ")
    }

    private func search() async {
        isSearching = true
        defer { isSearching = false }
        do {
            results = try await library.searchSubtitles(for: file, languages: AppSettings.shared.preferredLanguages)
            message = results.isEmpty ? "No subtitles found for this film." : nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func download(_ candidate: SubtitleCandidate) {
        downloading = candidate.fileID
        Task {
            do {
                let saved = try await library.downloadSubtitle(candidate, for: file)
                downloaded.insert(candidate.fileID)
                onDownloaded?(saved)
            } catch {
                message = error.localizedDescription
            }
            downloading = nil
        }
    }
}

// MARK: - Fix match

struct FixMatchSheet: View {
    let title: Title

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var year = ""
    @State private var kind = MediaKind.movie
    @State private var results: [TMDBSearchResult] = []
    @State private var isSearching = false
    @State private var applying = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Fix Match").font(.system(size: 18, weight: .bold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                TextField("Title", text: $query).onSubmit { Task { await search() } }
                TextField("Year", text: $year).frame(width: 70).onSubmit { Task { await search() } }
                Picker("", selection: $kind) {
                    Text("Movie").tag(MediaKind.movie)
                    Text("Series").tag(MediaKind.show)
                }
                .labelsHidden()
                .frame(width: 100)
                Button("Search") { Task { await search() } }.keyboardShortcut(.defaultAction)
            }
            .textFieldStyle(.roundedBorder)

            if isSearching || applying {
                ProgressView().frame(maxWidth: .infinity, minHeight: 260)
            } else if let message {
                Text(message).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 260)
            } else {
                List(results) { result in
                    Button {
                        applying = true
                        Task {
                            await library.applyMatch(result, to: title)
                            applying = false
                            dismiss()
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            RemoteImage(url: TMDBClient.imageURL(result.posterPath, size: "w92")) { Color(white: 0.2) }
                                .frame(width: 46, height: 69)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.name + (result.year.map { " (\($0))" } ?? ""))
                                    .font(.system(size: 13, weight: .semibold))
                                Text(result.overview ?? "")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 260)
            }
        }
        .padding(20)
        .frame(width: 600, height: 460)
        .onAppear {
            query = title.name
            year = title.year.map(String.init) ?? ""
            kind = title.kind
            Task { await search() }
        }
    }

    private func search() async {
        isSearching = true
        defer { isSearching = false }
        do {
            let client = TMDBClient(apiKey: AppSettings.shared.tmdbKey)
            results = try await client.search(query, year: Int(year), kind: kind)
            message = results.isEmpty ? "Nothing found. Try a shorter title or clear the year." : nil
        } catch {
            message = error.localizedDescription
        }
    }
}
