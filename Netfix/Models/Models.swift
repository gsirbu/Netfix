import Foundation

enum MediaKind: String, Codable, Hashable {
    case movie, show
}

/// What we can tell about a video from its file and folder name alone.
struct ParsedName: Codable, Hashable {
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var resolution: String?
    var source: String?
    var videoCodec: String?
    var audio: String?
    var hdr: String?

    var isShow: Bool { season != nil && episode != nil }
}

struct SubtitleFile: Codable, Hashable, Identifiable {
    /// Absolute path when `isLocalCache`, otherwise relative to the source root.
    var path: String
    var language: String?
    var isLocalCache: Bool = false
    var id: String { path }
}

struct AudioTrack: Codable, Hashable {
    var codec: String
    var channels: Int
    var language: String?
    var title: String?
    var isDefault: Bool
}

struct SubtitleTrack: Codable, Hashable {
    var codec: String
    var language: String?
    var title: String?
    var isForced: Bool
}

/// What mpv reports once it has opened the file.
struct ProbeInfo: Codable, Hashable {
    var duration: Double
    var width: Int
    var height: Int
    var videoCodec: String
    var hdr: String?
    var fps: Double?
    var audio: [AudioTrack]
    var subtitles: [SubtitleTrack]
}

struct MediaFile: Codable, Identifiable, Hashable {
    /// File name plus size: the same on every Mac, whatever the mount point.
    var key: String
    var sourceID: UUID
    var relativePath: String
    var fileName: String
    var size: Int64
    var modified: Date
    var added: Date
    var parsed: ParsedName
    var sidecarSubs: [SubtitleFile] = []
    var probe: ProbeInfo?
    var titleID: String?
    var subtitleSearchDone: Bool = false

    var id: String { key }

    static func makeKey(fileName: String, size: Int64) -> String {
        "\(fileName)|\(size)"
    }
}

struct CastMember: Codable, Hashable, Identifiable {
    var name: String
    var character: String?
    var profilePath: String?
    var id: String { name + (character ?? "") }
}

struct EpisodeMeta: Codable, Hashable {
    var season: Int
    var episode: Int
    var name: String?
    var overview: String?
    var stillPath: String?
    var runtime: Int?
}

struct Title: Codable, Identifiable, Hashable {
    var id: String
    var kind: MediaKind
    var tmdbID: Int?
    var imdbID: String?
    var name: String
    var year: Int?
    var overview: String?
    var tagline: String?
    var runtime: Int?
    var genres: [String] = []
    var posterPath: String?
    var backdropPath: String?
    var tmdbRating: Double?
    var imdbRating: String?
    var rottenTomatoes: String?
    var metascore: String?
    var certification: String?
    var cast: [CastMember] = []
    var director: String?
    var collection: String?
    var episodes: [EpisodeMeta] = []
    var ratingsFetched: Bool = false
    var manualMatch: Bool = false

    var isIdentified: Bool { tmdbID != nil }

    var imdbURL: URL? {
        guard let imdbID, !imdbID.isEmpty else { return nil }
        return URL(string: "https://www.imdb.com/title/\(imdbID)/")
    }

    var rottenTomatoesURL: URL? {
        var c = URLComponents(string: "https://www.rottentomatoes.com/search")
        c?.queryItems = [URLQueryItem(name: "search", value: name)]
        return c?.url
    }

    func episodeMeta(season: Int, episode: Int) -> EpisodeMeta? {
        episodes.first { $0.season == season && $0.episode == episode }
    }
}

struct WatchEntry: Codable, Hashable {
    var position: Double
    var duration: Double
    var watched: Bool
    var updatedAt: Date

    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var inProgress: Bool { !watched && position > 30 }
}

/// Which subtitle a film should start with, when the viewer picked one by hand.
enum SubtitleChoice: Codable, Hashable {
    case off
    /// Position among the subtitle tracks inside the video file.
    case embedded(Int)
    /// A subtitle file next to the film, by its stored path.
    case file(String)
}

/// The audio and subtitle tracks picked for one file, on its page or in the player.
struct TrackChoice: Codable, Hashable {
    /// Position among the file's audio tracks.
    var audio: Int?
    var subtitle: SubtitleChoice?
}

enum SubtitlePicker {
    /// The subtitle a film starts with when nothing was picked by hand: the first wanted language
    /// (a file next to the film before a track inside it), then a subtitle file with no language in
    /// its name, then the remaining wanted languages in order.
    static func pick<T>(_ items: [T], preferred: [String],
                        language: (T) -> String?, isFile: (T) -> Bool, isForced: (T) -> Bool) -> T? {
        func find(_ wanted: String, file: Bool) -> T? {
            items.first { Format.languageCode(language($0)) == wanted && isFile($0) == file && !isForced($0) }
        }
        if let first = preferred.first, let match = find(first, file: true) ?? find(first, file: false) {
            return match
        }
        // A subtitle file with no language in its name was almost certainly put there on purpose.
        if let unnamed = items.first(where: { isFile($0) && Format.languageCode(language($0)) == nil }) {
            return unnamed
        }
        for wanted in preferred.dropFirst() {
            if let match = find(wanted, file: true) ?? find(wanted, file: false) { return match }
        }
        return nil
    }
}

/// One line of the subtitle menu on a film's page.
struct SubtitleOption: Identifiable, Hashable {
    var choice: SubtitleChoice
    var label: String
    var language: String?
    var isFile: Bool
    var isForced: Bool
    var id: SubtitleChoice { choice }

    /// Every subtitle a file has: the files next to it first, then the tracks inside it.
    static func all(for file: MediaFile) -> [SubtitleOption] {
        var result: [SubtitleOption] = []
        for sub in file.sidecarSubs {
            let name = Format.languageCode(sub.language).map(Format.languageName)
            result.append(SubtitleOption(choice: .file(sub.path), label: name.map { "\($0) (file)" } ?? "Subtitle file",
                                         language: sub.language, isFile: true, isForced: false))
        }
        for (index, track) in (file.probe?.subtitles ?? []).enumerated() {
            var parts = [Format.languageCode(track.language) != nil ? Format.languageName(track.language)
                                                                   : (track.title ?? "Track \(index + 1)")]
            if track.isForced { parts.append("Forced") }
            if let title = track.title, !title.isEmpty, Format.languageCode(track.language) != nil,
               title.lowercased() != Format.languageName(track.language).lowercased() {
                parts.append(title)
            }
            result.append(SubtitleOption(choice: .embedded(index), label: parts.joined(separator: " · "),
                                         language: track.language, isFile: false, isForced: track.isForced))
        }
        return result
    }

    static func automatic(among options: [SubtitleOption], preferred: [String]) -> SubtitleOption? {
        SubtitlePicker.pick(options, preferred: preferred, language: \.language, isFile: \.isFile, isForced: \.isForced)
    }
}

extension AudioTrack {
    var label: String {
        [Format.languageCode(language).map(Format.languageName), Format.audioCodec(codec), Format.channels(channels)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct Source: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// e.g. smb://192.168.0.1/Volume_A1 — nil for a plain local folder.
    var remountURL: String?
    /// Folder inside the share, "" for the whole share.
    var subpath: String = ""
    /// Used only when `remountURL` is nil.
    var localPath: String?

    var isNetwork: Bool { remountURL != nil }

    var displayLocation: String {
        if let remountURL {
            let clean = remountURL.replacingOccurrences(of: "GUEST:@", with: "", options: .caseInsensitive)
            return subpath.isEmpty ? clean : clean + "/" + subpath
        }
        return localPath ?? ""
    }
}

// MARK: - Formatting helpers

enum Format {
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Megabits per second, the unit people know from their internet connection.
    static func bitrate(bytesPerSecond: Double) -> String {
        let mbps = max(bytesPerSecond, 0) * 8 / 1_000_000
        return mbps >= 10 ? String(format: "%.0f Mbps", mbps) : String(format: "%.1f Mbps", mbps)
    }

    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func resolutionLabel(width: Int, height: Int) -> String {
        if width >= 3800 || height >= 2000 { return "4K" }
        if width >= 1900 || height >= 1000 { return "1080p" }
        if width >= 1200 || height >= 700 { return "720p" }
        if height > 0 { return "\(height)p" }
        return ""
    }

    static func resolutionLabel(parsed: String?) -> String? {
        guard let p = parsed?.lowercased() else { return nil }
        if p.contains("2160") || p == "4k" || p == "uhd" { return "4K" }
        return p
    }

    static func videoCodec(_ codec: String) -> String {
        switch codec.lowercased() {
        case "hevc", "h265": return "HEVC"
        case "h264", "avc": return "H.264"
        case "av1": return "AV1"
        case "vp9": return "VP9"
        case "mpeg4": return "MPEG-4"
        case "mpeg2video": return "MPEG-2"
        case "vc1": return "VC-1"
        default: return codec.uppercased()
        }
    }

    static func audioCodec(_ codec: String) -> String {
        switch codec.lowercased() {
        case "eac3": return "Dolby Digital+"
        case "ac3": return "Dolby Digital"
        case "truehd": return "Dolby TrueHD"
        case "dts": return "DTS"
        case "aac": return "AAC"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "mp3": return "MP3"
        case "vorbis": return "Vorbis"
        default:
            if codec.lowercased().hasPrefix("pcm") { return "PCM" }
            return codec.uppercased()
        }
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        case 0: return ""
        default: return "\(count) ch"
        }
    }

    private static let languageAliases: [String: String] = [
        "rum": "ro", "ron": "ro", "eng": "en", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de",
        "spa": "es", "ita": "it", "hun": "hu", "rus": "ru", "por": "pt", "dut": "nl", "nld": "nl",
        "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "pol": "pl", "tur": "tr", "gre": "el",
        "ell": "el", "bul": "bg", "srp": "sr", "hrv": "hr", "cze": "cs", "ces": "cs", "swe": "sv",
        "dan": "da", "nor": "no", "fin": "fi", "ara": "ar", "heb": "he", "ukr": "uk",
    ]

    /// Two-letter code for whatever a file or a track calls its language.
    static func languageCode(_ raw: String?) -> String? {
        guard let raw = raw?.lowercased().trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw == "und" { return nil }
        if let alias = languageAliases[raw] { return alias }
        if raw.count == 2 { return raw }
        if raw.count > 2, raw.contains("-") { return String(raw.prefix(2)) }
        return raw
    }

    static func languageName(_ raw: String?) -> String {
        guard let code = languageCode(raw) else { return "Unknown" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }
}
