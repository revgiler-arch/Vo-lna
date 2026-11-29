import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/** YouTube Music (как сайт music.youtube.com): поиск, страницы исполнителей, радио. Без аккаунта. */
enum Music {
    static let host = "https://music.youtube.com/youtubei/v1/"
    static let clientVersion = "1.20260707.12.00"
    static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"

    // фильтры поиска — как у NewPipeExtractor
    static let songsParams = "Eg-KAQwIARAAGAAgACgAMABqChAEEAUQAxAKEAk%3D"
    static let videosParams = "Eg-KAQwIABABGAAgACgAMABqChAEEAUQAxAKEAk%3D"
    static let artistsParams = "Eg-KAQwIABAAGAAgASgAMABqChAEEAUQAxAKEAk%3D"

    static func post(_ endpoint: String, _ body: JSON) async throws -> JSON {
        var b = body
        b["context"] = ["client": [
            "clientName": "WEB_REMIX", "clientVersion": clientVersion, "hl": Net.hl, "gl": Net.gl,
        ]]
        return try await Net.postJSON(host + endpoint + "?prettyPrint=false", body: b, headers: [
            "User-Agent": ua,
            "Origin": "https://music.youtube.com",
            "Referer": "https://music.youtube.com/",
            "X-YouTube-Client-Name": "67",
            "X-YouTube-Client-Version": clientVersion,
        ])
    }

    // ---------- поиск ----------

    static func searchSongs(_ q: String) async throws -> [Track] {
        try await search(q, songsParams)
    }

    static func searchVideos(_ q: String) async throws -> [Track] {
        try await search(q, videosParams)
    }

    private static func search(_ q: String, _ params: String) async throws -> [Track] {
        let j = try await post("search", ["query": q, "params": params])
        var out: [Track] = []
        walk(j) { k, o in
            if k == "musicResponsiveListItemRenderer", let t = listItem(o) { out.append(t) }
        }
        return unique(out)
    }

    /** Исполнители по запросу и примерное число подписчиков. */
    static func searchArtists(_ q: String) async throws -> [(ArtistRef, Int)] {
        let j = try await post("search", ["query": q, "params": artistsParams])
        var out: [(ArtistRef, Int)] = []
        walk(j) { k, o in
            guard k == "musicResponsiveListItemRenderer" else { return }
            let id = o.obj("navigationEndpoint")?.obj("browseEndpoint")?.str("browseId") ?? ""
            guard id.hasPrefix("UC") else { return }
            let cols = columns(o)
            let name = cols.first ?? ""
            guard !name.isEmpty else { return }
            out.append((ArtistRef(name: name, id: id), subscribers(cols.dropFirst().joined(separator: " "))))
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.0.id).inserted }
    }

    // ---------- исполнитель ----------

    /** Страница исполнителя: песни, клипы и «Похожие исполнители» (узнаём по типу ссылки — не зависит от языка). */
    static func artistPage(_ id: String) async throws -> ArtistPage {
        let j = try await post("browse", ["browseId": id])
        var name = ""
        if let h = j.obj("header") { name = text(findFirst(h, "title")) }
        var songs: [Track] = []
        var videos: [Track] = []
        var similar: [ArtistRef] = []
        // секции идут массивом — порядок песен сохраняется
        walk(j) { k, o in
            if k == "musicResponsiveListItemRenderer", var t = listItem(o) {
                if t.artist.isEmpty { t.artist = name }
                songs.append(t)
            } else if k == "musicTwoRowItemRenderer" {
                let nav = o.obj("navigationEndpoint")
                if let vid = nav?.obj("watchEndpoint")?.str("videoId"), !vid.isEmpty {
                    videos.append(Track(id: vid, title: text(o.obj("title")),
                                        artist: name.isEmpty ? (o.obj("subtitle")?.arr("runs").first?.str("text") ?? "") : name,
                                        thumb: lastThumb(o.obj("thumbnailRenderer")), duration: 0))
                } else if let b = nav?.obj("browseEndpoint"), let bid = b.str("browseId"),
                          bid.hasPrefix("UC"), bid != id, jsonString(b).contains("MUSIC_PAGE_TYPE_ARTIST") {
                    let n = text(o.obj("title"))
                    if !n.isEmpty { similar.append(ArtistRef(name: n, id: bid)) }
                }
            }
        }
        var seen = Set<String>()
        return ArtistPage(ref: ArtistRef(name: name, id: id),
                          songs: unique(songs + videos),
                          similar: similar.filter { seen.insert($0.id).inserted })
    }

    // ---------- радио ----------

    /** «Радио» YouTube Music по треку. */
    static func radio(_ id: String) async throws -> [Track] {
        let j = try await post("next", [
            "videoId": id, "playlistId": "RDAMVM\(id)", "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true, "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ])
        var out: [Track] = []
        walk(j) { k, o in
            guard k == "playlistPanelVideoRenderer", let vid = o.str("videoId") else { return }
            let byline = text(o.obj("longBylineText") ?? o.obj("shortBylineText"))
            out.append(Track(
                id: vid,
                title: text(o.obj("title")),
                artist: byline.components(separatedBy: " • ").first ?? byline,
                thumb: lastThumb(o.obj("thumbnail")),
                duration: parseDuration(text(o.obj("lengthText"))) ?? 0))
        }
        return unique(out).filter { $0.id != id }
    }

    // ---------- разбор ----------

    static func columns(_ o: JSON) -> [String] {
        o.arr("flexColumns").map { text($0.obj("musicResponsiveListItemFlexColumnRenderer")?.obj("text")) }
    }

    private static let typeWords: Set<String> = [
        "песня", "song", "видео", "video", "сингл", "single", "альбом", "album", "ep", "клип", "трек",
    ]

    /** Строка поиска/страницы: «Название» + «Исполнитель • Альбом • 3:45». */
    static func listItem(_ o: JSON) -> Track? {
        var vid = o.obj("playlistItemData")?.str("videoId")
        if vid == nil {
            walk(o) { k, x in if k == "watchEndpoint", vid == nil { vid = x.str("videoId") } }
        }
        guard let id = vid, !id.isEmpty else { return nil }
        let cols = columns(o)
        let title = cols.first ?? ""
        guard !title.isEmpty else { return nil }

        // исполнители — ссылки на страницы исполнителей во второй колонке
        let runs = o.arr("flexColumns").dropFirst().first?
            .obj("musicResponsiveListItemFlexColumnRenderer")?.obj("text")?.arr("runs") ?? []
        let artistRuns = runs.filter { jsonString($0).contains("MUSIC_PAGE_TYPE_ARTIST") }.compactMap { $0.str("text") }
        let segments = cols.dropFirst().joined(separator: " • ")
            .components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let artist = !artistRuns.isEmpty ? artistRuns.joined(separator: ", ")
            : (segments.first { !typeWords.contains($0.lowercased()) && parseDuration($0) == nil } ?? "")

        var duration = segments.compactMap(parseDuration).last ?? 0
        if duration == 0 {
            for c in o.arr("fixedColumns") {
                if let d = parseDuration(text(c.obj("musicResponsiveListItemFixedColumnRenderer")?.obj("text"))) { duration = d }
            }
        }
        return Track(id: id, title: title, artist: artist, thumb: lastThumb(o.obj("thumbnail")), duration: duration)
    }

    static func subscribers(_ s: String) -> Int {
        let l = s.lowercased().replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "\u{a0}", with: " ")
        guard let re = try? NSRegularExpression(pattern: "([0-9]+(?:\\.[0-9]+)?)\\s*(тыс|млн|млрд|k|m|b)?") else { return 0 }
        var best = 0
        for m in re.matches(in: l, range: NSRange(l.startIndex..., in: l)) {
            guard let r = Range(m.range(at: 1), in: l), let n = Double(l[r]) else { continue }
            var mult = 1.0
            if let r2 = Range(m.range(at: 2), in: l) {
                switch l[r2] {
                case "тыс", "k": mult = 1e3
                case "млн", "m": mult = 1e6
                case "млрд", "b": mult = 1e9
                default: break
                }
            }
            best = max(best, Int(n * mult))
        }
        return best
    }

    static func unique(_ l: [Track]) -> [Track] {
        var seen = Set<String>()
        return l.filter { seen.insert($0.id).inserted }
    }
}
