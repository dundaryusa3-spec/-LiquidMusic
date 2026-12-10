#if os(iOS)
import SwiftUI
import Foundation

@MainActor
final class ListeningStats: ObservableObject {
    static let shared = ListeningStats()
    struct Record: Codable {
        var started = Date()
        var seconds: Double = 0
        var plays = 0
        var tracks: Set<Int> = []
        var artists: [String: Double] = [:]
        var days: [String: Double] = [:]
    }
    @Published private(set) var record: Record
    private var data: Record
    private var last: (id: Int, position: Double, uptime: Double)?
    private var counted = false
    private var accumulated: Double = 0
    private var lastSave = ProcessInfo.processInfo.systemUptime
    private let key = "kumone.listeningStats.v1"
    private init() {
        let value = UserDefaults.standard.data(forKey: "kumone.listeningStats.v1").flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
        data = value; record = value
        save()
    }
    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    func sample(_ track: Track?, position: Double, playing: Bool) {
        guard let track, position.isFinite, playing else { last = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        defer { last = (track.id, position, now) }
        guard let previous = last else { return }
        if previous.id != track.id { counted = false; accumulated = 0; return }
        let delta = position - previous.position
        let elapsed = now - previous.uptime
        guard delta > 0, elapsed > 0, elapsed < 3, delta <= elapsed * 2 + 0.2 else { return }
        let amount = min(delta, elapsed)
        data.seconds += amount; accumulated += amount
        data.days[Self.dayKey(Date()), default: 0] += amount
        for artist in track.artists { data.artists[artist.name, default: 0] += amount }
        if !counted && accumulated >= min(10, max(1, track.duration / 2)) {
            data.plays += 1; data.tracks.insert(track.id); counted = true
        }
        if now - lastSave >= 5 { save() }
    }
    func save() {
        if let encoded = try? JSONEncoder().encode(data) { UserDefaults.standard.set(encoded, forKey: key) }
        record = data; lastSave = ProcessInfo.processInfo.systemUptime
    }
}

struct ListeningStatsView: View {
    @ObservedObject private var stats = ListeningStats.shared
    @EnvironmentObject private var account: AccountStore
    private var r: ListeningStats.Record { stats.record }
    private func duration(_ seconds: Double) -> String { "\(Int(seconds) / 3600)h \(Int(seconds) / 60 % 60)m" }
    private var week: [(Date, Double)] {
        (0..<7).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            return (date, r.days[ListeningStats.dayKey(date), default: 0])
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Your listening overview").foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    tile("Listening Time", duration(r.seconds), "headphones")
                    tile("Tracks Played", String(r.plays), "music.note")
                    tile("Liked Songs", String(account.likedTrackIDs.count), "heart")
                    tile("Unique Tracks", String(r.tracks.count), "waveform")
                    tile("Artists Played", String(r.artists.count), "person.2")
                    tile("Member Since", r.started.formatted(.dateTime.month(.abbreviated).day().year().locale(Locale(identifier: "en"))), "calendar")
                }
                Text("Listening Activity").font(.headline)
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(Array(week.enumerated()), id: \.offset) { entry in
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.65))
                                .frame(height: max(3, 100 * entry.element.1 / max(1, week.map { $0.1 }.max() ?? 1)))
                            Text(entry.element.0.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "en")))).font(.caption2)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: 130, alignment: .bottom)
                Text("Top Artists").font(.headline)
                if r.artists.isEmpty { Text("Start listening to see your top artists.").foregroundStyle(.secondary) }
                ForEach(r.artists.sorted { $0.value > $1.value }.prefix(5).map { $0.key }, id: \.self) { name in
                    HStack { Text(name); Spacer(); Text(duration(r.artists[name, default: 0])).foregroundStyle(.secondary) }
                }
                Text("Stats are stored on this device. Member Since is the first recorded Kumone stats date, not your Apple Music subscription date.").font(.caption).foregroundStyle(.secondary)
            }.padding(20).padding(.bottom, 100)
        }.navigationTitle("Stats").onAppear { stats.save() }
    }
    private func tile(_ label: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.55).lineLimit(1)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}
#endif
