#if os(iOS)
import SwiftUI

@MainActor
final class DeviceLibrary: ObservableObject {
    struct Playlist: Codable, Identifiable {
        let id: UUID
        let name: String
        var tracks: [Track]
    }
    static let shared = DeviceLibrary()
    @Published private(set) var lists: [Playlist] = []
    private let key = "device.kumone.playlists"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) { lists = saved }
    }
    private let favoriteKey = "device.favoriteTracks.v1"

    var favoriteTracks: [Int: Track] {
        guard let data = UserDefaults.standard.data(forKey: favoriteKey),
              let tracks = try? JSONDecoder().decode([Int: Track].self, from: data) else { return [:] }
        return tracks
    }

    func mergeFavorites(_ tracks: [Track]) {
        var saved = favoriteTracks
        for track in tracks { saved[track.id] = track }
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: favoriteKey) }
    }

    func updateFavorite(_ id: Int, liked: Bool, track: Track?) {
        var saved = favoriteTracks
        if !liked { saved.removeValue(forKey: id) }
        else if let track { saved[id] = track }
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: favoriteKey) }
    }
    @discardableResult func create(_ name: String) -> UUID {
        let list = Playlist(id: UUID(), name: name, tracks: [])
        lists.append(list)
        save()
        return list.id
    }
    func add(_ track: Track, to id: UUID) {
        guard let i = lists.firstIndex(where: { $0.id == id }),
              !lists[i].tracks.contains(where: { $0.id == track.id }) else { return }
        lists[i].tracks.append(track)
        save()
    }
    private func save() {
        if let data = try? JSONEncoder().encode(lists) { UserDefaults.standard.set(data, forKey: key) }
    }
}

struct DeviceTrackPage: View {
    let title: String
    let tracks: [Track]
    var body: some View {
        ScrollView { TrackListView(tracks: tracks).padding(.horizontal); PlayerClearanceSpacer() }
            .navigationTitle(title)
    }
}

struct DeviceFavoritesView: View {
    @EnvironmentObject private var account: AccountStore
    @State private var showMusicLibrary = false

    var body: some View {
        let saved = DeviceLibrary.shared.favoriteTracks
        let tracks = account.likedTrackIDs.sorted().compactMap { saved[$0] }.filter(\.isSupportedIOSSource)
        DeviceTrackPage(title: "Liked Songs", tracks: tracks)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showMusicLibrary = true } label: {
                        Label("Music Library", systemImage: "music.note.list")
                    }
                }
            }
            .sheet(isPresented: $showMusicLibrary) {
                AppleLibraryView(onPlaySelection: { showMusicLibrary = false })
            }
    }
}

#endif
