import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Проверка ядра iOS-версии на настоящем YouTube Music (запускается на GitHub, Linux).
func line(_ s: String) { print(s); fflush(stdout) }

let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let songs = try await Music.searchSongs("Земфира")
        line("songs(Земфира) \(songs.count): " + songs.prefix(5).map { "\($0.artist) – \($0.title) [\($0.durationText)] thumb=\($0.thumb != nil)" }.joined(separator: " | "))
        let vids = try await Music.searchVideos("Jah Khalib Доча")
        line("videos \(vids.count): " + vids.prefix(3).map { "\($0.artist) – \($0.title) [\($0.durationText)]" }.joined(separator: " | "))
        for q in ["стима", "Земфира", "skillet", "гуф", "грустные песни"] {
            if let r = await Artists.lookup(q) {
                let p = await Artists.page(r)
                line("\(q) → \(r.name) \(r.id) songs=\(p?.songs.count ?? -1) e.g. \(p?.songs.prefix(2).map { $0.artist + " – " + $0.title } ?? []) similar=\(p?.similar.prefix(8).map { $0.name } ?? [])")
            } else { line("\(q) → нет") }
        }
        if let first = songs.first {
            let radio = try await Music.radio(first.id)
            line("radio \(radio.count): " + radio.prefix(5).map { "\($0.artist) – \($0.title) [\($0.durationText)]" }.joined(separator: " | "))
            let t = Track(id: "x", title: "MATRANG - Медуза", artist: "Koala production", thumb: nil, duration: 0)
            line("candidates: \(Artists.candidates(t))")
            let sim = await Recommender.similarToTrack(Store.shared, first, exclude: { _ in false })
            line("similarTo(\(first.artist)) \(sim.count): " + sim.map { $0.artist + " – " + $0.title }.joined(separator: " | "))
            do {
                let s = try await Streams.resolve(first.id)
                line("stream \(s.client): \(s.url.absoluteString.prefix(80))")
                var req = URLRequest(url: s.url)
                req.setValue(s.userAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
                let (_, code) = try await Net.data(req)
                line("stream HTTP \(code)")
            } catch { line("stream EXC \(error.localizedDescription) | \(Streams.lastReport)") }
        }
        Store.shared.addSearch("стима")
        let fy = await Recommender.forYou(Store.shared)
        line("forYou(после поиска «стима») \(fy.count): " + fy.prefix(12).map { $0.artist + " – " + $0.title }.joined(separator: " | "))
    } catch {
        line("EXC \(error)")
    }
    sem.signal()
}
sem.wait()
