import SwiftUI
import AppKit
import Combine

struct PlayerView: View {
    let session: PlayerSession

    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @StateObject private var player = MPVPlayer(volume: AppSettings.shared.volume,
                                                subtitleScale: AppSettings.shared.subtitleScale)

    @State private var index: Int
    @State private var controlsVisible = true
    @State private var lastActivity = Date()
    @State private var scrubPosition: Double?
    @State private var lastScrubSeek = Date.distantPast
    @State private var showSubtitlePanel = false
    @State private var showAudioPanel = false
    @State private var showSubtitleSearch = false
    @State private var nextCountdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var isFullScreen = false
    /// Stored path of each subtitle file → the cleaned-up copy mpv was given.
    @State private var playableSubtitles: [String: String] = [:]

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(session: PlayerSession) {
        self.session = session
        _index = State(initialValue: session.index)
    }

    private var file: MediaFile { session.queue[min(index, session.queue.count - 1)] }
    private var title: Title? { library.titles[session.titleID] }
    private var hasNext: Bool { index + 1 < session.queue.count }
    private var panelOpen: Bool { showSubtitlePanel || showAudioPanel || showSubtitleSearch }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MPVVideoView(player: player)
                .ignoresSafeArea()

            // Clicks on the picture: one toggles pause, two toggle full screen.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { toggleFullScreen() }
                .onTapGesture { player.togglePause(); bump() }

            if player.isLoading || player.isBuffering {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }

            if let message = player.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 34))
                    Text(message).font(.system(size: 15, weight: .medium))
                    Button("Close") { close() }.buttonStyle(PillButtonStyle(prominent: true))
                }
                .padding(30)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
            }

            if let toast {
                Text(toast)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 80)
                    .transition(.opacity)
            }

            controls
                .opacity(controlsVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)

            if let seconds = nextCountdown, hasNext {
                nextEpisodeCard(seconds: seconds)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 40)
                    .padding(.bottom, 130)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .foregroundStyle(.white)
        .onContinuousHover { phase in
            if case .active = phase { bump() }
        }
        .onAppear(perform: start)
        .onDisappear(perform: teardown)
        .onReceive(ticker) { _ in tick() }
        .trackFullScreen($isFullScreen)
        .sheet(isPresented: $showSubtitleSearch) {
            SubtitleSheet(file: file) { saved in
                attach(saved, select: true)
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 0) {
            // Top: back and title.
            HStack(spacing: 14) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(IconButtonStyle())
                .help("Back (Esc)")

                VStack(alignment: .leading, spacing: 2) {
                    Text(title?.name ?? file.parsed.title)
                        .font(.system(size: 17, weight: .bold))
                    if let detail = episodeLine {
                        Text(detail)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer()
            }
            // Lined up with the scrubber's left edge; in a window it sits just under the traffic lights.
            .padding(.leading, 32)
            .padding(.trailing, 32)
            .padding(.top, isFullScreen ? 24 : 40)
            .padding(.bottom, 40)
            .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            // Bottom: scrubber and buttons.
            VStack(spacing: 12) {
                Scrubber(position: scrubPosition ?? player.position, duration: player.duration) { value, finished in
                    bump()
                    if finished {
                        player.seek(to: value, exact: true)
                        scrubPosition = nil
                    } else {
                        scrubPosition = value
                        // Dragging over a network disk: seek a few times a second, not on every pixel.
                        if Date().timeIntervalSince(lastScrubSeek) > 0.2 {
                            lastScrubSeek = Date()
                            player.seek(to: value, exact: false)
                        }
                    }
                }

                HStack(spacing: 18) {
                    Button { player.togglePause(); bump() } label: {
                        Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 24, weight: .bold))
                            .frame(width: 40, height: 36)
                    }
                    .help("Play / Pause (Space)")
                    Button { player.seek(by: -10); bump() } label: {
                        Image(systemName: "gobackward.10").font(.system(size: 20, weight: .semibold))
                    }
                    .help("Back 10 seconds (← goes back 5)")
                    Button { player.seek(by: 10); bump() } label: {
                        Image(systemName: "goforward.10").font(.system(size: 20, weight: .semibold))
                    }
                    .help("Forward 10 seconds (→ goes forward 5)")

                    HStack(spacing: 8) {
                        Button { player.toggleMute() } label: {
                            Image(systemName: player.isMuted || player.volume < 1 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 16))
                                .frame(width: 24)
                        }
                        Slider(value: Binding(get: { player.volume }, set: { player.setVolume($0); AppSettings.shared.volume = $0 }), in: 0...100)
                            .controlSize(.small)
                            .frame(width: 90)
                            .tint(.white)
                    }

                    Text("\(Format.clock(scrubPosition ?? player.position)) / \(Format.clock(player.duration))")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))

                    Spacer()

                    if hasNext {
                        Button { playNext() } label: {
                            Image(systemName: "forward.end.fill").font(.system(size: 17))
                        }
                        .help("Next episode")
                    }

                    speedReadout

                    Button { showAudioPanel.toggle() } label: {
                        Image(systemName: "waveform").font(.system(size: 17, weight: .semibold))
                    }
                    .help("Audio")
                    .popover(isPresented: $showAudioPanel, arrowEdge: .top) { audioPanel }

                    Button { showSubtitlePanel.toggle() } label: {
                        Image(systemName: player.subtitleTracks.contains(where: \.isSelected) ? "captions.bubble.fill" : "captions.bubble")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .help("Subtitles")
                    .popover(isPresented: $showSubtitlePanel, arrowEdge: .top) { subtitlePanel }

                    Button(action: toggleFullScreen) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 16, weight: .semibold))
                    }
                    .help("Full screen (F)")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 32)
            .padding(.top, 50)
            .padding(.bottom, 22)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        }
        .allowsHitTesting(controlsVisible)
    }

    /// How fast the film is arriving from the disk, so a slow network is visible at a glance.
    @ViewBuilder
    private var speedReadout: some View {
        if player.readSpeed > 0 || player.bufferedSeconds > 0 {
            let starving = player.isBuffering || (!player.isPaused && !player.isLoading && player.bufferedSeconds < 2)
            HStack(spacing: 5) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                Text(Format.bitrate(bytesPerSecond: player.readSpeed))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(starving ? Color.orange : Color.white.opacity(0.75))
            .frame(minWidth: 78, alignment: .trailing)
            .help("Reading from the disk at \(Format.bitrate(bytesPerSecond: player.readSpeed)), with \(Int(player.bufferedSeconds)) seconds of film buffered ahead.")
        }
    }

    private var episodeLine: String? {
        guard let s = file.parsed.season, let e = file.parsed.episode else { return nil }
        let name = title?.episodeMeta(season: s, episode: e)?.name
        return "S\(s) · E\(e)" + (name.map { "  ·  \($0)" } ?? "")
    }

    private var audioPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Audio").font(.system(size: 13, weight: .bold)).padding(.bottom, 4)
            if player.audioTracks.isEmpty {
                Text("No audio tracks").foregroundStyle(.secondary)
            }
            ForEach(player.audioTracks) { track in
                trackButton(track.label, selected: track.isSelected) {
                    player.selectAudio(track.id)
                    library.setAudioChoice(player.audioTracks.firstIndex { $0.id == track.id }, fileKey: file.key)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 260, alignment: .leading)
    }

    private var subtitlePanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Subtitles").font(.system(size: 13, weight: .bold)).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    trackButton("Off", selected: !player.subtitleTracks.contains(where: \.isSelected)) {
                        player.selectSubtitle(nil)
                        library.setSubtitleChoice(.off, fileKey: file.key)
                    }
                    ForEach(player.subtitleTracks) { track in
                        trackButton(track.label, selected: track.isSelected) {
                            player.selectSubtitle(track.id)
                            if let choice = choice(for: track) { library.setSubtitleChoice(choice, fileKey: file.key) }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)

            Divider().padding(.vertical, 6)

            HStack(spacing: 8) {
                Text("Timing").font(.system(size: 12))
                Spacer()
                Button { player.setSubDelay(player.subDelay - 0.1) } label: { Image(systemName: "minus") }
                    .help("Show subtitles earlier (Z)")
                Text(String(format: "%+.1f s", player.subDelay))
                    .font(.system(size: 12).monospacedDigit())
                    .frame(width: 52)
                Button { player.setSubDelay(player.subDelay + 0.1) } label: { Image(systemName: "plus") }
                    .help("Show subtitles later (X)")
                Button("Reset") { player.setSubDelay(0) }
                    .disabled(abs(player.subDelay) < 0.05)
            }
            .controlSize(.small)

            HStack(spacing: 8) {
                Text("Size").font(.system(size: 12))
                Spacer()
                Button { resizeSubtitles(to: player.subScale - 0.05) } label: { Image(systemName: "minus") }
                    .help("Smaller subtitles (−)")
                Text("\(Int((player.subScale * 100).rounded()))%")
                    .font(.system(size: 12).monospacedDigit())
                    .frame(width: 52)
                Button { resizeSubtitles(to: player.subScale + 0.05) } label: { Image(systemName: "plus") }
                    .help("Larger subtitles (+)")
                Button("Reset") { resizeSubtitles(to: 1) }
                    .disabled(abs(player.subScale - 1) < 0.01)
                    .help("Normal size (0)")
            }
            .controlSize(.small)

            Button {
                showSubtitlePanel = false
                player.pause()
                showSubtitleSearch = true
            } label: {
                Label("Find more online…", systemImage: "magnifyingglass")
            }
            .controlSize(.small)
            .padding(.top, 6)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }

    private func trackButton(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .opacity(selected ? 1 : 0)
                Text(label).font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func nextEpisodeCard(seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Next episode in \(seconds)")
                .font(.system(size: 14, weight: .bold))
            HStack(spacing: 8) {
                Button("Play Now") { playNext() }.buttonStyle(PillButtonStyle(prominent: true))
                Button("Cancel") { cancelCountdown() }.buttonStyle(PillButtonStyle())
            }
        }
        .padding(16)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
    }

    // MARK: - Lifecycle

    private func start() {
        player.onFileLoaded = { fileLoaded() }
        player.onEnded = { ended() }
        // The search field may still hold the keyboard; the player's shortcuts need it.
        (NSApp.keyWindow ?? NSApp.mainWindow)?.makeFirstResponder(nil)
        installKeys()
        loadCurrent(startOver: session.startOver)
    }

    private func loadCurrent(startOver: Bool) {
        cancelCountdown()
        guard let url = library.url(for: file), FileManager.default.fileExists(atPath: url.path) else {
            player.isLoading = false
            player.errorMessage = "This film is on a disk that is not connected right now."
            return
        }
        var startAt: Double?
        if !startOver, let entry = library.entry(for: file), entry.inProgress {
            startAt = max(0, entry.position - 3)
        }
        playableSubtitles = [:]
        // The audio track picked on the film's page, if any; mpv numbers them from 1.
        let audio = library.trackChoices[file.key]?.audio.map { $0 + 1 }
        player.load(path: url.path, startAt: startAt, audioTrack: audio)
    }

    private func fileLoaded() {
        // Subtitle files next to the film, converted to clean UTF-8 first.
        let subs = file.sidecarSubs
        let current = file
        Task {
            for sub in subs {
                guard let url = library.subtitleURL(sub, of: current) else { continue }
                let playable = await Task.detached(priority: .userInitiated) {
                    SubtitleRepair.playableCopy(of: url, languageHint: sub.language)
                }.value
                playableSubtitles[sub.path] = playable.path
                player.addSubtitle(path: playable.path, title: Format.languageCode(sub.language).map(Format.languageName) ?? "Subtitle file",
                                   language: Format.languageCode(sub.language), select: false)
            }
            try? await Task.sleep(for: .milliseconds(350))
            chooseSubtitle()
        }
    }

    /// Shows the subtitle picked for this film, or the one that best fits the preferred languages.
    private func chooseSubtitle(ignoringOff: Bool = false) {
        let tracks = player.subtitleTracks
        guard !tracks.isEmpty else { return }
        switch library.trackChoices[file.key]?.subtitle {
        case .off where !ignoringOff:
            player.selectSubtitle(nil)
            return
        case .embedded(let index):
            let inside = tracks.filter { !$0.isExternal }
            if inside.indices.contains(index) {
                player.selectSubtitle(inside[index].id)
                return
            }
        case .file(let path):
            if let playable = playableSubtitles[path], let track = tracks.first(where: { sameFile($0.externalFile, playable) }) {
                player.selectSubtitle(track.id)
                return
            }
        default:
            break
        }
        let choice = SubtitlePicker.pick(tracks, preferred: AppSettings.shared.preferredLanguages,
                                         language: \.language, isFile: \.isExternal, isForced: \.isForced)
        player.selectSubtitle(choice?.id)
    }

    private func sameFile(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        return URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }

    /// How a track in the player is remembered for next time.
    private func choice(for track: PlayerTrack) -> SubtitleChoice? {
        if track.isExternal {
            return playableSubtitles.first { sameFile(track.externalFile, $0.value) }.map { .file($0.key) }
        }
        return player.subtitleTracks.filter { !$0.isExternal }.firstIndex { $0.id == track.id }.map { .embedded($0) }
    }

    private func attach(_ subtitle: SubtitleFile, select: Bool) {
        guard let url = library.subtitleURL(subtitle, of: file) else { return }
        let playable = SubtitleRepair.playableCopy(of: url, languageHint: subtitle.language)
        playableSubtitles[subtitle.path] = playable.path
        player.addSubtitle(path: playable.path, title: Format.languageCode(subtitle.language).map(Format.languageName) ?? "Subtitle file",
                           language: Format.languageCode(subtitle.language), select: select)
        if select { library.setSubtitleChoice(.file(subtitle.path), fileKey: file.key) }
    }

    private func tick() {
        // Save progress every five seconds of playback.
        if !player.isLoading, !player.isPaused, player.duration > 0, Int(player.position) % 5 == 0 {
            saveProgress()
        }
        // Hide the controls after a few idle seconds.
        if controlsVisible, !player.isPaused, !panelOpen, scrubPosition == nil,
           Date().timeIntervalSince(lastActivity) > 3 {
            controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func bump() {
        lastActivity = Date()
        if !controlsVisible { controlsVisible = true }
    }

    private func saveProgress() {
        guard player.duration > 0, player.position > 0 else { return }
        library.setProgress(fileKey: file.key, position: player.position, duration: player.duration)
    }

    private func ended() {
        if player.duration > 0 {
            library.setProgress(fileKey: file.key, position: player.duration, duration: player.duration)
        }
        guard hasNext else {
            close()
            return
        }
        guard AppSettings.shared.autoPlayNextEpisode else {
            bump()
            return
        }
        nextCountdown = 6
        countdownTask = Task {
            while let remaining = nextCountdown, remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                nextCountdown = remaining - 1
            }
            if !Task.isCancelled { playNext() }
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        nextCountdown = nil
    }

    private func playNext() {
        guard hasNext else { return }
        saveProgress()
        cancelCountdown()
        index += 1
        loadCurrent(startOver: true)
        bump()
    }

    private func close() {
        saveProgress()
        nav.player = nil
    }

    private func teardown() {
        cancelCountdown()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        player.shutdown()
        NSCursor.unhide()
        Task { await library.pushSync() }
    }

    private func toggleFullScreen() {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil)
    }

    private func resizeSubtitles(to scale: Double) {
        let value = min(max((scale * 20).rounded() / 20, 0.4), 3)
        player.setSubScale(value)
        AppSettings.shared.subtitleScale = value
        show("Subtitle size \(Int((value * 100).rounded()))%")
    }

    private func show(_ text: String) {
        toastTask?.cancel()
        withAnimation { toast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { withAnimation { toast = nil } }
        }
    }

    // MARK: - Keyboard

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Leave typing alone (the subtitle search sheet, for example).
            if showSubtitleSearch || event.window?.firstResponder is NSTextView { return event }
            if event.modifierFlags.contains(.command) { return event }
            switch event.keyCode {
            case 49: player.togglePause(); bump()                       // space
            case 123: player.seek(by: event.modifierFlags.contains(.shift) ? -60 : -5); bump()    // ←
            case 124: player.seek(by: event.modifierFlags.contains(.shift) ? 60 : 5); bump()      // →
            case 126: player.setVolume(player.volume + 5); AppSettings.shared.volume = min(player.volume + 5, 100)
                show("Volume \(Int(min(player.volume + 5, 100)))%")                               // ↑
            case 125: player.setVolume(player.volume - 5); AppSettings.shared.volume = max(player.volume - 5, 0)
                show("Volume \(Int(max(player.volume - 5, 0)))%")                                 // ↓
            case 53:                                                                               // esc
                if let window = event.window, window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                } else {
                    close()
                }
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "f": toggleFullScreen()
                case "m": player.toggleMute()
                case "+", "=": resizeSubtitles(to: player.subScale + 0.05)
                case "-", "_": resizeSubtitles(to: player.subScale - 0.05)
                case "0": resizeSubtitles(to: 1)
                case "z":
                    player.setSubDelay(player.subDelay - 0.1)
                    show(String(format: "Subtitles %+.1f s", player.subDelay - 0.1))
                case "x":
                    player.setSubDelay(player.subDelay + 0.1)
                    show(String(format: "Subtitles %+.1f s", player.subDelay + 0.1))
                case "v":
                    if player.subtitleTracks.contains(where: \.isSelected) {
                        player.selectSubtitle(nil)
                        show("Subtitles off")
                    } else {
                        chooseSubtitle(ignoringOff: true)
                        show("Subtitles on")
                    }
                case "n": playNext()
                default: return event
                }
            }
            return nil
        }
    }
}

/// Seek bar: click or drag anywhere on it; shows the time under the pointer.
private struct Scrubber: View {
    var position: Double
    var duration: Double
    /// Value in seconds, and whether the drag has ended.
    var onSeek: (Double, Bool) -> Void

    @State private var hoverX: CGFloat?
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
            let active = hoverX != nil || dragging
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.28))
                    .frame(height: active ? 6 : 4)
                Capsule().fill(Theme.accent)
                    .frame(width: max(width * fraction, 0), height: active ? 6 : 4)
                Circle().fill(.white)
                    .frame(width: 14, height: 14)
                    .offset(x: width * fraction - 7)
                    .opacity(active ? 1 : 0)
                if let x = hoverX, duration > 0 {
                    Text(Format.clock(Double(x / width) * duration))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .offset(x: min(max(x - 26, 0), width - 56), y: -24)
                }
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        dragging = true
                        let x = min(max(value.location.x, 0), width)
                        hoverX = x
                        onSeek(Double(x / width) * duration, false)
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        dragging = false
                        let x = min(max(value.location.x, 0), width)
                        onSeek(Double(x / width) * duration, true)
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = min(max(point.x, 0), width)
                case .ended: if !dragging { hoverX = nil }
                }
            }
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .frame(height: 22)
    }
}
