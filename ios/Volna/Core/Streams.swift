import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Ссылка на звук трека. Спрашиваем YouTube от имени его приложения для Apple Vision
 * (так же делает NewPipe), запасной вариант — приложение для VR-шлема.
 * Берём AAC (audio/mp4) — его умеет встроенный плеер iOS.
 */
enum Streams {
    struct Stream {
        let url: URL
        let userAgent: String
        let client: String
        let at: Date
    }

    private struct Client {
        let key: String
        let name: String
        let version: String
        let ua: String
        let fields: JSON
        let playerHost: String
    }

    private static let visionOS = Client(
        key: "visionos", name: "VISIONOS", version: "1.04",
        ua: "com.google.visionos.youtube/1.04(RealityDevice17,1; U; CPU visionOS 26_6_0 like Mac OS X; \(Net.gl))",
        fields: ["clientScreen": "WATCH", "platform": "MOBILE", "deviceMake": "Apple",
                 "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.6.0.23O770"],
        playerHost: "https://youtubei.googleapis.com/youtubei/v1/")

    private static let vr = Client(
        key: "vr", name: "ANDROID_VR", version: "1.65.10",
        ua: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        fields: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32,
                 "osName": "Android", "osVersion": "12L"],
        playerHost: "https://www.youtube.com/youtubei/v1/")

    private static let lock = NSLock()
    private static var cache: [String: Stream] = [:]
    private static var visitors: [String: (String, Date)] = [:]

    /** Что было при последней попытке (для экрана ошибки). */
    private(set) static var lastReport = ""

    static func forget(_ id: String) {
        lock.lock(); cache[id] = nil; lock.unlock()
    }

    static func resolve(_ id: String) async throws -> Stream {
        lock.lock()
        let cached = cache[id]
        lock.unlock()
        if let c = cached, Date().timeIntervalSince(c.at) < 4 * 3600 { return c }

        var errors: [String] = []
        var firstError: Error?
        for c in [visionOS, vr] {
            do {
                let s = try await fetch(id, c)
                lock.lock(); cache[id] = s; lock.unlock()
                lastReport = "\(c.key) OK" + (errors.isEmpty ? "" : " (до этого: \(errors.joined(separator: "; ")))")
                return s
            } catch {
                if firstError == nil { firstError = error }
                errors.append("\(c.key): \(error.localizedDescription)")
                if case YTError.unavailable = error { break } // удалено/приватно — другой клиент не поможет
            }
        }
        lastReport = errors.joined(separator: "; ")
        throw firstError ?? YTError.bad("нет ссылки")
    }

    private static func clientJSON(_ c: Client, visitor: String?) -> JSON {
        var j: JSON = ["clientName": c.name, "clientVersion": c.version, "hl": Net.hl, "gl": Net.gl,
                       "utcOffsetMinutes": 0]
        for (k, v) in c.fields { j[k] = v }
        if let v = visitor { j["visitorData"] = v }
        return j
    }

    private static func body(_ c: Client, visitor: String?) -> JSON {
        ["context": ["client": clientJSON(c, visitor: visitor),
                     "request": ["internalExperimentFlags": [Any](), "useSsl": true],
                     "user": ["lockedSafetyMode": false]]]
    }

    private static func headers(_ c: Client) -> [String: String] {
        ["User-Agent": c.ua, "X-Goog-Api-Format-Version": "2"]
    }

    private static func visitorData(_ c: Client) async throws -> String {
        lock.lock()
        let v = visitors[c.key]
        lock.unlock()
        if let v = v, Date().timeIntervalSince(v.1) < 3600 { return v.0 }
        let j = try await Net.postJSON("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false",
                                       body: body(c, visitor: nil), headers: headers(c))
        guard let s = j.obj("responseContext")?.str("visitorData"), !s.isEmpty else { throw YTError.bad("visitorData") }
        lock.lock(); visitors[c.key] = (s, Date()); lock.unlock()
        return s
    }

    private static func fetch(_ id: String, _ c: Client) async throws -> Stream {
        let visitor = try await visitorData(c)
        var b = body(c, visitor: visitor)
        b["videoId"] = id
        b["cpn"] = Net.random(16)
        b["contentCheckOk"] = true
        b["racyCheckOk"] = true
        let url = c.playerHost + "player?prettyPrint=false&t=\(Net.random(12))&id=\(id)"
        let j = try await Net.postJSON(url, body: b, headers: headers(c))

        let ps = j.obj("playabilityStatus")
        let status = ps?.str("status") ?? ""
        if status != "OK" {
            let reason = ps?.str("reason") ?? text(findFirst(ps ?? [:], "reason"))
            if reason.lowercased().contains("bot") || reason.contains("бот") { throw YTError.botCheck }
            if status == "LOGIN_REQUIRED" && reason.lowercased().contains("sign in") { throw YTError.botCheck }
            throw YTError.unavailable(reason)
        }
        let formats = j.obj("streamingData")?.arr("adaptiveFormats") ?? []
        let audio = formats.filter {
            ($0.str("mimeType") ?? "").hasPrefix("audio/mp4") && !(($0["isDrc"] as? Bool) ?? false)
                && $0.str("url") != nil
        }
        let original = audio.filter { ($0.obj("audioTrack")?["audioIsDefault"] as? Bool) ?? true }
        guard let best = (original.isEmpty ? audio : original)
            .max(by: { ($0.int("averageBitrate") ?? $0.int("bitrate") ?? 0) < ($1.int("averageBitrate") ?? $1.int("bitrate") ?? 0) }),
            let s = best.str("url"), let u = URL(string: s)
        else { throw YTError.bad("нет звука AAC") }
        return Stream(url: u, userAgent: c.ua, client: c.key, at: Date())
    }
}
