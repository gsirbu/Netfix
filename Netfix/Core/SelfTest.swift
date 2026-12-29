import Foundation

/// Checks of the name parser, the sample filter and the subtitle repair, run with `Netfix --selftest`.
enum SelfTest {
    private static var failures = 0
    private static var checks = 0

    private static func expect<T: Equatable>(_ actual: T, _ expected: T, _ what: String) {
        checks += 1
        if actual != expected {
            failures += 1
            print("FAIL \(what): got \(actual), expected \(expected)")
        }
    }

    static func run() {
        parser()
        samples()
        subtitles()
        shares()
        watch()
        tracks()
        print(failures == 0 ? "All \(checks) checks passed" : "\(failures) of \(checks) checks FAILED")
    }

    private static func parser() {
        struct Case {
            var file: String
            var folder: String?
            var grand: String? = nil
            var title: String
            var year: Int?
            var season: Int? = nil
            var episode: Int? = nil
        }
        let cases: [Case] = [
            Case(file: "Digger 2026 2160p WEB-DL DDP5 1 HDR H 265-MtD.mkv", folder: "Digger 2026 2160p WEB-DL DDP5 1 HDR H 265-MtD", title: "Digger", year: 2026),
            Case(file: "The Hunger Games Sunrise on the Reaping 2026 2160p AMZN WEB-DL DDP5 1 HDR H 265-BYNDR.mkv", folder: nil, title: "The Hunger Games Sunrise on the Reaping", year: 2026),
            Case(file: "The.Matrix.1999.1080p.BluRay.x264-GROUP.mkv", folder: nil, title: "The Matrix", year: 1999),
            Case(file: "Blade.Runner.2049.2017.2160p.UHD.BluRay.x265.mkv", folder: nil, title: "Blade Runner 2049", year: 2017),
            Case(file: "2001.A.Space.Odyssey.1968.1080p.mkv", folder: nil, title: "2001 A Space Odyssey", year: 1968),
            Case(file: "1917.2019.1080p.BluRay.mkv", folder: nil, title: "1917", year: 2019),
            Case(file: "2012.1080p.BluRay.mkv", folder: nil, title: "2012", year: nil),
            Case(file: "Inception (2010) [1080p].mp4", folder: nil, title: "Inception", year: 2010),
            Case(file: "abc-inception.mkv", folder: "Inception.2010.1080p.BluRay.x264-ABC", title: "Inception", year: 2010),
            Case(file: "Breaking.Bad.S02E05.720p.BluRay.x264.mkv", folder: "Season 2", grand: "Breaking Bad", title: "Breaking Bad", year: nil, season: 2, episode: 5),
            Case(file: "S01E03.mkv", folder: "Season 1", grand: "Severance (2022)", title: "Severance", year: 2022, season: 1, episode: 3),
            Case(file: "The Office 3x07 Branch Closing.avi", folder: nil, title: "The Office", year: nil, season: 3, episode: 7),
            Case(file: "05 - Pilot.mkv", folder: "Season 1", grand: "Lost", title: "Lost", year: nil, season: 1, episode: 5),
            Case(file: "Movie.Title.Extended.Cut.2015.720p.mkv", folder: nil, title: "Movie Title", year: 2015),
            Case(file: "Movie.Title.2015.Extended.1080p.mkv", folder: nil, title: "Movie Title", year: 2015),
            Case(file: "A.Complete.Unknown.2024.1080p.WEB.mkv", folder: nil, title: "A Complete Unknown", year: 2024),
            Case(file: "The.Darjeeling.Limited.2007.720p.mkv", folder: nil, title: "The Darjeeling Limited", year: 2007),
            Case(file: "Dune.Part.Two.2024.IMAX.2160p.WEB-DL.DV.HDR.mkv", folder: nil, title: "Dune Part Two", year: 2024),
            Case(file: "Stranger Things S04E09 Chapter Nine 2160p NF WEB-DL.mkv", folder: nil, title: "Stranger Things", year: nil, season: 4, episode: 9),
            Case(file: "[YTS] Parasite.2019.1080p.WEBRip.mp4", folder: nil, title: "Parasite", year: 2019),
        ]
        for c in cases {
            let p = NameParser.parse(fileName: c.file, parentFolder: c.folder, grandparentFolder: c.grand)
            expect(p.title, c.title, "title of \(c.file)")
            expect(p.year, c.year, "year of \(c.file)")
            expect(p.season, c.season, "season of \(c.file)")
            expect(p.episode, c.episode, "episode of \(c.file)")
        }

        let tech = NameParser.parseSingle("Digger 2026 2160p WEB-DL DDP5 1 HDR H 265-MtD")
        expect(tech.resolution, "2160p", "resolution")
        expect(tech.videoCodec, "HEVC", "codec")
        expect(tech.hdr, "HDR", "hdr")
        expect(tech.audio, "Dolby Digital+ 5.1", "audio")
        expect(tech.source, "WEB-DL", "source")
        let tech2 = NameParser.parseSingle("Film.2020.1080p.BluRay.DTS-HD.MA.7.1.x264")
        expect(tech2.audio?.hasPrefix("DTS-HD"), true, "dts-hd audio")
        expect(tech2.videoCodec, "H.264", "codec 2")
    }

    private static func samples() {
        func candidate(_ name: String, mb: Int64) -> Scanner.Candidate {
            Scanner.Candidate(url: URL(fileURLWithPath: "/x/" + name), size: mb * 1024 * 1024, modified: Date(), created: Date())
        }
        func kept(_ list: [Scanner.Candidate]) -> [String] {
            Scanner.filterSamples(list).map { $0.url.lastPathComponent }.sorted()
        }
        expect(kept([candidate("Film.2020.1080p.mkv", mb: 8000), candidate("sample.mkv", mb: 60)]),
               ["Film.2020.1080p.mkv"], "plain sample")
        expect(kept([candidate("Film.2020.1080p.mkv", mb: 8000), candidate("film.2020.1080p-sample.mkv", mb: 120)]),
               ["Film.2020.1080p.mkv"], "suffixed sample")
        expect(kept([candidate("Film.2020.1080p.mkv", mb: 8000), candidate("abc-film-s.mkv", mb: 45)]),
               ["Film.2020.1080p.mkv"], "unnamed small sibling")
        expect(kept([candidate("Film.2020.1080p.mkv", mb: 8000), candidate("Film.2020.Trailer.mp4", mb: 80)]),
               ["Film.2020.1080p.mkv"], "trailer")
        expect(kept([candidate("Show.S01E01.mkv", mb: 900), candidate("Show.S01E02.mkv", mb: 60)]),
               ["Show.S01E01.mkv", "Show.S01E02.mkv"], "short episode kept")
        expect(kept([candidate("The.Sample.2019.1080p.mkv", mb: 4000)]),
               ["The.Sample.2019.1080p.mkv"], "film whose title has the word sample")
        expect(kept([candidate("tiny.mkv", mb: 5)]), [], "tiny file")
        expect(Scanner.subtitleLanguage(fileName: "Film.2020.ro.srt", videoBase: "film.2020"), "ro", "sub language suffix")
        expect(Scanner.subtitleLanguage(fileName: "3_Romanian.srt", videoBase: "film.2020"), "ro", "sub language word")
        expect(Scanner.subtitleLanguage(fileName: "Film.2020.srt", videoBase: "film.2020"), nil, "sub without language")
    }

    private static func subtitles() {
        // "și țară" saved as Windows-1250: ş = 0xBA, ţ = 0xFE, ă = 0xE3.
        let cp1250 = Data([0xBA, 0x69, 0x20, 0xFE, 0x61, 0x72, 0xE3, 0x20, 0xBA, 0x69, 0x20, 0xFE, 0x69, 0x65])
        expect(SubtitleRepair.decode(cp1250, languageHint: "ro"), "și țară și ție", "cp1250 with hint")
        expect(SubtitleRepair.decode(cp1250, languageHint: nil), "și țară și ție", "cp1250 without hint")
        expect(SubtitleRepair.fixRomanian("ºi þarã ºi þie, ºtiu"), "și țară și ție, știu", "mojibake")
        expect(SubtitleRepair.fixRomanian("şi ţară"), "și țară", "cedilla")
        expect(SubtitleRepair.fixRomanian("São Paulo"), "São Paulo", "portuguese untouched")
        let western = Data([0x63, 0x61, 0x66, 0xE9])
        expect(SubtitleRepair.decode(western, languageHint: "fr"), "café", "cp1252")
    }

    private static func shares() {
        let listing = """
        Share                                           Type    Comments
        -------------------------------
        IPC$                                            Pipe    IPC Service (samba server)
        Volume_A1                                       Disk
        My Movies                                       Disk    USB disk
        ADMIN$                                          Disk

        4 shares listed
        """
        expect(NetworkDiscovery.parseShareListing(listing), ["Volume_A1", "My Movies"], "share listing")
        expect(NetworkDiscovery.canonical("smb://GUEST:@192.168.0.1/Volume_A1"), "smb://192.168.0.1/Volume_A1", "canonical url")
        let parts = SourcePicker.split(address: "smb://192.168.0.1/Volume_A1/Filme")
        expect(parts?.share, "smb://192.168.0.1/Volume_A1", "split share")
        expect(parts?.subpath, "Filme", "split subpath")
    }

    private static func watch() {
        let old = Date(timeIntervalSince1970: 1000), new = Date(timeIntervalSince1970: 2000)
        var local = ["a": WatchEntry(position: 10, duration: 100, watched: false, updatedAt: new),
                     "b": WatchEntry(position: 10, duration: 100, watched: false, updatedAt: old)]
        let incoming = ["a": WatchEntry(position: 50, duration: 100, watched: false, updatedAt: old),
                        "b": WatchEntry(position: 0, duration: 100, watched: true, updatedAt: new),
                        "c": WatchEntry(position: 5, duration: 100, watched: false, updatedAt: old)]
        let changed = WatchSync.merge(incoming, into: &local)
        expect(changed, true, "merge reports change")
        expect(local["a"]?.position, 10, "newer local entry kept")
        expect(local["b"]?.watched, true, "newer remote entry taken")
        expect(local["c"]?.position, 5, "new remote entry added")
        expect(Library.isFinished(position: 95, duration: 100), true, "finished at 95%")
        expect(Library.isFinished(position: 50, duration: 100), false, "not finished at 50%")
    }

    private static func tracks() {
        struct Sub { var language: String?; var file = false; var forced = false }
        func pick(_ subs: [Sub], _ preferred: [String]) -> Int? {
            let chosen = SubtitlePicker.pick(Array(subs.enumerated()), preferred: preferred,
                                             language: { $0.element.language }, isFile: { $0.element.file },
                                             isForced: { $0.element.forced })
            return chosen?.offset
        }
        let inside = [Sub(language: "ger"), Sub(language: "eng", forced: true), Sub(language: "eng"), Sub(language: "rum")]
        expect(pick(inside, ["en", "ro"]), 2, "English track, not the forced one")
        expect(pick(inside, ["ro", "en"]), 3, "Romanian when it is wanted first")
        expect(pick(inside + [Sub(language: "en", file: true)], ["en"]), 4, "a file beats a track in the same language")
        expect(pick([Sub(language: "ger"), Sub(language: nil, file: true)], ["en", "ro"]), 1, "unnamed file when first choice is missing")
        expect(pick([Sub(language: "ger"), Sub(language: "rum")], ["en", "ro"]), 1, "second choice")
        expect(pick([Sub(language: "ger")], ["en", "ro"]), nil, "nothing suitable")

        expect(Updater.isNewer("1.1", than: "1.0"), true, "1.1 is newer than 1.0")
        expect(Updater.isNewer("1.10", than: "1.9"), true, "1.10 is newer than 1.9")
        expect(Updater.isNewer("1.2", than: "1.2.0"), false, "1.2 equals 1.2.0")
        expect(Updater.isNewer("1.0", than: "1.1"), false, "older is not newer")
        expect(Format.bitrate(bytesPerSecond: 2_500_000), "20 Mbps", "bitrate above 10")
        expect(Format.bitrate(bytesPerSecond: 400_000), "3.2 Mbps", "bitrate below 10")
    }
}
