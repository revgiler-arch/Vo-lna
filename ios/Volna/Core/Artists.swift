import Foundation

/**
 * Исполнители и «похожие исполнители» из YouTube Music.
 * Имя → страница исполнителя (найденное запоминаем навсегда, страницы — на 6 часов).
 */
enum Artists {
    private static let lock = NSLock()
    private static var pages: [String: (ArtistPage, Date)] = [:]
    private static var misses: [String: Date] = [:]

    // ---------- имена ----------

    private static func re(_ p: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    private static let channelWords = re(
        "music|muzik|muzyka|музык|production|records|recordz|label|official|lyrics|hits|channel|media|studio|\\btv\\b|\\bfm\\b|sound|beats|remix|cover|караоке|vevo")
    private static let dash = re("\\s[-–—]\\s")
    private static let split = re("\\s*(?:,|&|/|\\+|\\s(?:feat\\.?|ft\\.?|x|х|×|vs\\.?)\\s)\\s*")

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /** Первый исполнитель из «A & B feat. C». */
    static func firstName(_ raw: String) -> String {
        let ns = raw as NSString
        let parts = split.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "\u{1}")
            .components(separatedBy: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.first { !$0.isEmpty } ?? raw.trimmingCharacters(in: .whitespaces)
    }

    /** Возможные имена исполнителя трека, лучшее первым («MATRANG - Медуза» от «Koala production» → MATRANG). */
    static func candidates(_ t: Track) -> [String] {
        let uploader = firstName(t.artist)
        var left: String?
        if let m = dash.firstMatch(in: t.title, range: NSRange(t.title.startIndex..., in: t.title)),
           m.range.location >= 2, m.range.location <= 60 {
            left = firstName((t.title as NSString).substring(to: m.range.location))
        }
        var list: [String]
        if let l = left {
            if uploader.isEmpty { list = [l] }
            else if matches(channelWords, t.artist) { list = [l, uploader] }
            else if norm(l).contains(norm(uploader)) || norm(uploader).contains(norm(l)) { list = [uploader] }
            else { list = [l, uploader] }
        } else {
            list = [uploader]
        }
        var seen = Set<String>()
        return list.filter { norm($0).count >= 2 && seen.insert(norm($0)).inserted }
    }

    static func primary(_ t: Track) -> String { candidates(t).first ?? t.artist }
    static func key(_ t: Track) -> String { norm(primary(t)) }

    private static let translit: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i",
        "й": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "h", "ц": "c", "ч": "ch", "ш": "sh", "щ": "sch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya", "ə": "e", "ı": "i", "ö": "o", "ü": "u", "ç": "ch", "ş": "sh", "ğ": "g",
    ]

    /** Ключ для сравнения: нижний регистр, латиница, без знаков («Стим» = «STIM»). */
    static func norm(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() {
            if let t = translit[ch] { out += t } else if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    private static let leet: [Character: Character] = ["0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b"]

    /** Похожи ли имена: «стима» ≈ «Стим» ≈ «ST1M», «би2» ≈ «Би-2». */
    static func sameName(_ a: String, _ b: String) -> Bool {
        let x = norm(a), y = norm(b)
        return close(x, y) || close(String(x.map { leet[$0] ?? $0 }), String(y.map { leet[$0] ?? $0 }))
    }

    private static func close(_ x: String, _ y: String) -> Bool {
        if x.isEmpty || y.isEmpty { return false }
        if x == y { return true }
        let short = min(x.count, y.count)
        if short >= 3 && (x.hasPrefix(y) || y.hasPrefix(x)) && abs(x.count - y.count) <= 2 { return true }
        if short >= 4 && (x.contains(y) || y.contains(x)) { return true }
        return short >= 4 && distance(x, y) <= max(1, short / 4)
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    private static func hasCyrillic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
    }

    // ---------- поиск исполнителя ----------

    /** Исполнитель по имени или поисковому запросу; nil — запрос не похож ни на одного исполнителя. */
    static func lookup(_ name: String) async -> ArtistRef? {
        let key = norm(name)
        guard key.count >= 2 else { return nil }
        if let r = Store.shared.artist(key) { return r }
        lock.lock()
        let miss = misses[key]
        lock.unlock()
        if let m = miss, Date().timeIntervalSince(m) < 6 * 3600 { return nil }
        // сетевая ошибка — не запоминаем
        guard let found = try? await Music.searchArtists(name) else { return nil }

        let queryCyr = hasCyrillic(name)
        let ms = Array(found.prefix(6).filter { sameName(name, $0.0.name) })
        var russian: [String: Bool] = [:]
        if queryCyr && ms.count > 1 && !ms.contains(where: { hasCyrillic($0.0.name) }) {
            // имена латиницей не отличить — смотрим, на каком языке их песни
            for (r, _) in ms.prefix(3) {
                let songs = (await page(r))?.songs.prefix(12) ?? []
                russian[r.id] = !songs.isEmpty && songs.filter { hasCyrillic($0.title) }.count * 3 >= songs.count
            }
        }
        func score(_ i: Int) -> Double {
            let (a, subs) = ms[i]
            var s = 0.0
            if a.name.trimmingCharacters(in: .whitespaces).lowercased() == name.trimmingCharacters(in: .whitespaces).lowercased() { s += 4 }
            if hasCyrillic(a.name) == queryCyr { s += 2 }
            if russian[a.id] == true { s += 2 }
            if norm(a.name) == key { s += 1 }
            s -= Double(abs(norm(a.name).count - key.count)) * 0.5
            s += log10(Double(max(subs, 0)) + 1) * 0.3
            s -= Double(found.firstIndex { $0.0.id == a.id } ?? 0) * 0.1
            return s
        }
        guard let best = ms.indices.max(by: { score($0) < score($1) }) else {
            lock.lock(); misses[key] = Date(); lock.unlock()
            return nil
        }
        let hit = ms[best].0
        Store.shared.setArtist(key, hit)
        return hit
    }

    /** Исполнитель трека: имя из названия, потом имя канала. */
    static func of(_ t: Track) async -> ArtistRef? {
        for c in candidates(t) {
            if let r = await lookup(c) { return r }
        }
        return nil
    }

    // ---------- страницы ----------

    static func page(_ ref: ArtistRef) async -> ArtistPage? {
        lock.lock()
        let c = pages[ref.id]
        lock.unlock()
        if let c = c, Date().timeIntervalSince(c.1) < 6 * 3600 { return c.0 }
        guard var p = try? await Music.artistPage(ref.id) else { return nil }
        if p.ref.name.isEmpty { p.ref = ref }
        lock.lock()
        if pages.count > 300 { pages.removeAll() }
        pages[ref.id] = (p, Date())
        lock.unlock()
        return p
    }

    /** Несколько страниц параллельно (порядок сохраняется). */
    static func pages(_ refs: [ArtistRef]) async -> [ArtistPage] {
        var seen = Set<String>()
        let list = refs.filter { seen.insert($0.id).inserted }
        return await withTaskGroup(of: (Int, ArtistPage?).self) { g in
            for (i, r) in list.enumerated() { g.addTask { (i, await page(r)) } }
            var out: [(Int, ArtistPage)] = []
            for await (i, p) in g { if let p = p { out.append((i, p)) } }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }
}
