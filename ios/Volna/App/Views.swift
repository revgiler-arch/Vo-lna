import SwiftUI

extension Color {
    static let wave = Color(red: 0.56, green: 0.66, blue: 1.0)
    static let card = Color(white: 0.13)
    static let bg = Color(red: 0.05, green: 0.05, blue: 0.07)
}

@main
@MainActor
struct VolnaApp: App {
    @StateObject private var player = Player.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(.wave)
        }
        .onChange(of: phase) { p in
            if p == .background { Store.shared.save() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var player: Player
    @State private var showPlayer = false

    var body: some View {
        TabView {
            tab(HomeView()).tabItem { Label("Главная", systemImage: "house.fill") }
            tab(SearchView()).tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            tab(LibraryView()).tabItem { Label("Библиотека", systemImage: "music.note.list") }
        }
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .overlay(alignment: .top) {
            if let m = player.message {
                Text(m)
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16).padding(.top, 8)
                    .onTapGesture { player.message = nil }
                    .task(id: m) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if player.message == m { player.message = nil }
                    }
            }
        }
    }

    private func tab<V: View>(_ v: V) -> some View {
        NavigationStack { v }
            .safeAreaInset(edge: .bottom) {
                if player.current != nil { MiniPlayer().onTapGesture { showPlayer = true } }
            }
    }
}

// ---------- строка трека ----------

struct Artwork: View {
    let track: Track?
    var size: CGFloat = 52
    var radius: CGFloat = 8

    var body: some View {
        AsyncImage(url: track?.artwork) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.card
                Image(systemName: "music.note").foregroundColor(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

struct TrackRow: View {
    @EnvironmentObject var player: Player
    let track: Track
    let list: [Track]
    let index: Int

    var body: some View {
        Button { player.play(list, at: index) } label: {
            HStack(spacing: 14) {
                Artwork(track: track)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.body).lineLimit(1)
                        .foregroundColor(player.current?.id == track.id ? .wave : .primary)
                    Text([track.artist, track.durationText].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { TrackMenu(track: track) }
    }
}

struct TrackMenu: View {
    @EnvironmentObject var player: Player
    let track: Track

    var body: some View {
        Button { player.playNext(track) } label: { Label("Играть следующим", systemImage: "text.insert") }
        Button { player.radio(track) } label: { Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right") }
        let liked = Store.shared.isLiked(track.id)
        Button { Store.shared.setLiked(track, !liked) } label: {
            Label(liked ? "Убрать из понравившихся" : "Нравится", systemImage: liked ? "heart.slash" : "heart")
        }
        Button { Store.shared.setDisliked(track, true) } label: { Label("Не нравится — не предлагать", systemImage: "hand.thumbsdown") }
    }
}

// ---------- главная ----------

struct HomeView: View {
    @EnvironmentObject var player: Player
    @State private var tracks: [Track] = []
    @State private var loading = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button { player.play(tracks) } label: {
                        Label("Слушать", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .background(Color.wave, in: Capsule()).foregroundColor(.black)
                    Button { player.play(tracks.shuffled()) } label: {
                        Label("Вперемешку", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .background(Color.card, in: Capsule()).foregroundColor(.primary)
                }
                .buttonStyle(.plain)
                .font(.headline)
                .disabled(tracks.isEmpty)
                .listRowBackground(Color.clear)
            }
            Section {
                if loading && tracks.isEmpty {
                    HStack { Spacer(); ProgressView("Подбираю музыку…"); Spacer() }.padding(.vertical, 30)
                }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    TrackRow(track: t, list: tracks, index: i)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Для вас")
        .refreshable { await reload() }
        .task { if tracks.isEmpty { await reload() } }
    }

    private func reload() async {
        loading = true
        let list = await Recommender.forYou(Store.shared)
        if !list.isEmpty { tracks = list }
        loading = false
    }
}

// ---------- поиск ----------

struct SearchView: View {
    @State private var query = ""
    @State private var songs: [Track] = []
    @State private var videos: [Track] = []
    @State private var loading = false
    @State private var error: String?
    @State private var searches = Store.shared.recentSearches(15)

    var body: some View {
        List {
            if songs.isEmpty && videos.isEmpty && !loading {
                if let e = error { Text(e).foregroundColor(.secondary) }
                Section("Недавние запросы") {
                    ForEach(searches, id: \.self) { q in
                        Button { query = q; Task { await run() } } label: {
                            Label(q, systemImage: "clock.arrow.circlepath").foregroundColor(.primary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Store.shared.removeSearch(q)
                                searches = Store.shared.recentSearches(15)
                            } label: { Label("Удалить", systemImage: "trash") }
                        }
                    }
                }
            }
            if loading { HStack { Spacer(); ProgressView(); Spacer() } }
            if !songs.isEmpty {
                Section("Песни") {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { i, t in TrackRow(track: t, list: songs, index: i) }
                }
            }
            if !videos.isEmpty {
                Section("Видео") {
                    ForEach(Array(videos.enumerated()), id: \.element.id) { i, t in TrackRow(track: t, list: videos, index: i) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: "Песни, исполнители, видео")
        .onSubmit(of: .search) { Task { await run() } }
        .onChange(of: query) { q in
            if q.isEmpty { songs = []; videos = []; searches = Store.shared.recentSearches(15) }
        }
    }

    private func run() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        Store.shared.addSearch(q)
        loading = true
        error = nil
        async let s = Music.searchSongs(q)
        async let v = Music.searchVideos(q)
        do {
            songs = try await s
            videos = ((try? await v) ?? []).filter { t in !songs.contains { $0.id == t.id } }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

// ---------- библиотека ----------

struct LibraryView: View {
    @State private var liked: [Track] = []
    @State private var recent: [Track] = []
    @State private var mode = 0

    var body: some View {
        List {
            Picker("", selection: $mode) {
                Text("Понравившиеся").tag(0)
                Text("История").tag(1)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            let list = mode == 0 ? liked : recent
            if list.isEmpty {
                Text(mode == 0 ? "Здесь будут треки с ♥ — нажмите ♥ в плеере или удерживайте трек." : "Здесь будет история прослушиваний.")
                    .foregroundColor(.secondary)
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in TrackRow(track: t, list: list, index: i) }
        }
        .listStyle(.plain)
        .navigationTitle("Библиотека")
        .onAppear(perform: reload)
        .refreshable { reload() }
    }

    private func reload() {
        liked = Store.shared.liked()
        recent = Store.shared.recent(200)
    }
}

// ---------- плеер ----------

struct MiniPlayer: View {
    @EnvironmentObject var player: Player

    var body: some View {
        HStack(spacing: 12) {
            Artwork(track: player.current, size: 44, radius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(player.current?.artist ?? "").font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            if player.isLoading {
                ProgressView().frame(width: 44, height: 44)
            } else {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 44, height: 44)
                }
            }
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title3).frame(width: 44, height: 44)
            }
        }
        .foregroundColor(.primary)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 8).padding(.bottom, 4)
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            if v.translation.width < -60 { player.next() } else if v.translation.width > 60 { player.previous() }
        })
    }
}

struct PlayerView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var dragging: Double?
    @State private var liked = false
    @State private var showQueue = false

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 40, height: 5).padding(.top, 8)
            Spacer(minLength: 0)
            Artwork(track: player.current, size: min(UIScreen.main.bounds.width - 64, 420), radius: 16)
                .shadow(radius: 20)
                .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                    if v.translation.width < -60 { player.next() } else if v.translation.width > 60 { player.previous() }
                    else if v.translation.height > 80 { dismiss() }
                })
            VStack(spacing: 6) {
                Text(player.current?.title ?? "").font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                Text(player.current?.artist ?? "").font(.title3).foregroundColor(.secondary).lineLimit(1)
            }
            .padding(.horizontal)

            VStack(spacing: 4) {
                Slider(value: Binding(
                    get: { dragging ?? player.position },
                    set: { dragging = $0 }
                ), in: 0...max(player.duration, 1), onEditingChanged: { editing in
                    if !editing, let d = dragging { player.seek(to: d); dragging = nil }
                })
                HStack {
                    Text(time(dragging ?? player.position))
                    Spacer()
                    Text(time(player.duration))
                }
                .font(.caption.monospacedDigit()).foregroundColor(.secondary)
            }
            .padding(.horizontal, 24)

            HStack(spacing: 44) {
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 34)) }
                Button { player.toggle() } label: {
                    ZStack {
                        Circle().fill(Color.wave).frame(width: 84, height: 84)
                        if player.isLoading { ProgressView().tint(.black) } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 36)).foregroundColor(.black)
                        }
                    }
                }
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 34)) }
            }
            .foregroundColor(.primary)

            HStack(spacing: 50) {
                Button {
                    guard let t = player.current else { return }
                    Store.shared.setDisliked(t, true)
                    player.next()
                } label: { Image(systemName: "hand.thumbsdown").font(.title2) }
                Button {
                    guard let t = player.current else { return }
                    liked.toggle()
                    Store.shared.setLiked(t, liked)
                } label: { Image(systemName: liked ? "heart.fill" : "heart").font(.title2).foregroundColor(liked ? .wave : .primary) }
                Button { showQueue = true } label: { Image(systemName: "list.bullet").font(.title2) }
            }
            .foregroundColor(.primary)
            Spacer(minLength: 0)
        }
        .padding(.bottom, 20)
        .background(Color.bg.ignoresSafeArea())
        .onAppear { liked = player.current.map { Store.shared.isLiked($0.id) } ?? false }
        .onChange(of: player.current?.id) { _ in liked = player.current.map { Store.shared.isLiked($0.id) } ?? false }
        .sheet(isPresented: $showQueue) { QueueView() }
    }

    private func time(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let n = Int(s)
        return String(format: "%d:%02d", n / 60, n % 60)
    }
}

struct QueueView: View {
    @EnvironmentObject var player: Player

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { i, t in
                    Button { player.jump(to: i) } label: {
                        HStack(spacing: 12) {
                            Artwork(track: t, size: 44, radius: 6)
                            VStack(alignment: .leading) {
                                Text(t.title).lineLimit(1).foregroundColor(i == player.index ? .wave : .primary)
                                Text(t.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .swipeActions {
                        if i != player.index {
                            Button(role: .destructive) { player.remove(at: i) } label: { Label("Убрать", systemImage: "trash") }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
