import Foundation
import CryptoKit

struct SubtitleCandidate: Identifiable, Hashable {
    var id: Int { fileID }
    var fileID: Int
    var language: String
    var release: String
    var downloads: Int
    var hashMatch: Bool
    var hearingImpaired: Bool
    var machineTranslated: Bool
    var score: Double = 0
}

enum SubtitleError: LocalizedError {
    case missingKey
    case http(Int, String?)
    case quota(String?)
    case nothingFound

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Add your OpenSubtitles API key in Settings."
        case .http(401, _), .http(403, _): return "OpenSubtitles refused the API key or the login."
        case .http(let code, let message): return message ?? "OpenSubtitles answered with error \(code)."
        case .quota(let message): return message ?? "Today's OpenSubtitles download limit is used up."
        case .nothingFound: return "No subtitles found."
        }
    }
}

/// Client for the OpenSubtitles.com REST API.
actor OpenSubtitles {
    static let shared = OpenSubtitles()

    private let base = "https://api.opensubtitles.com/api/v1"
    private let userAgent = "Netfix v1.0"
    private var token: String?
    private var tokenUser: String?

    private func request(_ path: String, query: [String: String] = [:], body: [String: Any]? = nil, key: String) -> URLRequest {
        var components = URLComponents(string: base + path)!
        if !query.isEmpty {
            // The API wants parameters in alphabetical order, lowercased.
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 25
        request.setValue(key, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = json["message"] as? String
        if code == 406 || code == 429 { throw SubtitleError.quota(message) }
        guard (200..<300).contains(code) else { throw SubtitleError.http(code, message) }
        return json
    }

    /// Logs in when a user name is set; downloads then count against that account's larger allowance.
    private func loginIfNeeded(key: String, user: String, password: String) async {
        guard !user.isEmpty, !password.isEmpty else { return }
        if token != nil && tokenUser == user { return }
        token = nil
        let req = request("/login", body: ["username": user, "password": password], key: key)
        if let json = try? await send(req), let newToken = json["token"] as? String {
            token = newToken
            tokenUser = user
        }
    }

    struct Query {
        var imdbID: String?
        var parentImdbID: String?
        var title: String
        var year: Int?
        var season: Int?
        var episode: Int?
        var movieHash: String?
        var fileName: String
        var languages: [String]
    }

    func search(_ q: Query, key: String) async throws -> [SubtitleCandidate] {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw SubtitleError.missingKey }

        var params: [String: String] = ["languages": q.languages.sorted().joined(separator: ",")]
        func digits(_ imdb: String) -> String { String(Int(imdb.replacingOccurrences(of: "tt", with: "")) ?? 0) }
        if let season = q.season, let episode = q.episode {
            params["season_number"] = String(season)
            params["episode_number"] = String(episode)
            if let parent = q.parentImdbID { params["parent_imdb_id"] = digits(parent) } else { params["query"] = q.title.lowercased() }
        } else if let imdb = q.imdbID {
            params["imdb_id"] = digits(imdb)
        } else {
            params["query"] = q.title.lowercased()
            if let year = q.year { params["year"] = String(year) }
        }
        if let hash = q.movieHash { params["moviehash"] = hash }

        let json = try await send(request("/subtitles", query: params, key: key))
        let wantedTokens = Self.releaseTokens(q.fileName)
        var results: [SubtitleCandidate] = (json["data"] as? [[String: Any]] ?? []).compactMap { item in
            guard let a = item["attributes"] as? [String: Any],
                  let files = a["files"] as? [[String: Any]],
                  let fileID = files.first?["file_id"] as? Int else { return nil }
            let machine = (a["machine_translated"] as? Bool ?? false) || (a["ai_translated"] as? Bool ?? false)
            return SubtitleCandidate(
                fileID: fileID,
                language: Format.languageCode(a["language"] as? String) ?? "",
                release: (a["release"] as? String) ?? (files.first?["file_name"] as? String) ?? "",
                downloads: a["download_count"] as? Int ?? 0,
                hashMatch: a["moviehash_match"] as? Bool ?? false,
                hearingImpaired: a["hearing_impaired"] as? Bool ?? false,
                machineTranslated: machine)
        }

        // Rank: exact file match, then how closely the release name matches ours, then popularity.
        for i in results.indices {
            var score = 0.0
            if results[i].hashMatch { score += 1000 }
            let tokens = Self.releaseTokens(results[i].release)
            let overlap = Double(tokens.intersection(wantedTokens).count) / Double(max(wantedTokens.count, 1))
            score += overlap * 300
            score += min(log10(Double(max(results[i].downloads, 1))) * 20, 120)
            if results[i].machineTranslated { score -= 400 }
            if results[i].hearingImpaired { score -= 15 }
            if let position = q.languages.firstIndex(of: results[i].language) { score -= Double(position) * 0.5 }
            results[i].score = score
        }
        return results.sorted { $0.score > $1.score }
    }

    /// Returns the subtitle text of a search result.
    func download(_ candidate: SubtitleCandidate, key: String, user: String, password: String) async throws -> Data {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw SubtitleError.missingKey }
        await loginIfNeeded(key: key, user: user, password: password)
        let json = try await send(request("/download", body: ["file_id": candidate.fileID, "sub_format": "srt"], key: key))
        guard let link = json["link"] as? String, let url = URL(string: link) else {
            throw SubtitleError.quota(json["message"] as? String)
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw SubtitleError.nothingFound }
        return data
    }

    private static func releaseTokens(_ name: String) -> Set<String> {
        Set(name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 })
    }

    /// The OpenSubtitles file hash: size plus the 64-bit sums of the first and last 64 KB.
    static func movieHash(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let chunk = 65536
        guard let size = try? handle.seekToEnd(), size >= UInt64(chunk) else { return nil }
        var hash = size
        func add(_ data: Data) {
            data.withUnsafeBytes { raw in
                let words = raw.bindMemory(to: UInt64.self)
                for word in words { hash = hash &+ UInt64(littleEndian: word) }
            }
        }
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: chunk), head.count == chunk else { return nil }
        add(head)
        try? handle.seek(toOffset: size - UInt64(chunk))
        guard let tail = try? handle.read(upToCount: chunk), tail.count == chunk else { return nil }
        add(tail)
        return String(format: "%016llx", hash)
    }
}

// MARK: - Encoding repair

/// Old subtitles are often saved in Windows encodings, which turns ș and ț into garbage.
/// This converts them to clean UTF-8 before the player reads them.
enum SubtitleRepair {

    static func decode(_ data: Data, languageHint: String?) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8).map(fixRomanian)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).map(fixRomanian)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return fixRomanian(utf8)
        }

        let hint = Format.languageCode(languageHint)
        let encoding: String.Encoding
        switch hint {
        case "ro", "hu", "pl", "cs", "sk", "hr", "sl": encoding = .windowsCP1250
        case "ru", "bg", "uk", "sr": encoding = .windowsCP1251
        case "el": encoding = .windowsCP1253
        case "tr": encoding = .windowsCP1254
        case .none:
            // No hint: Central European if that reading produces Romanian letters, Western otherwise.
            if let text = String(data: data, encoding: .windowsCP1250),
               text.filter({ "şţăŞŢĂ".contains($0) }).count >= 3 {
                encoding = .windowsCP1250
            } else {
                encoding = .windowsCP1252
            }
        default: encoding = .windowsCP1252
        }
        let text = String(data: data, encoding: encoding) ?? String(data: data, encoding: .isoLatin1)
        return text.map(fixRomanian)
    }

    /// Cedilla letters to the correct comma-below ones, plus the classic "ºi" / "þi" mix-up.
    static func fixRomanian(_ text: String) -> String {
        var s = text
        let hasProper = s.contains("ș") || s.contains("ț") || s.contains("ş") || s.contains("ţ")
        let broken = s.filter { $0 == "º" || $0 == "þ" }.count
        if !hasProper && broken >= 3 {
            for (wrong, right) in [("º", "ș"), ("þ", "ț"), ("ª", "Ș"), ("Þ", "Ț"), ("ã", "ă"), ("Ã", "Ă")] {
                s = s.replacingOccurrences(of: wrong, with: right)
            }
        }
        for (wrong, right) in [("ş", "ș"), ("ţ", "ț"), ("Ş", "Ș"), ("Ţ", "Ț")] {
            s = s.replacingOccurrences(of: wrong, with: right)
        }
        return s
    }

    /// A UTF-8 copy of a text subtitle that mpv can show correctly; the original file is left alone.
    static func playableCopy(of url: URL, languageHint: String?) -> URL {
        let ext = url.pathExtension.lowercased()
        guard ["srt", "ass", "ssa", "vtt", "sub"].contains(ext),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return url }
        // VobSub ".sub" files are binary; leave them as they are.
        if ext == "sub" && data.prefix(4096).contains(0) { return url }
        guard let text = decode(data, languageHint: languageHint) else { return url }
        let repaired = Data(text.utf8)
        if repaired == data { return url }

        let dir = AppSettings.cacheDirectory.appendingPathComponent("subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: data).prefix(10).map { String(format: "%02x", $0) }.joined()
        let copy = dir.appendingPathComponent("\(digest).\(ext)")
        if !FileManager.default.fileExists(atPath: copy.path) {
            try? repaired.write(to: copy, options: .atomic)
        }
        return copy
    }
}
