import Foundation
import Libmpv

/// Opens a file with a headless mpv to read its real duration, resolution, codecs and tracks.
enum MediaProbe {

    /// Blocking; call from a background queue. Returns nil when the file cannot be opened.
    static func probe(path: String, timeout: TimeInterval = 30) -> ProbeInfo? {
        guard let mpv = mpv_create() else { return nil }
        defer { mpv_terminate_destroy(mpv) }

        let options: [(String, String)] = [
            ("vo", "null"), ("ao", "null"), ("pause", "yes"), ("ytdl", "no"), ("config", "no"),
            ("terminal", "no"), ("audio-display", "no"), ("sub-auto", "no"), ("audio-file-auto", "no"),
            ("hwdec", "no"), ("cache", "no"), ("load-scripts", "no"), ("osc", "no"),
            ("demuxer-readahead-secs", "0"), ("vd-lavc-threads", "2"),
        ]
        for (name, value) in options { mpv_set_option_string(mpv, name, value) }
        mpv_request_log_messages(mpv, "no")
        guard mpv_initialize(mpv) >= 0 else { return nil }

        var args: [UnsafeMutablePointer<CChar>?] = ["loadfile", path].map { strdup($0) }
        args.append(nil)
        defer { args.forEach { free($0) } }
        let status = args.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) {
                mpv_command(mpv, $0)
            }
        }
        guard status >= 0 else { return nil }

        // Wait for the demuxer to finish opening the file.
        let deadline = Date().addingTimeInterval(timeout)
        var loaded = false
        while Date() < deadline && !loaded {
            guard let event = mpv_wait_event(mpv, 0.5) else { continue }
            switch event.pointee.event_id {
            case MPV_EVENT_FILE_LOADED: loaded = true
            case MPV_EVENT_END_FILE, MPV_EVENT_SHUTDOWN: return nil
            default: break
            }
        }
        guard loaded else { return nil }

        var duration = 0.0
        mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &duration)
        let tracks = jsonArray(MPVPlayer.string(mpv, "track-list"))

        // Colour information only appears once the first frame is decoded.
        var gamma: String?
        let colourDeadline = Date().addingTimeInterval(4)
        while Date() < colourDeadline {
            if let value = MPVPlayer.string(mpv, "video-params/gamma"), !value.isEmpty {
                gamma = value
                break
            }
            _ = mpv_wait_event(mpv, 0.1)
        }

        var info = ProbeInfo(duration: duration, width: 0, height: 0, videoCodec: "", hdr: nil, fps: nil, audio: [], subtitles: [])
        var dolbyVision = false
        for track in tracks {
            let type = track["type"] as? String
            let codec = track["codec"] as? String ?? ""
            // Cover art shows up as a video track; skip it.
            if type == "video", track["albumart"] as? Bool != true, track["image"] as? Bool != true, info.width == 0 {
                info.width = track["demux-w"] as? Int ?? 0
                info.height = track["demux-h"] as? Int ?? 0
                info.videoCodec = codec
                info.fps = track["demux-fps"] as? Double
                if track["dolby-vision-profile"] != nil { dolbyVision = true }
            } else if type == "audio" {
                info.audio.append(AudioTrack(codec: codec,
                                             channels: track["demux-channel-count"] as? Int ?? 0,
                                             language: track["lang"] as? String,
                                             title: track["title"] as? String,
                                             isDefault: track["default"] as? Bool ?? false))
            } else if type == "sub" {
                info.subtitles.append(SubtitleTrack(codec: codec,
                                                    language: track["lang"] as? String,
                                                    title: track["title"] as? String,
                                                    isForced: track["forced"] as? Bool ?? false))
            }
        }

        switch gamma {
        case "pq": info.hdr = dolbyVision ? "Dolby Vision" : "HDR10"
        case "hlg": info.hdr = "HLG"
        default: info.hdr = dolbyVision ? "Dolby Vision" : nil
        }
        return info
    }

    /// Raw mpv answers, for the `--probe` diagnostic mode.
    static func rawDump(path: String) -> String {
        guard let info = probe(path: path) else { return "probe failed" }
        let data = (try? JSONEncoder.pretty.encode(info)) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func jsonArray(_ json: String?) -> [[String: Any]] {
        guard let json, let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
