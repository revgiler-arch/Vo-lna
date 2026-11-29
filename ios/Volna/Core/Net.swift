import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

typealias JSON = [String: Any]

struct Track: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artist: String
    var thumb: String?
    var duration: Int

    /** Картинка: своя или кадр из видео. */
    var artwork: URL? {
        URL(string: thumb ?? "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var durationText: String {
        duration > 0 ? String(format: "%d:%02d", duration / 60, duration % 60) : ""
    }
}

struct ArtistRef: Codable, Hashable {
    var name: String
    var id: String
}

struct ArtistPage {
    var ref: ArtistRef
    var songs: [Track]
    var similar: [ArtistRef]
}

enum YTError: LocalizedError {
    case http(Int)
    case bad(String)
    case botCheck
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .http(let c): return c == 429 ? "YouTube просит подождать (слишком много запросов)" : "Ошибка сети: HTTP \(c)"
        case .bad(let s): return "Не удалось разобрать ответ YouTube: \(s)"
        case .botCheck: return "YouTube просит подтвердить, что вы не бот, — так бывает с VPN и мобильным интернетом. Смените сеть или подождите пару минут."
        case .unavailable(let s): return s.isEmpty ? "Трек недоступен" : "Трек недоступен: \(s)"
        }
    }
}

enum Net {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    /** Язык и страна для YouTube. */
    static var hl: String {
        let id = Locale.preferredLanguages.first ?? Locale.current.identifier
        let l = String(id.prefix { $0 != "_" && $0 != "-" }).lowercased()
        return l.count >= 2 ? l : "ru"
    }

    static var gl: String {
        let r = Locale.current.regionCode ?? ""
        return r.count == 2 ? r.uppercased() : "AZ"
    }

    static func data(_ req: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { cont in
            session.dataTask(with: req) { d, r, e in
                if let e = e { cont.resume(throwing: e); return }
                cont.resume(returning: (d ?? Data(), (r as? HTTPURLResponse)?.statusCode ?? 0))
            }.resume()
        }
    }

    static func postJSON(_ url: String, body: JSON, headers: [String: String]) async throws -> JSON {
        guard let u = URL(string: url) else { throw YTError.bad("адрес") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (d, code) = try await data(req)
        guard (200..<300).contains(code) else { throw YTError.http(code) }
        guard let j = try? JSONSerialization.jsonObject(with: d) as? JSON else { throw YTError.bad("не JSON") }
        return j
    }

    static func random(_ n: Int) -> String {
        let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<n).map { _ in a[Int.random(in: 0..<a.count)] })
    }
}

// ---------- разбор JSON ----------

extension Dictionary where Key == String, Value == Any {
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func arr(_ k: String) -> [JSON] { (self[k] as? [Any])?.compactMap { $0 as? JSON } ?? [] }
    func str(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int? {
        if let n = self[k] as? Int { return n }
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String { return Int(s) }
        return nil
    }
}

/** Обход всего ответа: для каждого вложенного объекта — его ключ и сам объект (порядок в массивах сохраняется). */
func walk(_ any: Any, _ visit: (String, JSON) -> Void) {
    if let d = any as? JSON {
        for (k, v) in d {
            if let o = v as? JSON { visit(k, o) }
            walk(v, visit)
        }
    } else if let a = any as? [Any] {
        for x in a { walk(x, visit) }
    }
}

func findFirst(_ any: Any, _ key: String) -> JSON? {
    if let d = any as? JSON {
        if let o = d[key] as? JSON { return o }
        for v in d.values { if let f = findFirst(v, key) { return f } }
    } else if let a = any as? [Any] {
        for x in a { if let f = findFirst(x, key) { return f } }
    }
    return nil
}

func text(_ o: JSON?) -> String {
    guard let o = o else { return "" }
    if let s = o.str("simpleText") { return s }
    return o.arr("runs").compactMap { $0.str("text") }.joined()
}

func lastThumb(_ o: JSON?) -> String? {
    guard let o = o else { return nil }
    var url: String?
    walk(o) { k, x in
        if k == "thumbnail" || k == "musicThumbnailRenderer" {
            if let u = x.arr("thumbnails").last?.str("url") { url = u }
        }
    }
    if url == nil, let u = o.arr("thumbnails").last?.str("url") { url = u }
    if let u = url, u.hasPrefix("//") { return "https:" + u }
    return url
}

func parseDuration(_ s: String) -> Int? {
    let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
    guard parts.count >= 2, parts.count <= 3 else { return nil }
    var total = 0
    for p in parts {
        guard let n = Int(p) else { return nil }
        total = total * 60 + n
    }
    return total
}

func jsonString(_ o: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: o) else { return "" }
    return String(data: d, encoding: .utf8) ?? ""
}
