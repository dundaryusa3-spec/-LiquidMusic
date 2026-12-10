#if os(iOS)
import SwiftUI

struct ExploreSongs: View {
    private enum Genre: String, CaseIterable {
        case phonk = "Phonk", brazil = "Brazilian Funk", funk = "Funk", english = "English"
        var artists: [String] {
            switch self {
            case .phonk: return ["Kordhell", "INTERWORLD", "DVRST", "MoonDeity"]
            case .brazil: return ["MC Fioti", "Anitta", "DJ Holanda", "MC Kevinho"]
            case .funk: return ["Parliament", "James Brown", "Stevie Wonder", "The Gap Band"]
            case .english: return ["The Weeknd", "Dua Lipa", "Billie Eilish", "Bruno Mars"]
            }
        }
    }

    @State private var genre = Genre.phonk
    @State private var loaded: [Genre: [Track]] = [:]
    @State private var busy = false
    @State private var retry = 0
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Genre.allCases, id: \.self) { item in
                            Button(item.rawValue) { genre = item }
                                .buttonStyle(.chip(isSelected: genre == item))
                        }
                    }.padding(.horizontal, Theme.Layout.contentInset)
                }.padding(.top, 8)
                if let tracks = loaded[genre], !tracks.isEmpty {
                    CardGrid {
                        ForEach(tracks) { song in
                            Button {
                                player.play(tracks: tracks, source: .none, startAt: song)
                                player.showNowPlaying = true
                            } label: {
                                CoverCardBody(coverURL: AppleCatalogLookup.highResolutionArtwork(song.album.picUrl.flatMap(URL.init(string:))), title: song.name, subtitle: song.artistNames)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, Theme.Layout.contentInset)
                } else if busy {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    Button("Reload songs") { retry += 1 }.frame(maxWidth: .infinity, minHeight: 160)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("Explore")
        .task(id: genre.rawValue + String(retry)) {
            let category = genre
            let key = "explore.apple.songs.v1." + category.rawValue
            if loaded[category] == nil, let data = UserDefaults.standard.data(forKey: key),
               let cached = try? JSONDecoder().decode([Track].self, from: data), !cached.isEmpty {
                loaded[category] = cached
            }
            guard loaded[category]?.isEmpty != false else { return }
            busy = true
            let songs = await withTaskGroup(of: (Int, [Track]).self) { group in
                for (index, artist) in category.artists.enumerated() {
                    group.addTask {
                        let found = (try? await AppleCatalogLookup.search(artist)) ?? []
                        let matches = found.filter { $0.artist.localizedCaseInsensitiveContains(artist) }
                        return (index, Array(matches.compactMap(\.track).prefix(6)))
                    }
                }
                var byArtist: [Int: [Track]] = [:]
                for await (index, tracks) in group { byArtist[index] = tracks }
                var seen = Set<Int>()
                return (0..<6).flatMap { rank in category.artists.indices.compactMap { index -> Track? in
                    guard let tracks = byArtist[index], tracks.indices.contains(rank), seen.insert(tracks[rank].id).inserted else { return nil }
                    return tracks[rank]
                } }
            }
            guard !Task.isCancelled, genre == category else { return }
            loaded[category] = songs
            if !songs.isEmpty, let data = try? JSONEncoder().encode(songs) { UserDefaults.standard.set(data, forKey: key) }
            busy = false
        }
    }
}
#endif
