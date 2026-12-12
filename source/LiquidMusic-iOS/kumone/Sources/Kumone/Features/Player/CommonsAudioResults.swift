#if os(iOS)
import SwiftUI

struct CommonsAudioResults: View {
    var query = ""
    @State private var recordings: [CommonsAudioCatalog.Recording] = []
    @State private var loading = false
    @State private var failed = false
    @State private var reload = 0

    var body: some View {
        List {
            if loading {
                ProgressView("Loading music…")
            } else if failed {
                Button("Try again") { reload += 1 }
            } else if recordings.isEmpty {
                Text("No playable recordings found.")
            }
            ForEach(recordings) { recording in
                HStack {
                    Button {
                        let player = PlayerService.shared
                        player.play(tracks: recordings.map(\.track), source: .none, startAt: recording.track)
                        player.showNowPlaying = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recording.title).foregroundStyle(.primary)
                            Text("\(recording.artist) · \(recording.license)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                    Link(destination: recording.attribution) { Image(systemName: "info.circle") }
                        .accessibilityLabel("Source and license")
                        .buttonStyle(.borderless)
                }
            }
            PlayerClearanceSpacer()
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .task(id: "\(reload):\(query)") {
            recordings = []
            failed = false
            loading = true
            do {
                try await Task.sleep(for: .milliseconds(300))
                let matches = try await CommonsAudioCatalog.search(query)
                try Task.checkCancellation()
                recordings = matches
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            loading = false
        }
    }
}
#endif
