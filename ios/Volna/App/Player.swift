import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/** Плеер: очередь, фоновое воспроизведение, экран блокировки, автопродолжение похожими исполнителями. */
@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var message: String?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    private let player = AVPlayer()
    private let db = Store.shared
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var moreTask: Task<Void, Never>?
    private var startedAt = Date()
    private var failures = 0
    private var artworkCache: [String: MPMediaItemArtwork] = [:]

    private init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            Task { @MainActor in self?.tick(t) }
        }
        setupRemote()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            Task { @MainActor in
                if type == .ended, opts?.contains(.shouldResume) == true { self?.resume() }
                else if type == .began { self?.isPlaying = false }
            }
        }
    }

    // ---------- управление ----------

    func play(_ tracks: [Track], at i: Int = 0) {
        guard !tracks.isEmpty else { return }
        markSkipIfEarly()
        queue = tracks
        index = max(0, min(i, tracks.count - 1))
        failures = 0
        load()
    }

    func playNext(_ t: Track) {
        if queue.isEmpty { play([t]); return }
        queue.removeAll { $0.id == t.id }
        queue.insert(t, at: min(index + 1, queue.count))
        message = "Будет следующим: \(t.title)"
    }

    /** Радио: трек и дальше похожие. */
    func radio(_ t: Track) {
        play([t])
        loadMore()
    }

    func toggle() { isPlaying ? pause() : resume() }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        if player.currentItem == nil { load(); return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func next() {
        guard !queue.isEmpty else { return }
        markSkipIfEarly()
        if index + 1 < queue.count {
            index += 1
            load()
        } else {
            loadMore(thenAdvance: true)
        }
    }

    func previous() {
        if position > 5 { seek(to: 0); return }
        guard index > 0 else { seek(to: 0); return }
        index -= 1
        load()
    }

    func seek(to sec: Double) {
        player.seek(to: CMTime(seconds: sec, preferredTimescale: 600))
        position = sec
        updateNowPlaying()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        markSkipIfEarly()
        index = i
        load()
    }

    func remove(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    // ---------- загрузка ----------

    private func load() {
        guard let t = current else { return }
        loadTask?.cancel()
        player.pause()
        isLoading = true
        position = 0
        duration = Double(t.duration)
        startedAt = Date()
        db.addPlay(t)
        updateNowPlaying()
        let id = t.id
        loadTask = Task { [weak self] in
            do {
                let s = try await Streams.resolve(id)
                guard let self, !Task.isCancelled, self.current?.id == id else { return }
                let asset = AVURLAsset(url: s.url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": s.userAgent]])
                let item = AVPlayerItem(asset: asset)
                self.observeEnd(item)
                self.player.replaceCurrentItem(with: item)
                try? AVAudioSession.sharedInstance().setActive(true)
                self.player.play()
                self.isPlaying = true
                self.isLoading = false
                self.failures = 0
                self.updateNowPlaying()
                self.prefetch()
                if self.index >= self.queue.count - 3 { self.loadMore() }
            } catch {
                guard let self, !Task.isCancelled, self.current?.id == id else { return }
                self.isLoading = false
                self.isPlaying = false
                self.failures += 1
                self.message = error.localizedDescription
                Streams.forget(id)
                // один трек не играет — идём дальше, но не по кругу
                if self.failures < 3 && self.index + 1 < self.queue.count {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard self.current?.id == id else { return }
                    self.index += 1
                    self.load()
                }
            }
        }
    }

    private func observeEnd(_ item: AVPlayerItem) {
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finished() }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, let t = self.current else { return }
                Streams.forget(t.id)
                self.message = "Поток оборвался — переподключаюсь"
                let pos = self.position
                self.load()
                if pos > 0 {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if self.current?.id == t.id { self.seek(to: pos) }
                }
            }
        }
    }

    private func finished() {
        if index + 1 < queue.count {
            index += 1
            load()
        } else {
            loadMore(thenAdvance: true)
        }
    }

    /** Заранее узнаём ссылку следующего трека, чтобы переключение было мгновенным. */
    private func prefetch() {
        guard queue.indices.contains(index + 1) else { return }
        let id = queue[index + 1].id
        Task.detached { _ = try? await Streams.resolve(id) }
    }

    /** Очередь кончается — добавляем похожих исполнителей. */
    func loadMore(thenAdvance: Bool = false) {
        guard moreTask == nil, let cur = current else { return }
        let queued = Set(queue.map { $0.id })
        moreTask = Task { [weak self] in
            let more = await Recommender.more(Store.shared, current: cur, queued: queued)
            guard let self else { return }
            self.moreTask = nil
            let add = more.filter { t in !self.queue.contains { $0.id == t.id } }
            self.queue.append(contentsOf: add)
            if thenAdvance {
                if self.index + 1 < self.queue.count { self.index += 1; self.load() } else { self.pause() }
            }
        }
    }

    private func markSkipIfEarly() {
        guard let t = current, Date().timeIntervalSince(startedAt) < 30, position < 30, !isLoading else { return }
        db.markSkipped(t.id)
    }

    private func tick(_ t: CMTime) {
        let s = t.seconds
        if s.isFinite { position = s }
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        isPlaying = player.rate > 0 || (player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
    }

    // ---------- экран блокировки ----------

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
        c.likeCommand.isEnabled = false
        c.dislikeCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        guard let t = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let a = artworkCache[t.id] {
            info[MPMediaItemPropertyArtwork] = a
        } else if let u = t.artwork {
            let id = t.id
            Task {
                guard let (d, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: d) else { return }
                let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                self.artworkCache[id] = art
                if self.artworkCache.count > 50 { self.artworkCache.removeAll() }
                if self.current?.id == id { self.updateNowPlaying() }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
