import Foundation

/** Всё, что Волна помнит на устройстве: история, лайки, поиски. Хранится в одном файле. */
final class Store {
    struct Play: Codable {
        var id: String
        var at: Date
        var skipped: Bool
    }

    private struct State: Codable {
        var tracks: [String: Track] = [:]
        var plays: [Play] = []
        var liked: [String] = []
        var disliked: [String] = []
        var searches: [String] = []
        var artists: [String: ArtistRef] = [:]
    }

    static let shared = Store(dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])

    private let lock = NSLock()
    private var s: State
    private let file: URL
    private var saveScheduled = false

    init(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("volna.json")
        if let d = try? Data(contentsOf: file), let st = try? JSONDecoder().decode(State.self, from: d) {
            s = st
        } else {
            s = State()
        }
    }

    private func change(_ f: (inout State) -> Void) {
        lock.lock()
        f(&s)
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { self.save() }
        }
    }

    private func read<T>(_ f: (State) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return f(s)
    }

    func save() {
        lock.lock()
        saveScheduled = false
        let data = try? JSONEncoder().encode(s)
        lock.unlock()
        if let d = data { try? d.write(to: file, options: .atomic) }
    }

    // ---------- треки и прослушивания ----------

    func remember(_ t: Track) { change { $0.tracks[t.id] = t } }

    func track(_ id: String) -> Track? { read { $0.tracks[id] } }

    func addPlay(_ t: Track) {
        change {
            $0.tracks[t.id] = t
            $0.plays.append(Play(id: t.id, at: Date(), skipped: false))
            if $0.plays.count > 3000 { $0.plays.removeFirst($0.plays.count - 3000) }
        }
    }

    /** Последнее прослушивание трека — пропущено в первые секунды. */
    func markSkipped(_ id: String) {
        change {
            if let i = $0.plays.lastIndex(where: { $0.id == id }) { $0.plays[i].skipped = true }
        }
    }

    /** Последние прослушанные треки, без повторов. */
    func recent(_ n: Int) -> [Track] {
        read { st in
            var seen = Set<String>()
            var out: [Track] = []
            for p in st.plays.reversed() where !seen.contains(p.id) {
                seen.insert(p.id)
                if let t = st.tracks[p.id] { out.append(t) }
                if out.count >= n { break }
            }
            return out
        }
    }

    func playLog(_ n: Int) -> [(Track, Date, Bool)] {
        read { st in st.plays.suffix(n).reversed().compactMap { p in st.tracks[p.id].map { ($0, p.at, p.skipped) } } }
    }

    func heardIds() -> Set<String> { read { Set($0.plays.map { $0.id }) } }

    func playedSince(_ seconds: TimeInterval) -> Set<String> {
        let from = Date().addingTimeInterval(-seconds)
        return read { Set($0.plays.filter { $0.at > from }.map { $0.id }) }
    }

    func skipCounts() -> [String: Int] {
        read { st in st.plays.filter { $0.skipped }.reduce(into: [String: Int]()) { $0[$1.id, default: 0] += 1 } }
    }

    /** Самые слушаемые треки. */
    func favorites(_ n: Int) -> [Track] {
        read { st in
            let counts = st.plays.filter { !$0.skipped }.reduce(into: [String: Int]()) { $0[$1.id, default: 0] += 1 }
            return counts.sorted { $0.value > $1.value }.prefix(n).compactMap { st.tracks[$0.key] }
        }
    }

    // ---------- лайки ----------

    func isLiked(_ id: String) -> Bool { read { $0.liked.contains(id) } }
    func isDisliked(_ id: String) -> Bool { read { $0.disliked.contains(id) } }

    func setLiked(_ t: Track, _ on: Bool) {
        change {
            $0.tracks[t.id] = t
            $0.liked.removeAll { $0 == t.id }
            if on { $0.liked.append(t.id); $0.disliked.removeAll { $0 == t.id } }
        }
    }

    func setDisliked(_ t: Track, _ on: Bool) {
        change {
            $0.tracks[t.id] = t
            $0.disliked.removeAll { $0 == t.id }
            if on { $0.disliked.append(t.id); $0.liked.removeAll { $0 == t.id } }
        }
    }

    func liked() -> [Track] { read { st in st.liked.reversed().compactMap { st.tracks[$0] } } }
    func disliked() -> Set<String> { read { Set($0.disliked) } }

    // ---------- поиск ----------

    func addSearch(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        change {
            $0.searches.removeAll { $0.lowercased() == t.lowercased() }
            $0.searches.insert(t, at: 0)
            if $0.searches.count > 30 { $0.searches.removeLast($0.searches.count - 30) }
        }
    }

    func removeSearch(_ q: String) { change { $0.searches.removeAll { $0 == q } } }

    func recentSearches(_ n: Int) -> [String] { read { Array($0.searches.prefix(n)) } }

    // ---------- найденные исполнители ----------

    func artist(_ key: String) -> ArtistRef? { read { $0.artists[key] } }
    func setArtist(_ key: String, _ ref: ArtistRef) { change { $0.artists[key] = ref } }
}
