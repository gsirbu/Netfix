import Foundation

/// Walks a folder tree and returns the real movies and episodes in it:
/// no samples, trailers, extras, hidden or half-downloaded files.
enum Scanner {

    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "avi", "mov", "wmv", "ts", "m2ts", "mpg", "mpeg", "webm", "flv", "divx", "ogm",
    ]
    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    private static let skippedFolders: Set<String> = [
        "system volume information", "$recycle.bin", "@eadir", "#recycle", "lost+found", "recycler",
        "sample", "samples", "extras", "extra", "featurettes", "trailers", "behind the scenes",
        "deleted scenes", "interviews", "bonus", "screens", "screenshots", "proof",
    ]
    private static let subtitleFolders: Set<String> = ["subs", "sub", "subtitles", "subtitle", "subtitrari"]

    private static let maxDepth = 8
    /// Anything smaller than this is never a film.
    private static let tinyFile: Int64 = 20 * 1024 * 1024
    private static let smallFile: Int64 = 300 * 1024 * 1024

    struct Candidate {
        var url: URL
        var size: Int64
        var modified: Date
        var created: Date
    }

    static func scan(source: Source, root: URL, isCancelled: () -> Bool = { false }) -> [MediaFile] {
        var result: [MediaFile] = []
        walk(directory: root, depth: 0, root: root, source: source, into: &result, isCancelled: isCancelled)
        return result
    }

    private static func walk(directory: URL, depth: Int, root: URL, source: Source,
                             into result: inout [MediaFile], isCancelled: () -> Bool) {
        if isCancelled() || depth > maxDepth { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }

        var videos: [Candidate] = []
        var subtitles: [URL] = []
        var folders: [URL] = []

        for url in entries {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name.hasPrefix("~") { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                folders.append(url)
                continue
            }
            let ext = url.pathExtension.lowercased()
            if videoExtensions.contains(ext) {
                let size = Int64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate ?? Date()
                videos.append(Candidate(url: url, size: size, modified: modified,
                                        created: values?.creationDate ?? modified))
            } else if subtitleExtensions.contains(ext) {
                subtitles.append(url)
            }
        }

        // Subtitles kept in a "Subs" folder next to the film.
        for folder in folders where subtitleFolders.contains(folder.lastPathComponent.lowercased()) {
            if let inner = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles]) {
                subtitles += inner.filter { subtitleExtensions.contains($0.pathExtension.lowercased()) }
            }
        }

        let kept = filterSamples(videos)
        for video in kept {
            result.append(makeFile(video, siblings: kept.count, subtitles: subtitles, root: root, source: source))
        }

        for folder in folders {
            let lower = folder.lastPathComponent.lowercased()
            if skippedFolders.contains(lower) || subtitleFolders.contains(lower) { continue }
            walk(directory: folder, depth: depth + 1, root: root, source: source, into: &result, isCancelled: isCancelled)
        }
    }

    // MARK: - Samples

    /// Drops samples, trailers and extras from the videos of one folder.
    static func filterSamples(_ videos: [Candidate]) -> [Candidate] {
        let largest = videos.map(\.size).max() ?? 0
        return videos.filter { video in
            let name = video.url.deletingPathExtension().lastPathComponent.lowercased()
            if video.size < tinyFile { return false }

            let hasBiggerSibling = largest >= video.size * 5
            let saysSample = name.range(of: #"(^|[^a-z])sample([^a-z]|$)"#, options: .regularExpression) != nil
            if saysSample && (video.size < smallFile || hasBiggerSibling) { return false }

            let saysExtra = name.range(of: #"(^|[^a-z])(trailer|teaser|featurette|behind[ ._-]the[ ._-]scenes|deleted[ ._-]scenes?|extras?)([^a-z]|$)"#,
                                       options: .regularExpression) != nil
            if saysExtra && (video.size < smallFile || hasBiggerSibling) { return false }

            // An unnamed sample: far smaller than the film beside it, and not an episode.
            let isEpisode = NameParser.parseSingle(name).isShow
            if !isEpisode && video.size < 150 * 1024 * 1024 && largest >= video.size * 10 { return false }
            return true
        }
    }

    // MARK: - Building a record

    private static func makeFile(_ video: Candidate, siblings: Int, subtitles: [URL], root: URL, source: Source) -> MediaFile {
        let fileName = video.url.lastPathComponent
        let parent = video.url.deletingLastPathComponent()
        let isAtRoot = parent.standardizedFileURL.path == root.standardizedFileURL.path
        let grandparent = parent.deletingLastPathComponent()
        let grandIsRoot = grandparent.standardizedFileURL.path == root.standardizedFileURL.path

        let parsed = NameParser.parse(
            fileName: fileName,
            parentFolder: isAtRoot ? nil : parent.lastPathComponent,
            grandparentFolder: (isAtRoot || grandIsRoot) ? nil : grandparent.lastPathComponent)

        let base = video.url.deletingPathExtension().lastPathComponent.lowercased()
        let matching = subtitles.filter { sub in
            let subBase = sub.deletingPathExtension().lastPathComponent.lowercased()
            return subBase.hasPrefix(base) || siblings == 1
        }
        let sidecars = matching.map { sub -> SubtitleFile in
            SubtitleFile(path: relativePath(of: sub, to: root),
                         language: subtitleLanguage(fileName: sub.lastPathComponent, videoBase: base))
        }

        return MediaFile(
            key: MediaFile.makeKey(fileName: fileName, size: video.size),
            sourceID: source.id,
            relativePath: relativePath(of: video.url, to: root),
            fileName: fileName,
            size: video.size,
            modified: video.modified,
            added: video.created,
            parsed: parsed,
            sidecarSubs: sidecars.sorted { $0.path < $1.path })
    }

    static func relativePath(of url: URL, to root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath) else { return path }
        return String(path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static let languageWords: [(String, String)] = [
        ("romanian", "ro"), ("romana", "ro"), ("română", "ro"), ("rum", "ro"), ("ron", "ro"), ("ro", "ro"),
        ("english", "en"), ("eng", "en"), ("en", "en"),
        ("french", "fr"), ("fre", "fr"), ("fra", "fr"), ("fr", "fr"),
        ("german", "de"), ("ger", "de"), ("deu", "de"), ("de", "de"),
        ("spanish", "es"), ("spa", "es"), ("es", "es"),
        ("italian", "it"), ("ita", "it"), ("it", "it"),
        ("hungarian", "hu"), ("hun", "hu"), ("hu", "hu"),
    ]

    /// Reads the language out of names like "Film.ro.srt" or "3_Romanian.srt".
    static func subtitleLanguage(fileName: String, videoBase: String) -> String? {
        var base = (fileName as NSString).deletingPathExtension.lowercased()
        if base.hasPrefix(videoBase) { base = String(base.dropFirst(videoBase.count)) }
        let tokens = base.split(whereSeparator: { !$0.isLetter }).map(String.init)
        for token in tokens.reversed() {
            if let hit = languageWords.first(where: { $0.0 == token }) { return hit.1 }
        }
        return nil
    }
}
