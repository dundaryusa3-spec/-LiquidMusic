#if os(iOS)
import Foundation

enum CommonsAudioCatalog {
    struct Recording: Identifiable {
        let id: Int
        let title: String
        let artist: String
        let license: String
        let audio: URL

        var track: Track { Track(commonsPageID: id, audio: audio, title: title, artist: artist) }
        var attribution: URL { URL(string: "https://commons.wikimedia.org/wiki/Special:Redirect/page/\(id)")! }
    }

    private struct Response: Decodable {
        struct Query: Decodable { let pages: [Page] }
        struct Page: Decodable {
            let pageid: Int
            let title: String
            let index: Int?
            let imageinfo: [Media]?
        }
        struct Media: Decodable {
            struct Field: Decodable { let value: String }
            let url: URL
            let mime: String?
            let extmetadata: [String: Field]?
        }
        let query: Query?
    }

    static func isPlayableURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "upload.wikimedia.org" &&
            url.user == nil && url.password == nil && url.port == nil &&
            url.path.hasPrefix("/wikipedia/commons/") && url.pathExtension.lowercased() == "mp3"
    }

    static func search(_ query: String) async throws -> [Recording] {
        var url = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = "filetype:audio filemime:audio/mpeg " + (terms.isEmpty ? "music" : terms)
        url.queryItems = [
            .init(name: "action", value: "query"), .init(name: "generator", value: "search"),
            .init(name: "gsrsearch", value: search), .init(name: "gsrnamespace", value: "6"),
            .init(name: "gsrlimit", value: "30"), .init(name: "prop", value: "imageinfo"),
            .init(name: "iiprop", value: "url|mime|extmetadata"),
            .init(name: "iiextmetadatafilter", value: "LicenseShortName|Artist|ObjectName"),
            .init(name: "format", value: "json"), .init(name: "formatversion", value: "2")
        ]
        guard let target = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: target, timeoutInterval: 15)
        request.setValue("SosyMix/0.3.38 (https://github.com/dundaryusa3-spec/-LiquidMusic)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let pages = try JSONDecoder().decode(Response.self, from: data).query?.pages ?? []
        return pages.sorted { ($0.index ?? .max) < ($1.index ?? .max) }.compactMap { page in
            guard page.pageid > 0, let media = page.imageinfo?.first, media.mime == "audio/mpeg",
                  isPlayableURL(media.url), let license = plainText(media.extmetadata?["LicenseShortName"]?.value),
                  !license.isEmpty else { return nil }
            let title = plainText(media.extmetadata?["ObjectName"]?.value)
                ?? String(page.title.dropFirst("File:".count).dropLast(".mp3".count))
            let artist = plainText(media.extmetadata?["Artist"]?.value) ?? "Wikimedia Commons"
            return Recording(id: page.pageid, title: title, artist: artist, license: license, audio: media.url)
        }
    }

    private static func plainText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
#endif
