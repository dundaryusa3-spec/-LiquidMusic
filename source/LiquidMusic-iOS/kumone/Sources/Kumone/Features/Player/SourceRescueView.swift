#if os(iOS)
import SwiftUI

struct SourceRescueView: View {
    @ObservedObject var player: PlayerService
    let rescue: PlayerService.SourceRescue
    @State private var matches: [PlayerService.RescueMatch]?
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(rescue.track.name).font(.headline)
                    Text(rescue.track.artistNames).foregroundStyle(.secondary)
                    if rescue.appleAccessFailure {
                        Text("Apple Music could not authorize playback in SosyMix.")
                            .font(.subheadline)
                        Text("Open the same recording in Apple Music, or find another source to keep listening in SosyMix.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if rescue.sourceNetworkRefusal {
                        Text("NetEase Cloud Music declined this playback request for the current network.")
                            .font(.subheadline)
                        Text("Try again later or choose a matching recording from another source.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if rescue.sourceRequiresAccount {
                        Text("NetEase requires an account for this recording. Try another source to keep listening without signing in.")
                            .font(.subheadline)
                    }
                    if let reason = rescue.reason {
                        DisclosureGroup("Error details") {
                            Text(reason).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    if let url = rescue.appleMusicURL {
                        Link("Open in Apple Music", destination: url)
                    }
                    Button("Retry") { player.retrySource() }
                    Button("Find another source") {
                        searching = true
                        Task {
                            matches = await player.findRescueMatches(for: rescue)
                            searching = false
                        }
                    }
                    .disabled(searching)
                    if searching { ProgressView("Looking for another source…") }
                    Button("Skip") { player.skipRescueTrack() }
                }
                if let matches {
                    if matches.isEmpty {
                        Text("No alternative sources found. Your queue is still available.")
                    } else {
                        let reliable = matches.filter(\.verified)
                        let possible = matches.filter { !$0.verified }
                        if !reliable.isEmpty {
                            Section("Matching recordings") {
                                ForEach(reliable) { match in matchButton(match) }
                            }
                        }
                        if !possible.isEmpty {
                            Section("Possible matches") {
                                ForEach(possible) { match in matchButton(match) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Source Rescue")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func matchButton(_ match: PlayerService.RescueMatch) -> some View {
        Button {
            player.selectRescueMatch(match, for: rescue)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(match.track.name)
                Text("\(match.track.artistNames) · \(match.source)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(match.verified ? "Resume from saved position" : "Play from the beginning")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif
