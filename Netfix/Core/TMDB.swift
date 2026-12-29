import Foundation

/// Minimal client for The Movie Database (posters, descriptions, cast) and OMDb (IMDb / Rotten Tomatoes scores).
struct TMDBSearchResult: Identifiable, Hashable {
    var id: Int
    var kind: MediaKind
    var name: String
    var year: Int?
    var overview: String?
    var posterPath: String?
    var popularity: Double
}

enum MetadataError: LocalizedError {
    case missingKey(String)
    case http(Int)
    case notFound

    var errorDescription: String? {
        switch self {
        case .missingKey(let which): return "Add your \(which) key in Settings."
        case .http(401): return "The API key was refused. Check it in Settings."
        case .http(let code): return "The server answered with error \(code)."
        case .notFound: return "Nothing found."
        }
    }
}

struct TMDBClient {
    var apiKey: String
    var language = "en-US"

    static func imageURL(_ path: String?, size: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }

    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> [String: Any] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw MetadataError.missingKey("TMDB") }
        var components = URLComponents(string: "https://api.themoviedb.org/3" + path)!
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "language", value: language))
        // Long keys are v4 "read access tokens" and go in a header; short ones are v3 keys.
        let isBearer = key.count > 60
        if !isBearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        if isBearer { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw code == 404 ? MetadataError.notFound : MetadataError.http(code) }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [TMDBSearchResult] {
        var params = ["query": query, "include_adult": "false"]
        if let year {
            params[kind == .movie ? "year" : "first_air_date_year"] = String(year)
        }
        let json = try await get(kind == .movie ? "/search/movie" : "/search/tv", params)
        let results = json["results"] as? [[String: Any]] ?? []
        return results.compactMap { r in
            guard let id = r["id"] as? Int else { return nil }
            let name = (r[kind == .movie ? "title" : "name"] as? String) ?? ""
            let date = (r[kind == .movie ? "release_date" : "first_air_date"] as? String) ?? ""
            return TMDBSearchResult(id: id, kind: kind, name: name, year: Int(date.prefix(4)),
                                    overview: r["overview"] as? String,
                                    posterPath: r["poster_path"] as? String,
                                    popularity: r["popularity"] as? Double ?? 0)
        }
    }

    /// Best match for a parsed name: same title and year first, then TMDB's own ranking.
    func bestMatch(title: String, year: Int?, kind: MediaKind) async throws -> TMDBSearchResult? {
        var results = try await search(title, year: year, kind: kind)
        if results.isEmpty, year != nil {
            results = try await search(title, year: nil, kind: kind)
        }
        guard !results.isEmpty else { return nil }
        let wanted = NameParser.normalized(title)
        func score(_ r: TMDBSearchResult, index: Int) -> Double {
            var s = Double(results.count - index)
            if NameParser.normalized(r.name) == wanted { s += 100 }
            if let year, let ry = r.year {
                if ry == year { s += 50 } else if abs(ry - year) == 1 { s += 20 }
            }
            return s
        }
        return results.enumerated().max { score($0.element, index: $0.offset) < score($1.element, index: $1.offset) }?.element
    }

    func movie(id: Int) async throws -> Title {
        let j = try await get("/movie/\(id)", ["append_to_response": "credits,release_dates"])
        var title = Title(id: "movie-\(id)", kind: .movie, tmdbID: id, name: j["title"] as? String ?? "")
        title.imdbID = j["imdb_id"] as? String
        title.year = Int((j["release_date"] as? String ?? "").prefix(4))
        title.overview = j["overview"] as? String
        title.tagline = (j["tagline"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        title.runtime = (j["runtime"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        title.genres = (j["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        title.posterPath = j["poster_path"] as? String
        title.backdropPath = j["backdrop_path"] as? String
        title.tmdbRating = (j["vote_average"] as? Double).flatMap { $0 > 0 ? $0 : nil }
        title.collection = (j["belongs_to_collection"] as? [String: Any])?["name"] as? String
        Self.fillCredits(&title, from: j["credits"] as? [String: Any])

        // US certificate (PG-13, R…), falling back to any country that has one.
        let countries = (j["release_dates"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        func certificate(_ country: [String: Any]) -> String? {
            (country["release_dates"] as? [[String: Any]] ?? [])
                .compactMap { $0["certification"] as? String }.first { !$0.isEmpty }
        }
        title.certification = countries.first { $0["iso_3166_1"] as? String == "US" }.flatMap(certificate)
        return title
    }

    func show(id: Int) async throws -> Title {
        let j = try await get("/tv/\(id)", ["append_to_response": "credits,external_ids,content_ratings"])
        var title = Title(id: "show-\(id)", kind: .show, tmdbID: id, name: j["name"] as? String ?? "")
        title.imdbID = (j["external_ids"] as? [String: Any])?["imdb_id"] as? String
        title.year = Int((j["first_air_date"] as? String ?? "").prefix(4))
        title.overview = j["overview"] as? String
        title.tagline = (j["tagline"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        title.runtime = (j["episode_run_time"] as? [Int])?.first
        title.genres = (j["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        title.posterPath = j["poster_path"] as? String
        title.backdropPath = j["backdrop_path"] as? String
        title.tmdbRating = (j["vote_average"] as? Double).flatMap { $0 > 0 ? $0 : nil }
        title.director = (j["created_by"] as? [[String: Any]])?.first?["name"] as? String
        Self.fillCredits(&title, from: j["credits"] as? [String: Any])
        let ratings = (j["content_ratings"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        title.certification = ratings.first { $0["iso_3166_1"] as? String == "US" }?["rating"] as? String
        return title
    }

    func season(showID: Int, season: Int) async throws -> [EpisodeMeta] {
        let j = try await get("/tv/\(showID)/season/\(season)")
        return (j["episodes"] as? [[String: Any]] ?? []).compactMap { e in
            guard let number = e["episode_number"] as? Int else { return nil }
            return EpisodeMeta(season: season, episode: number, name: e["name"] as? String,
                               overview: e["overview"] as? String, stillPath: e["still_path"] as? String,
                               runtime: e["runtime"] as? Int)
        }
    }

    private static func fillCredits(_ title: inout Title, from credits: [String: Any]?) {
        guard let credits else { return }
        title.cast = (credits["cast"] as? [[String: Any]] ?? []).prefix(14).compactMap { c in
            guard let name = c["name"] as? String else { return nil }
            return CastMember(name: name, character: c["character"] as? String, profilePath: c["profile_path"] as? String)
        }
        if title.director == nil {
            title.director = (credits["crew"] as? [[String: Any]] ?? [])
                .first { $0["job"] as? String == "Director" }?["name"] as? String
        }
    }
}

struct OMDbRatings {
    var imdbRating: String?
    var rottenTomatoes: String?
    var metascore: String?
}

struct OMDbClient {
    var apiKey: String

    func ratings(imdbID: String) async throws -> OMDbRatings {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw MetadataError.missingKey("OMDb") }
        var components = URLComponents(string: "https://www.omdbapi.com/")!
        components.queryItems = [URLQueryItem(name: "i", value: imdbID), URLQueryItem(name: "apikey", value: key)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MetadataError.http(code) }
        let j = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        func clean(_ value: Any?) -> String? {
            guard let s = value as? String, !s.isEmpty, s != "N/A" else { return nil }
            return s
        }
        let list = j["Ratings"] as? [[String: Any]] ?? []
        let tomatoes = list.first { $0["Source"] as? String == "Rotten Tomatoes" }?["Value"]
        return OMDbRatings(imdbRating: clean(j["imdbRating"]), rottenTomatoes: clean(tomatoes), metascore: clean(j["Metascore"]))
    }
}
