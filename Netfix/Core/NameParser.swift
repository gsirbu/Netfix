import Foundation

/// Turns release names such as
/// "Digger 2026 2160p WEB-DL DDP5 1 HDR H 265-MtD" into a title, a year and tech details.
enum NameParser {

    /// Tokens that always end the title.
    private static let hardStops: Set<String> = [
        "480p", "576p", "720p", "1080p", "1080i", "2160p", "4320p", "4k", "uhd",
        "bluray", "blu-ray", "bdrip", "brrip", "bdremux", "remux", "web-dl", "webdl", "webrip",
        "hdtv", "pdtv", "dvdrip", "dvdscr", "hdrip", "hdcam", "hdts", "telesync",
        "x264", "x265", "h264", "h265", "hevc", "xvid", "divx", "av1",
        "aac", "ac3", "eac3", "dts", "ddp", "ddp5", "dd5", "truehd", "atmos",
        "hdr10", "hdr", "dovi", "10bit", "8bit", "repack", "remastered",
    ]

    /// Tokens that end the title only when they are not its first word.
    /// Words that are common in real titles ("Limited", "Complete", "Dual") are deliberately left out.
    private static let softStops: Set<String> = [
        "web", "proper", "multi", "subbed", "dubbed", "amzn", "nf", "dsnp", "hmax", "atvp", "dv",
    ]

    static func parse(fileName: String, parentFolder: String?, grandparentFolder: String? = nil) -> ParsedName {
        let base = (fileName as NSString).deletingPathExtension
        var fromFile = parseSingle(base)

        // Episode numbering sometimes lives only in the file ("E05.mkv" inside "Season 2").
        if fromFile.season == nil, let parent = parentFolder, let season = seasonNumber(inFolder: parent),
           let episode = looseEpisodeNumber(base) {
            fromFile.season = season
            fromFile.episode = episode
            fromFile.title = ""
        }

        guard let parent = parentFolder else { return finalized(fromFile, fallback: base) }
        let parentIsSeason = seasonNumber(inFolder: parent) != nil
        let folderName = parentIsSeason ? (grandparentFolder ?? parent) : parent
        let fromFolder = parseSingle(folderName)

        if fromFile.isShow {
            // Keep the episode from the file; take the show name from the folder if the file has none.
            if fromFile.title.isEmpty {
                fromFile.title = fromFolder.title
                fromFile.year = fromFile.year ?? fromFolder.year
            }
            return finalized(merged(fromFile, techFrom: fromFolder), fallback: folderName)
        }

        // A file name with no year and no tech tokens is usually a short scene name; trust the folder.
        let fileLooksWeak = fromFile.year == nil && fromFile.resolution == nil
        let folderLooksStrong = fromFolder.year != nil || fromFolder.resolution != nil
        if fileLooksWeak && folderLooksStrong && !fromFolder.isShow {
            return finalized(merged(fromFolder, techFrom: fromFile), fallback: folderName)
        }
        return finalized(merged(fromFile, techFrom: fromFolder), fallback: base)
    }

    private static func finalized(_ p: ParsedName, fallback: String) -> ParsedName {
        var p = p
        if p.title.trimmingCharacters(in: .whitespaces).isEmpty {
            p.title = fallback.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        }
        return p
    }

    private static func merged(_ a: ParsedName, techFrom b: ParsedName) -> ParsedName {
        var a = a
        a.resolution = a.resolution ?? b.resolution
        a.source = a.source ?? b.source
        a.videoCodec = a.videoCodec ?? b.videoCodec
        a.audio = a.audio ?? b.audio
        a.hdr = a.hdr ?? b.hdr
        return a
    }

    // MARK: - One name

    static func parseSingle(_ raw: String) -> ParsedName {
        var name = raw
        // "[Group] Title" and "www.site.com - Title"
        name = name.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"(?i)^\s*www\.[a-z0-9-]+\.[a-z]{2,4}\s*-\s*"#, with: "", options: .regularExpression)

        var result = ParsedName(title: "")
        let tech = name.lowercased()
        result.resolution = firstMatch(#"(?<![a-z0-9])(480p|576p|720p|1080p|1080i|2160p|4320p|4k|uhd)(?![a-z0-9])"#, in: tech)
        result.source = sourceLabel(tech)
        result.videoCodec = videoCodecLabel(tech)
        result.audio = audioLabel(tech)
        result.hdr = hdrLabel(tech)

        // Episode markers: S01E02, 1x02, "Season 1 Episode 2".
        var titlePart = name
        let episodePatterns = [
            #"(?i)(?<![a-z0-9])s(\d{1,2})[ ._-]?e(\d{1,3})"#,
            #"(?i)(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![a-z0-9])"#,
            #"(?i)season[ ._-]?(\d{1,2})[ ._-]*episode[ ._-]?(\d{1,3})"#,
        ]
        for pattern in episodePatterns {
            if let m = regexMatch(pattern, in: name), m.groups.count >= 2,
               let s = Int(m.groups[0]), let e = Int(m.groups[1]) {
                result.season = s
                result.episode = e
                titlePart = String(name[name.startIndex..<m.range.lowerBound])
                break
            }
        }

        let tokens = tokenize(titlePart)
        var cut = tokens.count
        for (i, token) in tokens.enumerated() {
            let lower = token.lowercased()
            if hardStops.contains(lower) || (i > 0 && softStops.contains(lower)) {
                cut = i
                break
            }
        }
        var titleTokens = Array(tokens[..<cut])

        // The year is the last year-looking token, unless it is the only word we have.
        if let yearIndex = titleTokens.lastIndex(where: { isYear($0) }), yearIndex > 0 {
            result.year = Int(strippedParens(titleTokens[yearIndex]))
            titleTokens = Array(titleTokens[..<yearIndex])
        }

        var title = titleTokens
            .map(strippedParens)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–"))
        // "Film Extended Cut", "Film Unrated": edition notes are not part of the title.
        for pattern in [
            #"(?i)\s+(extended|unrated|uncut|theatrical|directors?|director's|final|special|limited|collectors?)\s+(cut|edition|version)$"#,
            #"(?i)\s+(extended|unrated|uncut|remastered|imax|repack|proper)$"#,
        ] {
            title = title.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        result.title = title
        return result
    }

    private static func tokenize(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "." || $0 == "_" || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "-" }
    }

    private static func strippedParens(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}"))
    }

    private static func isYear(_ token: String) -> Bool {
        let t = strippedParens(token)
        guard t.count == 4, let y = Int(t) else { return false }
        return y >= 1900 && y <= 2099
    }

    // MARK: - Folders and loose numbering

    static func seasonNumber(inFolder folder: String) -> Int? {
        if let m = regexMatch(#"(?i)^(?:season|sezon|sezonul|series|s)[ ._-]?(\d{1,2})$"#, in: folder.trimmingCharacters(in: .whitespaces)),
           let n = Int(m.groups[0]) {
            return n
        }
        return nil
    }

    private static func looseEpisodeNumber(_ base: String) -> Int? {
        if let m = regexMatch(#"(?i)(?:^|[ ._-])(?:e|ep|episode|episodul)[ ._-]?(\d{1,3})(?![0-9])"#, in: base), let n = Int(m.groups[0]) {
            return n
        }
        if let m = regexMatch(#"^(\d{1,3})(?:[ ._-]|$)"#, in: base), let n = Int(m.groups[0]), n < 200 {
            return n
        }
        return nil
    }

    // MARK: - Tech labels

    private static func sourceLabel(_ s: String) -> String? {
        if s.range(of: #"(?<![a-z])(bdremux|remux)(?![a-z])"#, options: .regularExpression) != nil { return "Remux" }
        if s.range(of: #"(?<![a-z])(blu-?ray|bdrip|brrip)(?![a-z])"#, options: .regularExpression) != nil { return "Blu-ray" }
        if s.range(of: #"(?<![a-z])web[ ._-]?dl(?![a-z])"#, options: .regularExpression) != nil { return "WEB-DL" }
        if s.range(of: #"(?<![a-z])webrip(?![a-z])"#, options: .regularExpression) != nil { return "WEBRip" }
        if s.range(of: #"(?<![a-z])hdtv(?![a-z])"#, options: .regularExpression) != nil { return "HDTV" }
        if s.range(of: #"(?<![a-z])dvdrip(?![a-z])"#, options: .regularExpression) != nil { return "DVD" }
        return nil
    }

    private static func videoCodecLabel(_ s: String) -> String? {
        if s.range(of: #"(?<![a-z0-9])(x265|h[ ._]?265|hevc)(?![a-z0-9])"#, options: .regularExpression) != nil { return "HEVC" }
        if s.range(of: #"(?<![a-z0-9])(x264|h[ ._]?264|avc)(?![a-z0-9])"#, options: .regularExpression) != nil { return "H.264" }
        if s.range(of: #"(?<![a-z0-9])av1(?![a-z0-9])"#, options: .regularExpression) != nil { return "AV1" }
        if s.range(of: #"(?<![a-z0-9])(xvid|divx)(?![a-z0-9])"#, options: .regularExpression) != nil { return "XviD" }
        return nil
    }

    private static func audioLabel(_ s: String) -> String? {
        let table: [(String, String)] = [
            (#"truehd"#, "Dolby TrueHD"),
            (#"dts[ ._-]?(hd|ma|x)"#, "DTS-HD"),
            (#"(ddp|dd\+|e-?ac-?3)"#, "Dolby Digital+"),
            (#"dts"#, "DTS"),
            (#"(ac-?3|dd)"#, "Dolby Digital"),
            (#"aac"#, "AAC"),
            (#"flac"#, "FLAC"),
        ]
        for (pattern, label) in table {
            let full = "(?<![a-z])" + pattern + #"(?:[ ._-]?([1257])[ ._]([01]))?(?![a-z])"#
            if let m = regexMatch(full, in: s) {
                let groups = m.groups.filter { !$0.isEmpty }
                // The channel layout is the last two captured digits, when present.
                if groups.count >= 2, let a = groups.dropLast().last, let b = groups.last,
                   a.count == 1, b.count == 1, Int(a) != nil, Int(b) != nil {
                    let atmos = s.contains("atmos") ? " Atmos" : ""
                    return "\(label) \(a).\(b)\(atmos)"
                }
                return s.contains("atmos") ? label + " Atmos" : label
            }
        }
        return nil
    }

    private static func hdrLabel(_ s: String) -> String? {
        let dv = s.range(of: #"(?<![a-z0-9])(dv|dovi|dolby[ ._]?vision)(?![a-z0-9])"#, options: .regularExpression) != nil
        let hdr10p = s.range(of: #"hdr10(\+|plus)"#, options: .regularExpression) != nil
        let hdr = s.range(of: #"(?<![a-z0-9])hdr(10)?(?![a-z0-9])"#, options: .regularExpression) != nil
        if dv { return "Dolby Vision" }
        if hdr10p { return "HDR10+" }
        if hdr { return "HDR" }
        return nil
    }

    // MARK: - Regex helpers

    struct Match {
        var range: Range<String.Index>
        var groups: [String]
    }

    static func regexMatch(_ pattern: String, in text: String) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: ns), let range = Range(m.range, in: text) else { return nil }
        var groups: [String] = []
        if m.numberOfRanges > 1 {
            for i in 1..<m.numberOfRanges {
                if let r = Range(m.range(at: i), in: text) { groups.append(String(text[r])) } else { groups.append("") }
            }
        }
        return Match(range: range, groups: groups)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        regexMatch(pattern, in: text)?.groups.first
    }

    /// Lowercased, accent-free, punctuation-free form used to compare titles.
    static func normalized(_ title: String) -> String {
        title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
