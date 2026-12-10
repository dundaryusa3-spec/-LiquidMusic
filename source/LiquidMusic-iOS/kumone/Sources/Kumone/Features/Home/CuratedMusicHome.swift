#if os(iOS)
import SwiftUI

struct CuratedMusicHome: View {
    private struct Pick: Identifiable {
        let title: String
        let artist: String
        var id: String { artist + "|" + title }
        init(_ title: String, _ artist: String) { self.title = title; self.artist = artist }
    }
    private struct Row: Identifiable {
        let name: String
        let picks: [Pick]
        var id: String { name }
    }
    private static let rows: [Row] = [
        Row(name: "Phonk", picks: [.init("METAMORPHOSIS", "INTERWORLD"), .init("Murder In My Mind", "Kordhell"), .init("NEON BLADE", "MoonDeity"), .init("Close Eyes", "DVRST")]),
        Row(name: "Brazilian Funk", picks: [.init("MONTAGEM CORAL", "DJ HOLANDA"), .init("TOMA TOMA VAPO VAPO", "Zé Felipe"), .init("Vai Malandra", "Anitta"), .init("Bum Bum Tam Tam", "MC Fioti")]),
        Row(name: "Funk Classics", picks: [.init("Superstition", "Stevie Wonder"), .init("Give Up the Funk", "Parliament"), .init("Get Up Offa That Thing", "James Brown")]),
        Row(name: "English Music", picks: [.init("Starboy", "The Weeknd"), .init("Levitating", "Dua Lipa"), .init("bad guy", "Billie Eilish"), .init("Blinding Lights", "The Weeknd")])
    ]
    @EnvironmentObject private var player: PlayerService
    @State private var tracks: [String: Track] = [:]
    @State private var busy: String?
    @State private var message: String?
    @State private var retry = 0
    @State private var selection: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                ForEach(Self.rows) { row in
                    Shelf(title: LocalizedStringKey(row.name), rowHeight: Theme.Layout.coverShelfHeight) {
                        ForEach(row.picks) { pick in
                            Button {
                                selection = pick.id
                                Task { await play(pick, row: row) }
                            } label: {
                                CoverCardBody(coverURL: tracks[pick.id]?.album.picUrl?.resizedImageURL(384),
                                              title: pick.title, subtitle: pick.artist)
                                    .overlay { if busy == pick.id { ProgressView() } }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                PlayerClearanceSpacer()
            }.padding(.top, Theme.Layout.pageTopPadding)
        }
        .navigationTitle("Home")
        .refreshable { retry += 1 }
        .task(id: retry) {
            if tracks.isEmpty, let data = UserDefaults.standard.data(forKey: "home.curated.tracks"),
               let saved = try? JSONDecoder().decode([String: Track].self, from: data) { tracks = saved }
            for row in Self.rows {
                await withTaskGroup(of: (String, Track?).self) { group in
                    for pick in row.picks where tracks[pick.id] == nil {
                        group.addTask { (pick.id, await Self.find(pick)) }
                    }
                    for await (id, track) in group {
                        if !Task.isCancelled, let track { tracks[id] = track }
                    }
                }
                if Task.isCancelled { return }
            }
            if let data = try? JSONEncoder().encode(tracks) { UserDefaults.standard.set(data, forKey: "home.curated.tracks") }
        }
        .alert("Playback", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    private static func find(_ pick: Pick) async -> Track? {
        let results = try? await MusicAPI.search(pick.title + " " + pick.artist, type: .songs, limit: 12)
        return results?.songs?.first { item in
            item.name.localizedCaseInsensitiveContains(pick.title)
                && item.artists.contains { $0.name.localizedCaseInsensitiveCompare(pick.artist) == .orderedSame }
        }
    }

    private func play(_ pick: Pick, row: Row) async {
        busy = pick.id
        var track = tracks[pick.id]
        if track == nil { track = await Self.find(pick) }
        guard selection == pick.id else { return }
        busy = nil
        guard let track else { message = "This recording is unavailable from the Kumone source. Search for the song in Apple Music."; return }
        tracks[pick.id] = track
        player.play(tracks: row.picks.compactMap { tracks[$0.id] }, source: .none, startAt: track)
    }
}
#endif
