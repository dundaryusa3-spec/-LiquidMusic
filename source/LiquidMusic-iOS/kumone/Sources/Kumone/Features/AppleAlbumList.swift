#if os(iOS)
import SwiftUI
import MediaPlayer

extension MPMediaItem {
    var kumoneTrack: Track {
        let catalog = playbackStoreID
        let valid = Int(catalog).map { $0 > 0 } == true
        let localID = -Int(persistentID & 0x3fff_ffff_ffff_ffff) - 0x4000_0000_0000_0000
        return Track(appleID: valid ? -(Int(catalog) ?? 1) : localID, catalog: valid ? catalog : nil,
                     library: persistentID, title: title ?? "Untitled", artist: artist ?? "",
                     albumTitle: albumTitle ?? "", artwork: "kumone-artwork://library/\(persistentID)",
                     milliseconds: Int(playbackDuration * 1000))
    }

    static func libraryItem(_ id: UInt64) -> MPMediaItem? {
        let q = MPMediaQuery.songs()
        q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id), forProperty: MPMediaItemPropertyPersistentID))
        return q.items?.first
    }
}

struct AppleAlbumList: View {
    let albums: [MPMediaItemCollection]
    let onPlay: ([MPMediaItem], MPMediaItem) -> Void
    @State private var search = ""
    private var visible: [MPMediaItemCollection] {
        guard !search.isEmpty else { return albums }
        return albums.filter {
            let item = $0.representativeItem
            return [item?.albumTitle, item?.albumArtist, item?.artist].compactMap { $0 }
                .joined(separator: " ").localizedCaseInsensitiveContains(search)
        }
    }
    var body: some View {
        List {
            if albums.isEmpty { Text("No albums were found in your music library.") }
            ForEach(visible, id: \.persistentID) { album in
                NavigationLink {
                    AppleAlbumDetail(album: album, onPlay: onPlay)
                } label: {
                    HStack {
                        AppleAlbumCover(item: album.representativeItem, size: 48)
                        VStack(alignment: .leading) {
                            Text(album.representativeItem?.albumTitle ?? "Untitled Album")
                            Text(album.representativeItem?.albumArtist ?? album.representativeItem?.artist ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("My Albums").searchable(text: $search, prompt: "Album or artist")
    }
}

private struct AppleAlbumCover: View {
    let item: MPMediaItem?
    let size: CGFloat
    var body: some View {
        Group {
            if let cover = item?.artwork?.image(at: CGSize(width: size * 2, height: size * 2)) {
                Image(uiImage: cover).resizable().scaledToFill()
            } else { Image(systemName: "opticaldisc").resizable().scaledToFit().padding(6).foregroundStyle(.secondary) }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

private struct AppleAlbumDetail: View {
    let album: MPMediaItemCollection
    let onPlay: ([MPMediaItem], MPMediaItem) -> Void
    private var tracks: [MPMediaItem] {
        album.items.enumerated().sorted {
            ($0.element.discNumber, $0.element.albumTrackNumber, $0.offset)
                < ($1.element.discNumber, $1.element.albumTrackNumber, $1.offset)
        }.map(\.element)
    }
    var body: some View {
        let queue = tracks
        List {
            HStack {
                AppleAlbumCover(item: album.representativeItem, size: 96)
                VStack(alignment: .leading, spacing: 6) {
                    Text(album.representativeItem?.albumTitle ?? "Untitled Album").font(.headline)
                    Text(album.representativeItem?.albumArtist ?? album.representativeItem?.artist ?? "")
                    Text("\(queue.count) songs").foregroundStyle(.secondary)
                }
            }
            Button { if let first = queue.first { onPlay(queue, first) } } label: { Label("Play All", systemImage: "play.fill") }
            ForEach(queue, id: \.persistentID) { item in
                Button { onPlay(queue, item) } label: {
                    HStack {
                        Text(String(item.albumTrackNumber)).foregroundStyle(.secondary)
                        Text(item.title ?? "Untitled").foregroundStyle(.primary)
                    }
                }
            }
        }.navigationTitle("Album").navigationBarTitleDisplayMode(.inline)
    }
}
#endif
