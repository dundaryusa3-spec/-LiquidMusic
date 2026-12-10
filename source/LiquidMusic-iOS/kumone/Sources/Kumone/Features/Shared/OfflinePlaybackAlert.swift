import SwiftUI

struct OfflinePlaybackAlert: ViewModifier {
    @ObservedObject var player: PlayerService
    let onDownloads: () -> Void
    var enabled = true

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { enabled && player.offlineIssue != nil }, set: {
            if enabled && !$0 { player.offlineIssue = nil }
        }), presenting: enabled ? player.offlineIssue : nil) { issue in
            if issue.kind == .missingTrack {
                Button("Play Next Offline Song") { player.playNextAvailableOffline() }
            }
            Button("View Downloads") { player.offlineIssue = nil; onDownloads() }
            Button("Cancel", role: .cancel) { player.offlineIssue = nil }
        } message: { issue in
            if let name = issue.trackName {
                Text("《\(name)》尚未下载。连接网络后可重试，或播放队列里已下载的歌曲。")
            } else {
                Text("No songs in this queue are available offline. Reconnect to continue, or open Downloads to choose another song.")
            }
        }
    }

    private var title: String {
        player.offlineIssue?.kind == .emptyQueue ? String(localized: "暂无离线歌曲") : String(localized: "歌曲暂不可离线播放")
    }
}
