import Foundation

/**
 * Рекомендации по похожим исполнителям — как в Android-версии.
 * Вкус = исполнители из истории (свежее весит больше, пропуски — минус), лайков и поисков,
 * которые оказались именами исполнителей. Лента — в основном песни похожих исполнителей.
 */
enum Recommender {
    struct Taste {
        var weights: [(String, Double)]
        var sample: [String: Track]
        var names: [String: String]
        var keys: Set<String> { Set(weights.map { $0.0 }) }
    }

    static func taste(_ db: Store) -> Taste {
        let now = Date()
        var w: [String: Double] = [:]
        var sample: [String: Track] = [:]
        var names: [String: String] = [:]
        func add(_ t: Track, _ v: Double) {
            let name = Artists.primary(t)
            let k = Artists.norm(name)
            guard k.count >= 2 else { return }
            w[k, default: 0] += v
            if sample[k] == nil { sample[k] = t }
            if names[k] == nil { names[k] = name }
        }
        for (t, at, skipped) in db.playLog(600) {
            let days = max(0, now.timeIntervalSince(at)) / 86400
            add(t, (skipped ? -0.6 : 1.0) * pow(0.5, days / 21))
        }
        for t in db.liked() { add(t, 2) }
        return Taste(weights: w.filter { $0.value > 0.2 }.sorted { $0.value > $1.value }.map { ($0.key, $0.value) },
                     sample: sample, names: names)
    }

    /** Взвешенный случайный выбор без повторов. */
    static func pick<T>(_ items: [(T, Double)], _ n: Int) -> [T] {
        items.filter { $0.1 > 0 }
            .map { ($0.0, pow(Double.random(in: 0.000001..<1), 1 / $0.1)) }
            .sorted { $0.1 > $1.1 }
            .prefix(n).map { $0.0 }
    }

    private static func refOf(_ taste: Taste, _ key: String) async -> ArtistRef? {
        if let t = taste.sample[key], let r = await Artists.of(t) { return r }
        if let n = taste.names[key] { return await Artists.lookup(n) }
        return nil
    }

    /** Последние поиски, которые — настоящие исполнители (у сборников вроде «грустные песни» нет «похожих»). */
    static func searchedArtists(_ db: Store, _ n: Int) async -> [ArtistRef] {
        var out: [ArtistRef] = []
        for q in db.recentSearches(n) {
            if let r = await Artists.lookup(q), let p = await Artists.page(r), !p.similar.isEmpty { out.append(r) }
        }
        return out
    }

    private static func similarScores(_ pages: [ArtistPage], exclude: Set<String>, taste: Taste) -> [(ArtistRef, Double)] {
        var score: [String: (ArtistRef, Double)] = [:]
        var order: [String] = []
        for p in pages {
            for (i, r) in p.similar.prefix(12).enumerated() where !exclude.contains(r.id) {
                let known = taste.keys.contains(Artists.norm(r.name))
                let v = (1 + Double(12 - i) / 12) * (known ? 0.6 : 1)
                if score[r.id] == nil { order.append(r.id) }
                score[r.id] = (r, (score[r.id]?.1 ?? 0) + v)
            }
        }
        return order.compactMap { score[$0] }.sorted { $0.1 > $1.1 }
    }

    private static func songsOf(_ p: ArtistPage, _ n: Int, ok: (Track) -> Bool, heard: Set<String>) -> [Track] {
        let good = p.songs.filter(ok).prefix(12)
        let fresh = good.filter { !heard.contains($0.id) }.shuffled()
        let old = good.filter { heard.contains($0.id) }.shuffled()
        return Array((fresh + old).prefix(n))
    }

    /** Склейка списков: исполнитель не идёт два раза подряд и не больше [perArtist] раз. */
    static func interleave(_ lists: [[Track]], perArtist: Int, limit: Int) -> [Track] {
        var raw: [Track] = []
        let maxLen = lists.map { $0.count }.max() ?? 0
        for i in 0..<maxLen { for l in lists where i < l.count { raw.append(l[i]) } }
        var seen = Set<String>()
        var count: [String: Int] = [:]
        var pool = raw.filter { t in
            guard seen.insert(t.id).inserted else { return false }
            let k = Artists.key(t)
            count[k, default: 0] += 1
            return count[k]! <= perArtist
        }
        var out: [Track] = []
        while !pool.isEmpty && out.count < limit {
            let last = out.last.map(Artists.key)
            let i = pool.firstIndex { Artists.key($0) != last } ?? 0
            out.append(pool.remove(at: i))
        }
        return out
    }

    // ---------- «Для вас» ----------

    static func forYou(_ db: Store) async -> [Track] {
        let taste = taste(db)
        let skips = db.skipCounts()
        let disliked = db.disliked()
        let heard = db.heardIds()
        let justPlayed = db.playedSince(6 * 3600)
        let ok: (Track) -> Bool = { !disliked.contains($0.id) && (skips[$0.id] ?? 0) < 2 && !justPlayed.contains($0.id) }

        async let searched = searchedArtists(db, 2)
        var fromTaste: [ArtistRef] = []
        for k in pick(Array(taste.weights.prefix(20)), 5) {
            if let r = await refOf(taste, k) { fromTaste.append(r) }
        }
        var seenSeed = Set<String>()
        let seeds = Array((await searched + fromTaste).filter { seenSeed.insert($0.id).inserted }.prefix(6))

        var result: [Track] = []
        if !seeds.isEmpty {
            async let radio = radioAround(db.recent(10).filter { (skips[$0.id] ?? 0) <= 0 }.randomElement(), ok: ok, n: 4)
            let seedPages = await Artists.pages(seeds)
            let similar = similarScores(seedPages, exclude: Set(seeds.map { $0.id }), taste: taste)
            let simPages = await Artists.pages(pick(Array(similar.prefix(24)), 10))
            let lists = simPages.map { songsOf($0, 3, ok: ok, heard: heard) }
                + seedPages.map { songsOf($0, 2, ok: ok, heard: heard) }
            let radioList = await radio
            let all = lists + [radioList]
            result = interleave(all.shuffled(), perArtist: 3, limit: 40)
        }
        if result.count >= 10 { return result }
        return Music.unique(result + (await legacy(db))).prefix(40).map { $0 }
    }

    /** Если похожих найти не удалось: радио по любимым трекам, без истории — популярное. */
    private static func legacy(_ db: Store) async -> [Track] {
        let seeds = Music.unique(db.recent(3) + db.liked().shuffled().prefix(2) + db.favorites(10).shuffled().prefix(1))
        if seeds.isEmpty {
            if let a = await searchedArtists(db, 3).first, let p = await Artists.page(a), !p.songs.isEmpty { return p.songs }
            return (try? await Music.searchSongs("популярные песни")) ?? []
        }
        let disliked = db.disliked()
        let recent = db.playedSince(6 * 3600)
        var lists: [[Track]] = []
        for s in seeds {
            let r = ((try? await Music.radio(s.id)) ?? []).filter { !disliked.contains($0.id) && !recent.contains($0.id) }
            lists.append(Array(r.prefix(10)))
        }
        return interleave(lists, perArtist: 3, limit: 40)
    }

    // ---------- продолжение очереди ----------

    /** Песни исполнителей, похожих на исполнителя трека: включили Гуфа — дальше такие же. */
    static func similarToTrack(_ db: Store, _ track: Track, exclude: @escaping (Track) -> Bool,
                               artists: Int = 5, perArtist: Int = 2, extra: [ArtistRef] = []) async -> [Track] {
        let taste = taste(db)
        let heard = db.heardIds()
        let cur = await Artists.of(track)
        var seen = Set<String>()
        let seeds = ([cur].compactMap { $0 } + extra).filter { seen.insert($0.id).inserted }
        guard !seeds.isEmpty else { return [] }
        let seedPages = await Artists.pages(seeds)
        let main = seedPages.first { $0.ref.id == cur?.id }
        let similar = similarScores([main].compactMap { $0 } + seedPages, exclude: Set(seeds.map { $0.id }), taste: taste)
        let simPages = await Artists.pages(pick(Array(similar.prefix(15)), artists))
        let ok: (Track) -> Bool = { !exclude($0) && $0.id != track.id }
        let lists = simPages.map { songsOf($0, perArtist, ok: ok, heard: heard) }
            + seedPages.map { songsOf($0, 1, ok: ok, heard: heard) }
        return interleave(lists.shuffled(), perArtist: perArtist, limit: artists * perArtist + seeds.count)
    }

    /** Следующая порция, когда очередь подходит к концу: похожие исполнители + немного радио. */
    static func more(_ db: Store, current: Track, queued: Set<String>) async -> [Track] {
        let taste = taste(db)
        let skips = db.skipCounts()
        let disliked = db.disliked()
        let recently = db.playedSince(3 * 3600)
        let exclude: (Track) -> Bool = {
            queued.contains($0.id) || disliked.contains($0.id) || recently.contains($0.id) || (skips[$0.id] ?? 0) >= 2
        }
        var extra: [ArtistRef] = []
        for k in pick(Array(taste.weights.prefix(15)), 1) {
            if let r = await refOf(taste, k) { extra.append(r) }
        }
        async let radioTask = radioAround(current, ok: { !exclude($0) }, n: 30)
        let similar = await similarToTrack(db, current, exclude: exclude, artists: 5, perArtist: 2, extra: extra)
        let radio = await radioTask
        let mixed = interleave([similar, Array(radio.prefix(4))], perArtist: 2, limit: 15)
        if mixed.count >= 5 { return mixed }
        return Music.unique(mixed + radio).prefix(15).map { $0 }
    }

    /** Радио YouTube Music по треку, отфильтрованное. */
    static func radioAround(_ t: Track?, ok: @escaping (Track) -> Bool, n: Int) async -> [Track] {
        guard let t = t else { return [] }
        return Array(((try? await Music.radio(t.id)) ?? []).filter(ok).prefix(n))
    }
}
