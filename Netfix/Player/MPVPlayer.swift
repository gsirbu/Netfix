import Foundation
import AppKit
import SwiftUI
import Libmpv
import IOKit.pwr_mgt

/// The layer mpv draws into.
///
/// mpv's MoltenVK output only looks at the layer's size when it (re)configures its output, and it
/// reads it through `drawableSize`. So the size we want is kept in `wantedSize` and handed to mpv
/// from the getter; the real drawable only changes when mpv rebuilds its swapchain. In between,
/// Core Animation stretches the previous picture over the new bounds, which is what makes going
/// full screen look smooth instead of leaving the film in a corner.
final class MetalLayer: CAMetalLayer {
    private let sizeLock = NSLock()
    private var wanted = CGSize.zero

    var wantedSize: CGSize {
        get { sizeLock.lock(); defer { sizeLock.unlock() }; return wanted }
        set { sizeLock.lock(); wanted = newValue; sizeLock.unlock() }
    }

    override var drawableSize: CGSize {
        get {
            let size = wantedSize
            return size.width > 1 && size.height > 1 ? size : super.drawableSize
        }
        set {
            // MoltenVK sets 1×1 to flush a presentation; passing that on makes the picture flicker.
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue }
        }
    }

    // EDR has to be switched on from the main thread to take effect.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue }
            }
        }
    }
}

/// Tells macOS that someone is watching, so the screen neither dims nor sleeps and the screen
/// saver stays away. Held only while a film is actually running; a paused film lets the Mac rest.
final class DisplaySleepGuard {
    private var assertion: IOPMAssertionID = 0
    private var held = false

    func set(_ on: Bool) {
        guard on != held else { return }
        if on {
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Netfix is playing a film" as CFString, &assertion)
            held = result == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            held = false
        }
    }

    deinit { set(false) }
}

struct PlayerTrack: Identifiable, Hashable {
    var id: Int
    var type: String
    var title: String?
    var language: String?
    var codec: String?
    var channels: Int
    var isExternal: Bool
    var isSelected: Bool
    var isForced: Bool
    /// Path of the subtitle file, for tracks that were added from one.
    var externalFile: String?

    var label: String {
        var parts: [String] = []
        if let code = Format.languageCode(language) {
            parts.append(Format.languageName(code))
        } else if let title, !title.isEmpty {
            parts.append(title)
        } else {
            parts.append("Track \(id)")
        }
        if type == "audio" {
            let detail = [codec.map(Format.audioCodec), channels > 0 ? Format.channels(channels) : nil]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if !detail.isEmpty { parts.append(detail) }
        } else {
            if isForced { parts.append("Forced") }
            if isExternal { parts.append("External") }
            if let title, !title.isEmpty, Format.languageCode(language) != nil,
               title.lowercased() != Format.languageName(language).lowercased(), !isExternal {
                parts.append(title)
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Thin Swift wrapper around one libmpv instance that draws into a Metal layer.
final class MPVPlayer: ObservableObject {
    @Published var isPaused = false { didSet { updateSleepGuard() } }
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var isBuffering = false
    @Published var isLoading = true { didSet { updateSleepGuard() } }
    @Published var audioTracks: [PlayerTrack] = []
    @Published var subtitleTracks: [PlayerTrack] = []
    @Published var subDelay: Double = 0
    @Published var subScale: Double = 1
    @Published var volume: Double = 100
    @Published var isMuted = false
    @Published var errorMessage: String? { didSet { updateSleepGuard() } }
    /// Bytes per second read from the disk or the network, averaged over the last few seconds.
    @Published var readSpeed: Double = 0
    /// Seconds of film already read ahead of the playhead.
    @Published var bufferedSeconds: Double = 0

    /// Called on the main thread.
    var onFileLoaded: (() -> Void)?
    var onEnded: (() -> Void)?

    let layer = MetalLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "netfix.mpv.events", qos: .userInitiated)
    private var lastPublishedPosition: Double = -1
    private var endReported = false
    private var speedSamples: [Double] = []
    private var aspectNudged = false
    private let sleepGuard = DisplaySleepGuard()

    init(volume: Double, subtitleScale: Double = 1) {
        self.volume = volume
        self.subScale = subtitleScale
        layer.backgroundColor = NSColor.black.cgColor
        layer.framebufferOnly = true
        setup()
    }

    deinit { shutdown() }

    private func setup() {
        guard let handle = mpv_create() else {
            errorMessage = "The video engine could not start."
            return
        }
        mpv = handle

        var layerPointer = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPointer)

        let options: [(String, String)] = [
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            ("hwdec", "videotoolbox"),
            ("ytdl", "no"),
            ("config", "no"),
            ("terminal", "no"),
            ("osc", "no"),
            ("osd-level", "0"),
            ("input-default-bindings", "no"),
            ("input-vo-keyboard", "no"),
            ("input-media-keys", "yes"),
            ("keep-open", "yes"),
            ("idle", "yes"),
            ("audio-display", "no"),
            ("sub-auto", "no"),
            ("save-position-on-quit", "no"),
            ("cache", "yes"),
            ("cache-secs", "60"),
            ("demuxer-max-bytes", "256MiB"),
            ("demuxer-max-back-bytes", "64MiB"),
            ("sub-font-size", "46"),
            ("sub-scale", String(subScale)),
            ("sub-border-size", "2.4"),
            ("sub-shadow-offset", "1"),
            ("sub-margin-y", "44"),
            ("volume-max", "100"),
            ("volume", String(Int(volume))),
        ]
        for (name, value) in options {
            mpv_set_option_string(handle, name, value)
        }
        mpv_request_log_messages(handle, "error")

        guard mpv_initialize(handle) >= 0 else {
            errorMessage = "The video engine could not start."
            mpv_terminate_destroy(handle)
            mpv = nil
            return
        }

        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "mute", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "volume", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "sub-delay", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "track-list", MPV_FORMAT_NONE)
        mpv_observe_property(handle, 0, "cache-speed", MPV_FORMAT_INT64)

        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            Unmanaged<MPVPlayer>.fromOpaque(context).takeUnretainedValue().drainEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Stops playback and frees mpv. Safe to call more than once.
    func shutdown() {
        guard let handle = mpv else { return }
        mpv = nil
        sleepGuard.set(false)
        mpv_set_wakeup_callback(handle, nil, nil)
        queue.async { mpv_terminate_destroy(handle) }
    }

    private func updateSleepGuard() {
        sleepGuard.set(mpv != nil && !isPaused && !isLoading && errorMessage == nil)
    }

    // MARK: - Commands

    func load(path: String, startAt: Double?, audioTrack: Int? = nil) {
        endReported = false
        lastPublishedPosition = -1
        queue.async { self.speedSamples = [] }
        aspectNudged = false
        setString("video-aspect-override", "no")
        DispatchQueue.main.async {
            self.readSpeed = 0
            self.bufferedSeconds = 0
            self.isLoading = true
            self.position = startAt ?? 0
            self.duration = 0
            self.audioTracks = []
            self.subtitleTracks = []
        }
        var args = [path, "replace", "-1"]
        var perFile = ["aid=\(audioTrack.map(String.init) ?? "auto")"]
        if let startAt, startAt > 1 { perFile.append("start=\(Int(startAt))") }
        args.append(perFile.joined(separator: ","))
        command("loadfile", args)
        setFlag("pause", false)
    }

    func togglePause() { setFlag("pause", !isPaused) }
    func pause() { setFlag("pause", true) }

    func seek(by seconds: Double) {
        endReported = false
        command("seek", [String(seconds), "relative"])
    }

    func seek(to seconds: Double, exact: Bool) {
        endReported = false
        command("seek", [String(seconds), exact ? "absolute+exact" : "absolute+keyframes"])
    }

    func setVolume(_ value: Double) {
        var v = min(max(value, 0), 100)
        guard let mpv else { return }
        mpv_set_property(mpv, "volume", MPV_FORMAT_DOUBLE, &v)
        if isMuted && v > 0 { setFlag("mute", false) }
    }

    func toggleMute() { setFlag("mute", !isMuted) }

    func selectAudio(_ id: Int) { setString("aid", String(id)) }
    func selectSubtitle(_ id: Int?) { setString("sid", id.map(String.init) ?? "no") }

    func setSubDelay(_ value: Double) {
        var v = (value * 10).rounded() / 10
        guard let mpv else { return }
        mpv_set_property(mpv, "sub-delay", MPV_FORMAT_DOUBLE, &v)
    }

    /// 1 is the normal size; steps of 0.05 are small enough to land on what feels right.
    func setSubScale(_ value: Double) {
        var v = min(max((value * 20).rounded() / 20, 0.4), 3)
        guard let mpv else { return }
        mpv_set_property(mpv, "sub-scale", MPV_FORMAT_DOUBLE, &v)
        DispatchQueue.main.async { self.subScale = v }
    }

    func addSubtitle(path: String, title: String, language: String?, select: Bool) {
        var args = [path, select ? "select" : "auto", title]
        if let language { args.append(language) }
        command("sub-add", args)
    }

    /// Tells mpv that the layer has a new size.
    ///
    /// mpv's MoltenVK output has no resize notification of its own; it only measures the layer when
    /// the video format changes. Nudging the aspect ratio by a few hundredths of a percent (and back
    /// on the next call) is a format change mpv notices and nobody can see.
    func layerSizeChanged() {
        guard let mpv else { return }
        if aspectNudged {
            aspectNudged = false
            mpv_set_property_string(mpv, "video-aspect-override", "no")
            return
        }
        var aspect = 0.0
        guard mpv_get_property(mpv, "video-params/aspect", MPV_FORMAT_DOUBLE, &aspect) >= 0, aspect > 0 else {
            // Nothing on screen yet: mpv will measure the layer when the first picture arrives.
            return
        }
        aspectNudged = true
        mpv_set_property_string(mpv, "video-aspect-override", String(format: "%.6f", aspect * 1.0004))
    }

    // MARK: - Low level

    private func command(_ name: String, _ args: [String]) {
        guard let mpv else { return }
        var cargs: [UnsafeMutablePointer<CChar>?] = ([name] + args).map { strdup($0) }
        cargs.append(nil)
        defer { cargs.forEach { free($0) } }
        cargs.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { pointer in
                _ = mpv_command(mpv, pointer)
            }
        }
    }

    private func setFlag(_ name: String, _ value: Bool) {
        guard let mpv else { return }
        var flag: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &flag)
    }

    private func setString(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }

    static func string(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let cString = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cString) }
        return String(cString: cString)
    }

    // MARK: - Events

    private func drainEvents() {
        queue.async { [weak self] in
            while let self, let handle = self.mpv {
                guard let event = mpv_wait_event(handle, 0) else { break }
                let id = event.pointee.event_id
                if id == MPV_EVENT_NONE { break }
                self.handle(event.pointee, handle: handle)
            }
        }
    }

    private func handle(_ event: mpv_event, handle: OpaquePointer) {
        switch event.event_id {
        case MPV_EVENT_FILE_LOADED:
            DispatchQueue.main.async {
                self.isLoading = false
                self.onFileLoaded?()
            }
        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return }
            let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if end.reason == MPV_END_FILE_REASON_ERROR {
                let message = String(cString: mpv_error_string(end.error))
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.errorMessage = "This file could not be played (\(message))."
                }
            }
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let data = event.data else { return }
            let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
            let name = String(cString: property.name)
            propertyChanged(name, property, handle: handle)
        case MPV_EVENT_LOG_MESSAGE:
            guard let data = event.data else { return }
            let message = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
            if let text = message.text { NSLog("mpv: %@", String(cString: text)) }
        default:
            break
        }
    }

    private func propertyChanged(_ name: String, _ property: mpv_event_property, handle: OpaquePointer) {
        func double() -> Double? {
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return nil }
            return data.assumingMemoryBound(to: Double.self).pointee
        }
        func flag() -> Bool? {
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return nil }
            return data.assumingMemoryBound(to: Int32.self).pointee != 0
        }

        switch name {
        case "time-pos":
            guard let value = double() else { return }
            // mpv reports every frame; the interface only needs a few updates a second.
            if abs(value - lastPublishedPosition) >= 0.25 {
                lastPublishedPosition = value
                DispatchQueue.main.async { self.position = value }
            }
        case "duration":
            if let value = double() { DispatchQueue.main.async { self.duration = value } }
        case "pause":
            if let value = flag() { DispatchQueue.main.async { self.isPaused = value } }
        case "paused-for-cache":
            if let value = flag() { DispatchQueue.main.async { self.isBuffering = value } }
        case "mute":
            if let value = flag() { DispatchQueue.main.async { self.isMuted = value } }
        case "volume":
            if let value = double() { DispatchQueue.main.async { self.volume = value } }
        case "sub-delay":
            if let value = double() { DispatchQueue.main.async { self.subDelay = value } }
        case "eof-reached":
            if flag() == true && !endReported {
                endReported = true
                DispatchQueue.main.async { self.onEnded?() }
            }
        case "cache-speed":
            var speed = 0.0
            if property.format == MPV_FORMAT_INT64, let data = property.data {
                speed = Double(data.assumingMemoryBound(to: Int64.self).pointee)
            }
            // mpv reads in bursts once its buffer is full; a short average is what a person wants to see.
            speedSamples.append(speed)
            if speedSamples.count > 5 { speedSamples.removeFirst() }
            let average = speedSamples.reduce(0, +) / Double(speedSamples.count)
            var buffered = 0.0
            mpv_get_property(handle, "demuxer-cache-duration", MPV_FORMAT_DOUBLE, &buffered)
            DispatchQueue.main.async {
                self.readSpeed = average
                self.bufferedSeconds = buffered
            }
        case "track-list":
            let tracks = Self.parseTracks(Self.string(handle, "track-list"))
            DispatchQueue.main.async {
                self.audioTracks = tracks.filter { $0.type == "audio" }
                self.subtitleTracks = tracks.filter { $0.type == "sub" }
            }
        default:
            break
        }
    }

    static func parseTracks(_ json: String?) -> [PlayerTrack] {
        guard let json, let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { t in
            guard let id = t["id"] as? Int, let type = t["type"] as? String else { return nil }
            return PlayerTrack(
                id: id, type: type,
                title: t["title"] as? String,
                language: t["lang"] as? String,
                codec: t["codec"] as? String,
                channels: t["demux-channel-count"] as? Int ?? 0,
                isExternal: t["external"] as? Bool ?? false,
                isSelected: t["selected"] as? Bool ?? false,
                isForced: t["forced"] as? Bool ?? false,
                externalFile: t["external-filename"] as? String)
        }
    }
}

// MARK: - SwiftUI host

/// Hosts the player's Metal layer and keeps its drawable matched to the view size.
struct MPVVideoView: NSViewRepresentable {
    let player: MPVPlayer

    func makeNSView(context: Context) -> VideoHostView {
        VideoHostView(player: player)
    }

    func updateNSView(_ nsView: VideoHostView, context: Context) {}

    final class VideoHostView: NSView {
        private let metalLayer: MetalLayer
        private let player: MPVPlayer
        private var pendingResize: DispatchWorkItem?

        init(player: MPVPlayer) {
            self.player = player
            metalLayer = player.layer
            super.init(frame: .zero)
            wantsLayer = true
            layer = metalLayer
            layerContentsRedrawPolicy = .duringViewResize
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            sizeChanged()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            sizeChanged()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sizeChanged()
        }

        private func sizeChanged() {
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            metalLayer.contentsScale = scale
            metalLayer.frame = bounds
            let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
            guard size.width > 1, size.height > 1 else { return }
            pendingResize?.cancel()
            pendingResize = nil
            guard size != metalLayer.wantedSize else { return }

            // The very first size goes straight in, before mpv has drawn anything.
            if metalLayer.wantedSize == .zero {
                metalLayer.wantedSize = size
                return
            }
            // While a window is being dragged or is animating to full screen the size changes many
            // times; mpv is told once it settles.
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.metalLayer.wantedSize = size
                self.player.layerSizeChanged()
            }
            pendingResize = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }
}
