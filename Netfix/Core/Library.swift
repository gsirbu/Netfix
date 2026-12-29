import Foundation
import Observation

/// Where a title stands: untouched, half-watched or finished.
struct TitleState {
    var watched = false
    var inProgress = false
    /// 0…1 for the progress bar, nil when there is nothing to show.
    var fraction: Double?
    var lastActivity: Date?
    /// The file a "Play" press should open.
    var resumeFile: MediaFile?
    var resumePosition: Double = 0
    var remainingMinutes: Int?
    var watchedEpisodes = 0
    var totalEpisodes = 0
}

struct HomeRow: Identifiable {
    enum Style { case landscape, poster, watched }
    var id: String
    var name: String
    var style: Style
    var titles: [Title]
}

/// The whole library: sources, files, titles and watch progress, plus the jobs that keep them fresh.
@MainActor
@Observable
final class Library {
    static let shared = Library()

    var sources: [Source] = []
    var files: [String: MediaFile] = [:] { didSet { index = nil } }
    var titles: [String: Title] = [:]
    var watch: [String: WatchEntry] = [:]
    var manualMatches: [String: String] = [:]
    /// Audio and subtitle tracks picked by hand, by file key.
    var trackChoices: [String: TrackChoice] = [:]

    var isScanning = false
    var isDiscovering = false
    var hasLoaded = false
    var status: String?
    var lastError: String?
    var offlineSources: Set<UUID> = []
    var discoveredHosts: [DiscoveredHost] = []
    /// nil until the first attempt; false when iCloud Drive is off on this Mac.
    var cloudAvailable: Bool?
    var lastCloudSync: Date?

    @ObservationIgnored private var roots: [UUID: URL] = [:]
    @ObservationIgnored private var volumeRoots: [UUID: URL] = [:]
    @ObservationIgnored private var index: [String: [MediaFile]]?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var syncTimer: Timer?

    private let settings = AppSettings.shared

    // MARK: - Persistence

    private struct Snapshot: Codable {
        var sources: [Source]
        var files: [MediaFile]
        var titles: [Title]
        var manualMatches: [String: String]
        var trackChoices: [String: TrackChoice]?
    }

    private var libraryFile: URL { AppSettings.supportDirectory.appendingPathComponent("library.json") }
    private var watchFile: URL { AppSettings.supportDirectory.appendingPathComponent("watch.json") }

    func load() {
        if let data = try? Data(contentsOf: libraryFile),
           let snapshot = try? JSONDecoder.iso.decode(Snapshot.self, from: data) {
            sources = snapshot.sources
            files = Dictionary(snapshot.files.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            titles = Dictionary(snapshot.titles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            manualMatches = snapshot.manualMatches
            trackChoices = snapshot.trackChoices ?? [:]
        }
        if let data = try? Data(contentsOf: watchFile),
           let saved = try? JSONDecoder.iso.decode([String: WatchEntry].self, from: data) {
            watch = saved
        }
        hasLoaded = true
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        let snapshot = Snapshot(sources: sources, files: Array(files.values), titles: Array(titles.values), manualMatches: manualMatches,
                                trackChoices: trackChoices)
        if let data = try? JSONEncoder.pretty.encode(snapshot) {
            try? data.write(to: libraryFile, options: .atomic)
        }
        if let data = try? JSONEncoder.pretty.encode(watch) {
            try? data.write(to: watchFile, options: .atomic)
        }
    }

    // MARK: - Startup

    func start() {
        guard !hasLoaded else { return }
        load()
        settings.onSyncedChange = { [weak self] in self?.schedulePush() }
        // Every minute: pick up progress from the other Mac. Every 20 minutes: look for new films.
        var ticks = 0
        syncTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            ticks += 1
            let rescan = ticks % 20 == 0
            Task { @MainActor in
                if rescan { await self?.refresh() } else { await self?.pullSync() }
            }
        }
        Task {
            // Preferences from the other Mac first: its API keys may be what identifies the films.
            await pullSync()
            if sources.isEmpty {
                await discoverAndAdd()
            } else {
                await refresh()
            }
            await pushSync()
        }
    }

    // MARK: - Sources

    /// Looks for shared disks on the network and adds every share that holds videos.
    func discoverAndAdd() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        status = "Looking for disks on your network…"
        defer {
            isDiscovering = false
            status = nil
        }

        var shareURLs: [(name: String, url: String)] = []
        // Shares already connected in Finder work even before macOS grants local-network access.
        for volume in NetworkDiscovery.mountedNetworkVolumes() {
            shareURLs.append((volume.mountPoint.lastPathComponent, NetworkDiscovery.canonical(volume.remountURL)))
        }
        let hosts = await NetworkDiscovery.findServers()
        discoveredHosts = hosts
        for host in hosts {
            for share in host.shares {
                let url = DiscoveredShare(host: host.address, hostName: host.name, share: share).url
                if !shareURLs.contains(where: { NetworkDiscovery.canonical($0.url).lowercased() == NetworkDiscovery.canonical(url).lowercased() }) {
                    shareURLs.append((share, url))
                }
            }
        }

        for (name, url) in shareURLs {
            if sources.contains(where: { $0.remountURL.map { NetworkDiscovery.canonical($0).lowercased() } == NetworkDiscovery.canonical(url).lowercased() }) {
                continue
            }
            status = "Checking \(name)…"
            let candidate = Source(name: name, remountURL: NetworkDiscovery.canonical(url))
            guard let root = await resolveRoot(candidate, allowUI: false) else { continue }
            let found = await Task.detached(priority: .userInitiated) { Scanner.scan(source: candidate, root: root) }.value
            if !found.isEmpty {
                sources.append(candidate)
                merge(scanned: found, for: candidate)
            }
        }
        scheduleSave()
        await refresh()
    }

    func addShare(url: String, subpath: String = "") async {
        let canonical = NetworkDiscovery.canonical(url)
        let name = URL(string: canonical)?.lastPathComponent ?? canonical
        let source = Source(name: subpath.isEmpty ? name : (subpath as NSString).lastPathComponent,
                            remountURL: canonical, subpath: subpath)
        guard await resolveRoot(source, allowUI: true) != nil else {
            lastError = "Could not connect to \(canonical)."
            return
        }
        sources.append(source)
        scheduleSave()
        await refresh()
    }

    /// Adds a folder picked in an open panel; folders on a network disk are remembered by their network address.
    func addFolder(_ url: URL) async {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeURLForRemountingKey, .volumeIsLocalKey]
        let values = try? url.resourceValues(forKeys: keys)
        if values?.volumeIsLocal == false, let remount = values?.volumeURLForRemounting, let volume = values?.volume {
            let subpath = Scanner.relativePath(of: url, to: volume)
            sources.append(Source(name: url.lastPathComponent, remountURL: NetworkDiscovery.canonical(remount), subpath: subpath))
        } else {
            sources.append(Source(name: url.lastPathComponent, localPath: url.path))
        }
        scheduleSave()
        await refresh()
    }

    func removeSource(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        files = files.filter { $0.value.sourceID != source.id }
        roots[source.id] = nil
        volumeRoots[source.id] = nil
        pruneTitles()
        scheduleSave()
    }

    private func resolveRoot(_ source: Source, allowUI: Bool) async -> URL? {
        if let remount = source.remountURL {
            guard let mountPoint = try? await NetworkDiscovery.mount(remount, allowUI: allowUI) else { return nil }
            volumeRoots[source.id] = mountPoint
            let root = source.subpath.isEmpty ? mountPoint : mountPoint.appendingPathComponent(source.subpath, isDirectory: true)
            roots[source.id] = root
            return root
        }
        guard let path = source.localPath else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        roots[source.id] = root
        return root
    }

    // MARK: - Scanning

    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        lastError = nil
        defer {
            isScanning = false
            status = nil
        }

        for source in sources {
            status = "Scanning \(source.name)…"
            guard let root = await resolveRoot(source, allowUI: false),
                  (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else {
                // Unreachable: keep what we know so the library still shows, just marked offline.
                offlineSources.insert(source.id)
                roots[source.id] = nil
                continue
            }
            offlineSources.remove(source.id)
            let scanned = await Task.detached(priority: .userInitiated) { Scanner.scan(source: source, root: root) }.value
            merge(scanned: scanned, for: source)
        }

        await pullSync()
        status = "Identifying titles…"
        await identifyPending()
        pruneTitles()
        saveNow()
        startBackgroundJobs()
    }

    private func merge(scanned: [MediaFile], for source: Source) {
        var updated = files.filter { $0.value.sourceID != source.id }
        for var file in scanned {
            if let old = files[file.key] {
                file.probe = old.probe
                file.titleID = old.titleID
                file.subtitleSearchDone = old.subtitleSearchDone
                file.added = min(old.added, file.added)
                // Subtitles we downloaded into the local cache are not found by a rescan.
                file.sidecarSubs += old.sidecarSubs.filter { $0.isLocalCache && FileManager.default.fileExists(atPath: $0.path) }
            }
            updated[file.key] = file
        }
        files = updated
    }

    private func pruneTitles() {
        let used = Set(files.values.compactMap(\.titleID))
        titles = titles.filter { used.contains($0.key) }
    }

    // MARK: - Identification

    private struct GroupKey: Hashable {
        var isShow: Bool
        var name: String
        var year: Int?
    }

    /// Gives every unassigned file a title, from TMDB when a key is set and from the file name otherwise.
    func identifyPending() async {
        let hasKey = !settings.tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty
        let client = TMDBClient(apiKey: settings.tmdbKey)

        var groups: [GroupKey: [String]] = [:]
        for file in files.values {
            let current = file.titleID.flatMap { titles[$0] }
            // Re-try titles that were only guessed from the file name once a key is available.
            let needsWork = current == nil || (hasKey && current?.isIdentified == false && manualMatches[file.key] == nil)
            guard needsWork else { continue }
            let key = GroupKey(isShow: file.parsed.isShow, name: NameParser.normalized(file.parsed.title),
                               year: file.parsed.isShow ? nil : file.parsed.year)
            groups[key, default: []].append(file.key)
        }

        for (group, keys) in groups {
            guard let sample = keys.compactMap({ files[$0] }).first else { continue }
            let kind: MediaKind = group.isShow ? .show : .movie
            var titleID: String?

            if let forced = keys.compactMap({ manualMatches[$0] }).first {
                titleID = forced
                if titles[forced] == nil, hasKey, let fetched = await fetchTitle(id: forced, client: client) {
                    titles[forced] = fetched
                }
            } else if hasKey {
                do {
                    if let match = try await client.bestMatch(title: sample.parsed.title, year: sample.parsed.year, kind: kind) {
                        let id = (kind == .movie ? "movie-" : "show-") + String(match.id)
                        if titles[id] == nil { titles[id] = try await (kind == .movie ? client.movie(id: match.id) : client.show(id: match.id)) }
                        titleID = id
                    }
                } catch {
                    lastError = error.localizedDescription
                }
            }

            if titleID == nil || titles[titleID!] == nil {
                let id = "local-\(kind.rawValue)-\(group.name)-\(group.year.map(String.init) ?? "")"
                if titles[id] == nil {
                    titles[id] = Title(id: id, kind: kind, name: sample.parsed.title, year: sample.parsed.year)
                }
                titleID = id
            }
            for key in keys { files[key]?.titleID = titleID }

            if kind == .show, hasKey, let id = titleID, let tmdbID = titles[id]?.tmdbID {
                await loadSeasons(titleID: id, tmdbID: tmdbID, client: client)
            }
        }
    }

    private func fetchTitle(id: String, client: TMDBClient) async -> Title? {
        let parts = id.split(separator: "-")
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        if parts[0] == "movie" { return try? await client.movie(id: number) }
        if parts[0] == "show" { return try? await client.show(id: number) }
        return nil
    }

    private func loadSeasons(titleID: String, tmdbID: Int, client: TMDBClient) async {
        let seasons = Set(files(ofTitleID: titleID).compactMap(\.parsed.season))
        let known = Set(titles[titleID]?.episodes.map(\.season) ?? [])
        for season in seasons.subtracting(known).sorted() {
            if let episodes = try? await client.season(showID: tmdbID, season: season) {
                titles[titleID]?.episodes.append(contentsOf: episodes)
            }
        }
    }

    /// Replaces a wrong match with the one the user picked.
    func applyMatch(_ result: TMDBSearchResult, to title: Title) async {
        let client = TMDBClient(apiKey: settings.tmdbKey)
        let newID = (result.kind == .movie ? "movie-" : "show-") + String(result.id)
        do {
            var fetched = try await (result.kind == .movie ? client.movie(id: result.id) : client.show(id: result.id))
            fetched.manualMatch = true
            titles[newID] = fetched
        } catch {
            lastError = error.localizedDescription
            return
        }
        for file in files(ofTitleID: title.id) {
            files[file.key]?.titleID = newID
            manualMatches[file.key] = newID
        }
        if result.kind == .show { await loadSeasons(titleID: newID, tmdbID: result.id, client: client) }
        pruneTitles()
        await fetchRatings(titleID: newID)
        saveNow()
        schedulePush()
    }

    /// Throws away cached descriptions and scores and fetches them again.
    func refreshMetadata() async {
        for key in files.keys where manualMatches[key] == nil {
            files[key]?.titleID = nil
        }
        titles = titles.filter { $0.value.manualMatch }
        await refresh()
    }

    // MARK: - Background jobs (scores, file details, subtitles)

    private func startBackgroundJobs() {
        backgroundTask?.cancel()
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            for id in self.titles.keys.sorted() {
                if Task.isCancelled { return }
                await self.fetchRatings(titleID: id)
            }
            for key in self.files.keys.sorted() {
                if Task.isCancelled { return }
                await self.probeIfNeeded(key)
                await self.autoSubtitles(key)
            }
            self.scheduleSave()
        }
    }

    func fetchRatings(titleID: String) async {
        guard let title = titles[titleID], !title.ratingsFetched, let imdb = title.imdbID,
              !settings.omdbKey.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let ratings = try? await OMDbClient(apiKey: settings.omdbKey).ratings(imdbID: imdb) else { return }
        titles[titleID]?.imdbRating = ratings.imdbRating
        titles[titleID]?.rottenTomatoes = ratings.rottenTomatoes
        titles[titleID]?.metascore = ratings.metascore
        titles[titleID]?.ratingsFetched = true
        scheduleSave()
    }

    func probeIfNeeded(_ key: String) async {
        guard let file = files[key], file.probe == nil, let url = url(for: file) else { return }
        let path = url.path
        let info = await Task.detached(priority: .utility) { MediaProbe.probe(path: path) }.value
        if let info {
            files[key]?.probe = info
            scheduleSave()
        }
    }

    // MARK: - Lookups

    private func buildIndex() -> [String: [MediaFile]] {
        var result: [String: [MediaFile]] = [:]
        for file in files.values {
            guard let id = file.titleID else { continue }
            result[id, default: []].append(file)
        }
        for (id, list) in result {
            result[id] = list.sorted { a, b in
                if let sa = a.parsed.season, let sb = b.parsed.season, let ea = a.parsed.episode, let eb = b.parsed.episode {
                    return (sa, ea) < (sb, eb)
                }
                return a.size > b.size
            }
        }
        return result
    }

    func files(ofTitleID id: String) -> [MediaFile] {
        if index == nil { index = buildIndex() }
        return index?[id] ?? []
    }

    func files(of title: Title) -> [MediaFile] { files(ofTitleID: title.id) }

    func url(for file: MediaFile) -> URL? {
        guard let root = roots[file.sourceID] else { return nil }
        return root.appendingPathComponent(file.relativePath)
    }

    func isAvailable(_ file: MediaFile) -> Bool {
        roots[file.sourceID] != nil && !offlineSources.contains(file.sourceID)
    }

    func subtitleURL(_ subtitle: SubtitleFile, of file: MediaFile) -> URL? {
        if subtitle.isLocalCache { return URL(fileURLWithPath: subtitle.path) }
        return roots[file.sourceID]?.appendingPathComponent(subtitle.path)
    }

    var allTitles: [Title] {
        if index == nil { index = buildIndex() }
        let used = index ?? [:]
        return titles.values.filter { used[$0.id]?.isEmpty == false }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func dateAdded(_ title: Title) -> Date {
        files(of: title).map(\.added).max() ?? .distantPast
    }

    // MARK: - Watch state

    func state(of title: Title) -> TitleState {
        let list = files(of: title)
        var state = TitleState()
        guard !list.isEmpty else { return state }

        if title.kind == .movie {
            let entries = list.compactMap { file in watch[file.key].map { (file, $0) } }
            let latest = entries.max { $0.1.updatedAt < $1.1.updatedAt }
            state.watched = entries.contains { $0.1.watched }
            state.resumeFile = latest?.0 ?? list.first
            state.lastActivity = latest?.1.updatedAt
            if let entry = latest?.1, entry.inProgress {
                state.inProgress = true
                state.fraction = entry.fraction
                state.resumePosition = entry.position
                state.remainingMinutes = max(1, Int((entry.duration - entry.position) / 60))
            }
            return state
        }

        state.totalEpisodes = list.count
        state.watchedEpisodes = list.filter { watch[$0.key]?.watched == true }.count
        state.watched = state.watchedEpisodes == list.count
        state.lastActivity = list.compactMap { watch[$0.key]?.updatedAt }.max()

        let running = list.compactMap { file in watch[file.key].flatMap { $0.inProgress ? (file, $0) : nil } }
        if let current = running.max(by: { $0.1.updatedAt < $1.1.updatedAt }) {
            state.resumeFile = current.0
            state.resumePosition = current.1.position
            state.fraction = current.1.fraction
            state.remainingMinutes = max(1, Int((current.1.duration - current.1.position) / 60))
            state.inProgress = true
        } else {
            // Next episode after the last one finished.
            let lastWatched = list.lastIndex { watch[$0.key]?.watched == true }
            let next = lastWatched.map { $0 + 1 } ?? 0
            state.resumeFile = next < list.count ? list[next] : list.first
            if state.watchedEpisodes > 0 && !state.watched {
                state.inProgress = true
                state.fraction = Double(state.watchedEpisodes) / Double(list.count)
            }
        }
        return state
    }

    func entry(for file: MediaFile) -> WatchEntry? { watch[file.key] }

    nonisolated static func isFinished(position: Double, duration: Double) -> Bool {
        duration > 0 && position / duration >= 0.93
    }

    /// Called by the player every few seconds.
    func setProgress(fileKey: String, position: Double, duration: Double) {
        guard duration > 0 else { return }
        let finished = Self.isFinished(position: position, duration: duration)
        let wasWatched = watch[fileKey]?.watched ?? false
        watch[fileKey] = WatchEntry(position: finished ? 0 : position, duration: duration,
                                    watched: finished || wasWatched, updatedAt: Date())
        scheduleSave()
        schedulePush()
    }

    func setWatched(_ watched: Bool, title: Title) {
        for file in files(of: title) { setWatched(watched, file: file) }
    }

    func setWatched(_ watched: Bool, file: MediaFile) {
        let duration = watch[file.key]?.duration ?? file.probe?.duration ?? 0
        watch[file.key] = WatchEntry(position: 0, duration: duration, watched: watched, updatedAt: Date())
        scheduleSave()
        schedulePush()
    }

    /// Takes a title out of Continue Watching without marking it as seen.
    func clearProgress(title: Title) {
        for file in files(of: title) {
            guard let entry = watch[file.key], entry.inProgress else { continue }
            watch[file.key] = WatchEntry(position: 0, duration: entry.duration, watched: entry.watched, updatedAt: Date())
        }
        scheduleSave()
        schedulePush()
    }

    // MARK: - Track choices

    func setAudioChoice(_ index: Int?, fileKey: String) {
        var choice = trackChoices[fileKey] ?? TrackChoice()
        choice.audio = index
        trackChoices[fileKey] = choice
        scheduleSave()
    }

    /// `nil` goes back to choosing by language.
    func setSubtitleChoice(_ subtitle: SubtitleChoice?, fileKey: String) {
        var choice = trackChoices[fileKey] ?? TrackChoice()
        choice.subtitle = subtitle
        trackChoices[fileKey] = choice
        scheduleSave()
    }

    // MARK: - Sync between Macs

    private var networkVolumeRoots: [URL] {
        Array(Set(sources.filter(\.isNetwork).compactMap { volumeRoots[$0.id] }))
    }

    func pullSync() async {
        let volumes = networkVolumeRoots
        let deviceID = settings.deviceID
        let (states, remoteSettings, cloud) = await Task.detached(priority: .utility) {
            () -> ([WatchSync.DeviceState], [CloudSync.SettingsState], Bool) in
            var directories = volumes.map(WatchSync.directory(volumeRoot:))
            var remoteSettings: [CloudSync.SettingsState] = []
            let cloud = CloudSync.directory
            if let cloud {
                CloudSync.requestDownloads(in: cloud)
                directories.append(cloud)
                remoteSettings = CloudSync.readOtherSettings(in: cloud, ownDeviceID: deviceID)
            }
            let states = directories.flatMap { WatchSync.readOthers(directory: $0, ownDeviceID: deviceID) }
            return (states, remoteSettings, cloud != nil)
        }.value
        cloudAvailable = cloud

        var changed = false
        for state in states {
            if WatchSync.merge(state.entries, into: &watch) { changed = true }
            for (key, titleID) in state.matches where manualMatches[key] == nil {
                manualMatches[key] = titleID
                if files[key] != nil, files[key]?.titleID != titleID {
                    files[key]?.titleID = nil
                    changed = true
                }
            }
        }
        if changed { scheduleSave() }

        var changedSettings = Set<String>()
        for state in remoteSettings { changedSettings.formUnion(settings.apply(remote: state.values)) }
        // New keys from the other Mac: fetch what they unlock, unless a scan is already doing that.
        if !changedSettings.isDisjoint(with: ["tmdbKey", "omdbKey", "openSubtitlesKey"]), !isScanning {
            Task { await refresh() }
        }
    }

    func schedulePush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await self?.pushSync()
        }
    }

    func pushSync() async {
        let volumes = networkVolumeRoots
        let state = WatchSync.DeviceState(device: settings.deviceName, deviceID: settings.deviceID, updated: Date(),
                                          entries: watch, matches: manualMatches)
        let preferences = CloudSync.SettingsState(device: settings.deviceName, deviceID: settings.deviceID,
                                                  updated: Date(), values: settings.syncedValues())
        let cloud = await Task.detached(priority: .utility) { () -> Bool? in
            for volume in volumes { WatchSync.write(state, directory: WatchSync.directory(volumeRoot: volume)) }
            guard let cloud = CloudSync.directory else { return nil }
            let wroteWatch = WatchSync.write(state, directory: cloud)
            let wroteSettings = CloudSync.write(preferences, in: cloud)
            return wroteWatch && wroteSettings
        }.value
        cloudAvailable = cloud != nil
        if cloud == true { lastCloudSync = Date() }
    }

    // MARK: - Subtitles

    /// Languages a file already has subtitles for, in files next to it or inside it.
    func subtitleLanguages(of file: MediaFile) -> Set<String> {
        var result = Set(file.sidecarSubs.compactMap { Format.languageCode($0.language) })
        for track in file.probe?.subtitles ?? [] where !track.isForced {
            if let code = Format.languageCode(track.language) { result.insert(code) }
        }
        return result
    }

    private func subtitleQuery(for file: MediaFile, languages: [String]) async -> OpenSubtitles.Query {
        let title = file.titleID.flatMap { titles[$0] }
        let url = url(for: file)
        let hash = await Task.detached(priority: .utility) { url.flatMap { OpenSubtitles.movieHash(of: $0) } }.value
        let isEpisode = file.parsed.isShow
        return OpenSubtitles.Query(
            imdbID: isEpisode ? nil : title?.imdbID,
            parentImdbID: isEpisode ? title?.imdbID : nil,
            title: title?.name ?? file.parsed.title,
            year: title?.year ?? file.parsed.year,
            season: file.parsed.season, episode: file.parsed.episode,
            movieHash: hash, fileName: file.fileName, languages: languages)
    }

    func searchSubtitles(for file: MediaFile, languages: [String]) async throws -> [SubtitleCandidate] {
        let query = await subtitleQuery(for: file, languages: languages)
        return try await OpenSubtitles.shared.search(query, key: settings.openSubtitlesKey)
    }

    /// Downloads a subtitle and stores it beside the film (or in the local cache if the disk is read-only).
    @discardableResult
    func downloadSubtitle(_ candidate: SubtitleCandidate, for file: MediaFile) async throws -> SubtitleFile {
        let raw = try await OpenSubtitles.shared.download(candidate, key: settings.openSubtitlesKey,
                                                          user: settings.openSubtitlesUser,
                                                          password: settings.openSubtitlesPassword)
        let text = SubtitleRepair.decode(raw, languageHint: candidate.language) ?? String(decoding: raw, as: UTF8.self)
        let data = Data(text.utf8)
        let base = (file.fileName as NSString).deletingPathExtension
        let name = "\(base).\(candidate.language.isEmpty ? "und" : candidate.language).srt"

        var saved: SubtitleFile?
        if let videoURL = url(for: file), let root = roots[file.sourceID] {
            let target = videoURL.deletingLastPathComponent().appendingPathComponent(name)
            let ok = await Task.detached(priority: .utility) { (try? data.write(to: target, options: .atomic)) != nil }.value
            if ok { saved = SubtitleFile(path: Scanner.relativePath(of: target, to: root), language: candidate.language) }
        }
        if saved == nil {
            let dir = AppSettings.supportDirectory.appendingPathComponent("Subtitles", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appendingPathComponent(name)
            try data.write(to: target, options: .atomic)
            saved = SubtitleFile(path: target.path, language: candidate.language, isLocalCache: true)
        }
        if let saved, files[file.key]?.sidecarSubs.contains(where: { $0.path == saved.path }) == false {
            files[file.key]?.sidecarSubs.append(saved)
        }
        scheduleSave()
        return saved!
    }

    /// One automatic attempt per file: fetch the most wanted language that is missing.
    private func autoSubtitles(_ key: String) async {
        guard settings.autoDownloadSubtitles,
              !settings.openSubtitlesKey.trimmingCharacters(in: .whitespaces).isEmpty,
              let file = files[key], !file.subtitleSearchDone, isAvailable(file) else { return }
        let preferred = settings.preferredLanguages
        let existing = subtitleLanguages(of: file)
        // Nothing to do when the first choice is already there.
        guard let first = preferred.first, !existing.contains(first) else {
            files[key]?.subtitleSearchDone = true
            return
        }
        do {
            let wanted = preferred.filter { !existing.contains($0) }
            let results = try await searchSubtitles(for: file, languages: wanted)
            // Best result in the most wanted language that has any.
            for language in wanted {
                if let best = results.first(where: { $0.language == language && !$0.machineTranslated }) {
                    try await downloadSubtitle(best, for: file)
                    break
                }
                // Stop at the first language we already have a fallback for.
                if preferred.drop(while: { $0 != language }).dropFirst().contains(where: existing.contains) { break }
            }
            files[key]?.subtitleSearchDone = true
        } catch SubtitleError.quota {
            // Try again another day.
        } catch {
            files[key]?.subtitleSearchDone = true
        }
    }

    // MARK: - Home screen rows

    func homeRows() -> [HomeRow] {
        let all = allTitles
        var states: [String: TitleState] = [:]
        for title in all { states[title.id] = state(of: title) }
        func st(_ t: Title) -> TitleState { states[t.id] ?? TitleState() }

        var rows: [HomeRow] = []

        let continuing = all.filter { st($0).inProgress }
            .sorted { (st($0).lastActivity ?? .distantPast) > (st($1).lastActivity ?? .distantPast) }
        if !continuing.isEmpty {
            rows.append(HomeRow(id: "continue", name: "Continue Watching", style: .landscape, titles: continuing))
        }

        // Finished titles live only in the Watched row at the bottom.
        let unwatched = all.filter { !st($0).watched || st($0).inProgress }

        let recent = unwatched.sorted { dateAdded($0) > dateAdded($1) }.prefix(24)
        if !recent.isEmpty {
            rows.append(HomeRow(id: "recent", name: "Recently Added", style: .poster, titles: Array(recent)))
        }

        let shows = unwatched.filter { $0.kind == .show }
        let movies = unwatched.filter { $0.kind == .movie }
        if !shows.isEmpty {
            rows.append(HomeRow(id: "shows", name: "Series", style: .poster, titles: shows))
        }

        var collections: [String: [Title]] = [:]
        for title in movies { if let c = title.collection { collections[c, default: []].append(title) } }
        for (name, list) in collections.sorted(by: { $0.key < $1.key }) where list.count >= 2 {
            rows.append(HomeRow(id: "collection-" + name, name: name, style: .poster,
                                titles: list.sorted { ($0.year ?? 0) < ($1.year ?? 0) }))
        }

        // Genre rows only earn their place once the library is big enough to fill them.
        var genreRows: [HomeRow] = []
        if unwatched.count >= 12 {
            var byGenre: [String: [Title]] = [:]
            for title in unwatched { for genre in title.genres { byGenre[genre, default: []].append(title) } }
            genreRows = byGenre.filter { $0.value.count >= 4 }
                .sorted { $0.value.count > $1.value.count }
                .prefix(8)
                .map { HomeRow(id: "genre-" + $0.key, name: $0.key, style: .poster, titles: $0.value) }
        }
        if genreRows.isEmpty {
            if !movies.isEmpty && (movies.count > recent.count || !shows.isEmpty) {
                rows.append(HomeRow(id: "movies", name: "Movies", style: .poster, titles: movies))
            }
        } else {
            rows.append(contentsOf: genreRows)
        }

        let watched = all.filter { st($0).watched && !st($0).inProgress }
            .sorted { (st($0).lastActivity ?? .distantPast) > (st($1).lastActivity ?? .distantPast) }
        if !watched.isEmpty {
            rows.append(HomeRow(id: "watched", name: "Watched", style: .watched, titles: watched))
        }
        return rows
    }

    func search(_ text: String, kind: MediaKind? = nil, genre: String? = nil) -> [Title] {
        let needle = NameParser.normalized(text)
        return allTitles.filter { title in
            if let kind, title.kind != kind { return false }
            if let genre, !title.genres.contains(genre) { return false }
            if needle.isEmpty { return true }
            if NameParser.normalized(title.name).contains(needle) { return true }
            if title.cast.contains(where: { NameParser.normalized($0.name).contains(needle) }) { return true }
            if let director = title.director, NameParser.normalized(director).contains(needle) { return true }
            return false
        }
    }
}
