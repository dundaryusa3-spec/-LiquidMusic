#if os(iOS)
import AVFoundation
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

struct AppleLibraryView: View {
    var onPlaySelection: () -> Void
    @State private var albums: [MPMediaItemCollection] = []
    @State private var observingLibrary = false
    @Environment(\.scenePhase) private var phase
    @State private var access = MPMediaLibrary.authorizationStatus()
    @State private var songs: [MPMediaItem] = []
    @State private var playlists: [MPMediaPlaylist] = []
    @State private var query = ""
    @State private var importing = false
    @State private var local: AVAudioPlayer?
    @State private var securityScopedURL: URL?
    @State private var observingPlayer = false
    @State private var filename = ""
    @State private var errorText: String?
    @State private var now: MPMediaItem?
    @State private var playing = false
    private let player = MPMusicPlayerController.applicationMusicPlayer

    var body: some View {
        NavigationStack {
            List {
                if access != .authorized {
                    Section("Apple Music") {
                        if access == .notDetermined {
                            Button("Connect Apple Music") {
                                MPMediaLibrary.requestAuthorization { _ in
                                    DispatchQueue.main.async { reloadLibrary() }
                                }
                            }
                        } else {
                            Text("Manage music library access in iPhone Settings.")
                            Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                        }
                    }
                }
                Section {
                    Button { importing = true } label: { Label("Play from Files", systemImage: "folder") }

                }
                if access == .authorized {
                    Section {
                        NavigationLink {
                            AppleAlbumList(albums: albums, onPlay: play)
                        } label: {
                            HStack {
                                Label("My Albums", systemImage: "square.stack")
                                Spacer()
                                Text(String(albums.count)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if query.isEmpty && !playlists.isEmpty {
                        Section("Playlists") {
                            ForEach(playlists, id: \.persistentID) { list in
                                NavigationLink(list.name ?? "Playlist") {
                                    List { trackRows(list.items) }.navigationTitle(list.name ?? "Playlist")
                                }
                            }
                        }
                    }
                    Section("Apple Music Library") {
                        if songs.isEmpty { Text("No songs were found in your library.") }
                        trackRows(query.isEmpty ? songs : songs.filter {
                            [$0.title, $0.artist, $0.albumTitle].compactMap { $0 }.joined(separator: " ").localizedCaseInsensitiveContains(query)
                        })
                    }
                }
            }
            .navigationTitle("Apple Music")
            .searchable(text: $query, prompt: "Search library")
        }
        .overlay {
            if local != nil {
                BassReflection(tint: Theme.accent, playing: playing, nativeSpectrum: false,
                               fileURL: local?.url ?? now?.assetURL, bpm: local == nil ? (now?.beatsPerMinute ?? 0) : 0,
                               position: { local?.currentTime ?? player.currentPlaybackTime })
                    .id(local?.url?.absoluteString ?? String(now?.persistentID ?? 0))
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .bottom) {
                if local != nil {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(local == nil ? (now?.title ?? "") : filename).font(.headline)
                            if local == nil { Text(now?.artist ?? "").font(.caption) }
                        }.lineLimit(1)
                        Spacer()
                        Button {
                            if let local {
                                if local.isPlaying { local.pause() } else { local.play() }
                                playing = local.isPlaying
                            } else if player.playbackState == .playing { player.pause() } else { player.play() }
                        } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(playing ? "Pause" : "Play")
                        if local == nil {
                            Button { player.skipToNextItem() } label: { Image(systemName: "forward.fill") }
                                .accessibilityLabel("Next")
                        }
                    }.padding().background(.regularMaterial)
                }
        }
        .onAppear {
            reloadLibrary()
        }
        .onReceive(NotificationCenter.default.publisher(for: .MPMediaLibraryDidChange)) { _ in reloadLibrary() }
        .refreshable { reloadLibrary() }
        .onDisappear { if observingPlayer { player.endGeneratingPlaybackNotifications(); observingPlayer = false }; if observingLibrary { MPMediaLibrary.default().endGeneratingLibraryChangeNotifications(); observingLibrary = false } }
        .onChange(of: phase) { value in if value == .active { reloadLibrary(); sync() } }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerNowPlayingItemDidChange)) { _ in sync() }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerPlaybackStateDidChange)) { _ in sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if let local { playing = local.isPlaying }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                var keepAccess = false
                defer { if scoped && !keepAccess { url.stopAccessingSecurityScopedResource() } }
                let next = try AVAudioPlayer(contentsOf: url)
                PlayerService.shared.pauseForAppleLibrary()
                try AVAudioSession.sharedInstance().setCategory(.playback)
                if access == .authorized { player.pause() }
                stopLocal()
                guard next.play() else { throw NSError(domain: "Kumone", code: 1, userInfo: [NSLocalizedDescriptionKey: "The audio file could not be played."]) }
                securityScopedURL = scoped ? url : nil
                keepAccess = true
                local = next; filename = url.deletingPathExtension().lastPathComponent; playing = true
            } catch { if (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription } }
        }
        .alert("Playback", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK") { errorText = nil }
        } message: { Text(errorText ?? "") }

    }

    private func trackRows(_ items: [MPMediaItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { entry in
            Button {
                play(items, entry.element)
            } label: {
                HStack {
                    if let image = entry.element.artwork?.image(at: CGSize(width: 96, height: 96)) {
                        Image(uiImage: image).resizable().frame(width: 44, height: 44).cornerRadius(6)
                    }
                    VStack(alignment: .leading) {
                        Text(entry.element.title ?? "Untitled").foregroundStyle(.primary)
                        Text(entry.element.artist ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func play(_ items: [MPMediaItem], _ start: MPMediaItem) {
        guard !items.isEmpty, access == .authorized else { return }
        stopLocal()
        let queue = items.map(\.kumoneTrack)
        PlayerService.shared.play(tracks: queue, source: .none, startAt: start.kumoneTrack)
        onPlaySelection()
    }

    private func reloadLibrary() {
        access = MPMediaLibrary.authorizationStatus()
        guard access == .authorized else { songs = []; albums = []; playlists = []; now = nil; return }
        if !observingLibrary { MPMediaLibrary.default().beginGeneratingLibraryChangeNotifications(); observingLibrary = true }
        albums = MPMediaQuery.albums().collections ?? []
        if !observingPlayer { player.beginGeneratingPlaybackNotifications(); observingPlayer = true }
        songs = MPMediaQuery.songs().items ?? []
        playlists = MPMediaQuery.playlists().collections?.compactMap { $0 as? MPMediaPlaylist } ?? []
        sync()
    }

    private func sync() {
        guard access == .authorized, local == nil else { return }
        now = player.nowPlayingItem; playing = player.playbackState == .playing
    }

    private func stopLocal() {
        local?.stop()
        local = nil
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        playing = false
    }
}
#endif
