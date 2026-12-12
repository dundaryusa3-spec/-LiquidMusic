#if os(iOS)
import SwiftUI
import MusicKit
import MediaPlayer

struct AppleResult: Identifiable {
    let id: String
    let title: String
    let artist: String
    let durationMS: Int
    let artwork: URL?
    var isrc: String? = nil
    var track: Track? {
        guard let number = Int(id), number > 0 else { return nil }
        return Track(appleID: -number, catalog: id, library: nil, title: title, artist: artist,
                     albumTitle: "", artwork: artwork?.absoluteString, milliseconds: durationMS)
    }
}

enum AppleCatalogLookup {
    // Apple CDN URLs encode the requested artwork dimensions in the final path component.
    static func highResolutionArtwork(_ url: URL?) -> URL? {
        guard let url, let host = url.host?.lowercased(),
              host == "mzstatic.com" || host.hasSuffix(".mzstatic.com"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let path = components.percentEncodedPath
        guard let slash = path.lastIndex(of: "/") else { return url }
        let filename = String(path[path.index(after: slash)...])
        let upgraded = filename.replacingOccurrences(of: "^[0-9]+x[0-9]+", with: "768x768", options: .regularExpression)
        guard upgraded != filename else { return url }
        components.percentEncodedPath = String(path[...slash]) + upgraded
        return components.url ?? url
    }

    private struct Response: Decodable {
        struct Entry: Decodable {
            let trackTimeMillis: Int?
            let trackId: Int?
            let trackName: String?
            let artistName: String?
            let artworkUrl100: URL?
            let isStreamable: Bool?
        }
        let results: [Entry]
    }

    @MainActor private static var nextMusicKitAttempt = Date.distantPast
    @MainActor private static var savedCountry: (code: String, expires: Date)?
    @MainActor private static func countryCode() async -> String {
        if let savedCountry, savedCountry.expires > Date() { return savedCountry.code }
        let code = (try? await MusicDataRequest.currentCountryCode) ?? Locale.current.region?.identifier ?? "TR"
        savedCountry = (code, Date().addingTimeInterval(300))
        return code
    }

    @MainActor static func search(_ term: String) async throws -> [AppleResult] {
        if MusicAuthorization.currentStatus == .authorized, Date() >= nextMusicKitAttempt {
            do {
                var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
                request.limit = 25
                let response = try await request.response()
                return response.songs.map { AppleResult(id: $0.id.rawValue, title: $0.title, artist: $0.artistName, durationMS: Int(($0.duration ?? 0) * 1000),
                                                        artwork: $0.artwork?.url(width: 1280, height: 1280), isrc: $0.isrc) }
            } catch { try Task.checkCancellation(); nextMusicKitAttempt = Date().addingTimeInterval(60) }
        }
        // Resigned builds can lack MusicKit developer-token provisioning.
        // Apple's public store index returns Apple catalog IDs for native playback.
        let country = await countryCode()
        var url = URLComponents(string: "https://itunes.apple.com/search")!
        url.queryItems = ["term": term, "country": country, "media": "music", "entity": "song", "limit": "25"]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await URLSession.shared.data(from: url.url!)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Response.self, from: data).results.compactMap {
            guard $0.isStreamable != false, let id = $0.trackId, let name = $0.trackName else { return nil }
            return AppleResult(id: String(id), title: name, artist: $0.artistName ?? "", durationMS: $0.trackTimeMillis ?? 0, artwork: highResolutionArtwork($0.artworkUrl100))
        }
    }
}

struct AppleCatalogResults: View {
    let query: String
    @State private var results: [AppleResult] = []
    @State private var loading = false
    @State private var starting = false
    @State private var message: String?
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack {
            if term.isEmpty { Spacer(); Label("Search the Apple Music catalog", systemImage: "magnifyingglass"); Spacer() }
            else if loading { Spacer(); ProgressView(); Spacer() }
            else if let message { Spacer(); Text(message).foregroundStyle(.secondary); Spacer() }
            else {
                List(results) { song in
                    Button { start(song) } label: {
                        HStack {
                            AsyncImage(url: song.artwork) { image in image.resizable() } placeholder: { Color.secondary.opacity(0.12) }
                                .frame(width: 46, height: 46).cornerRadius(6)
                            VStack(alignment: .leading) {
                                Text(song.title).foregroundStyle(.primary)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()

                        }
                    }
                }.listStyle(.plain).disabled(starting)
            }
        }
        .task(id: term) {
            let text = term
            results = []; message = nil; loading = !text.isEmpty
            guard !text.isEmpty else { return }
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                let matches = try await AppleCatalogLookup.search(text)
                try Task.checkCancellation()
                results = matches
                if matches.isEmpty { message = "No Apple Music results found." }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            loading = false
        }
    }

    private func start(_ song: AppleResult) {
        guard !starting, let selected = song.track else { return }
        starting = true
        Task { @MainActor in
            defer { starting = false }
            let status = MusicAuthorization.currentStatus == .notDetermined
                ? await MusicAuthorization.request() : MusicAuthorization.currentStatus
            guard status == .authorized else {
                message = "Allow Apple Music access in Settings to play songs."
                return
            }
            let queue = results.compactMap(\.track)
            PlayerService.shared.play(tracks: queue.isEmpty ? [selected] : queue, source: .none, startAt: selected)
            PlayerService.shared.showNowPlaying = true
        }
    }
}
#endif
