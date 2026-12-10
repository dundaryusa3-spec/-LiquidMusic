#if os(iOS)
import Foundation

/// Keeps catalog identifiers only. Audio and subscription availability stay with Apple.
actor AppleMatchCache {
    static let shared = AppleMatchCache()
    private struct Entry: Codable {
        let id: String
        let date: Date
    }
    private let defaultsKey = "kumone.apple.verifiedMatches.v1"
    private var entries: [String: Entry]
    private var running: [String: Task<String?, Error>] = [:]

    init() {
        let data = UserDefaults.standard.data(forKey: defaultsKey) ?? Data()
        entries = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    private func key(_ track: Track) -> String {
        [Locale.current.region?.identifier ?? "", String(track.id), track.name, track.artistNames, String(track.durationMS)].joined(separator: "|")
    }

    func forget(_ track: Track) {
        entries.removeValue(forKey: key(track))
        save()
    }

    func match(_ track: Track) async throws -> String? {
        let k = key(track)
        if let entry = entries[k], Date().timeIntervalSince(entry.date) < 7 * 86400 { return entry.id }
        if let task = running[k] { return try await task.value }
        let task = Task<String?, Error> {
            let results = try await AppleCatalogLookup.search(AudioSourceTrackMatcher.keyword(for: track))
            return results.first {
                AudioSourceTrackMatcher.matches(track: track, title: $0.title, artist: $0.artist, durationMS: $0.durationMS)
            }?.id
        }
        running[k] = task
        defer { running[k] = nil }
        let id = try await task.value
        if let id {
            entries[k] = Entry(id: id, date: Date())
            if entries.count > 256, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key {
                entries.removeValue(forKey: oldest)
            }
            save()
        }
        return id
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
}
#endif
