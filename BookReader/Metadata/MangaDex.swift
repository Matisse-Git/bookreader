import Foundation

/// MangaDex supplies what AniList doesn't have: a cover for each volume, and how many volumes
/// are out so far for a series that's still releasing. Only titles are sent.
actor MangaDexClient {
    static let shared = MangaDexClient()

    private let base = URL(string: "https://api.mangadex.org")!
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": "BookReader/1.0 (iOS)"]
        return URLSession(configuration: c)
    }()

    private func json(_ path: String, _ items: [URLQueryItem]) async throws -> [String: Any] {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.queryItems = items
        let (data, response) = try await session.data(from: c.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        return obj
    }

    /// The MangaDex id for an AniList entry, found through the AniList link MangaDex stores.
    func findManga(anilistID: Int, titles: [String]) async throws -> String? {
        for title in titles.prefix(2) where !title.isEmpty {
            let obj = try await json("manga", [
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "contentRating[]", value: "safe"),
                URLQueryItem(name: "contentRating[]", value: "suggestive"),
                URLQueryItem(name: "contentRating[]", value: "erotica"),
                URLQueryItem(name: "contentRating[]", value: "pornographic"),
            ])
            let items = obj["data"] as? [[String: Any]] ?? []
            for item in items {
                let attributes = item["attributes"] as? [String: Any]
                if let links = attributes?["links"] as? [String: Any], let al = links["al"] {
                    if "\(al)" == String(anilistID), let id = item["id"] as? String { return id }
                }
            }
        }
        return nil
    }

    /// Volume number → cover URL. Japanese covers win when a volume has several.
    func volumeCovers(mangaID: String) async throws -> [String: String] {
        var out: [String: (url: String, isJapanese: Bool)] = [:]
        var offset = 0
        while offset < 300 {
            let obj = try await json("cover", [
                URLQueryItem(name: "manga[]", value: mangaID),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "order[volume]", value: "asc"),
            ])
            let items = obj["data"] as? [[String: Any]] ?? []
            for item in items {
                guard let a = item["attributes"] as? [String: Any],
                      let file = a["fileName"] as? String,
                      let volume = a["volume"] as? String, let n = Double(volume) else { continue }
                let key = Volume.format(n)
                let japanese = (a["locale"] as? String) == "ja"
                let url = "https://uploads.mangadex.org/covers/\(mangaID)/\(file).512.jpg"
                if out[key] == nil || (japanese && out[key]?.isJapanese == false) {
                    out[key] = (url, japanese)
                }
            }
            let total = obj["total"] as? Int ?? 0
            offset += 100
            if offset >= total { break }
        }
        return out.mapValues(\.url)
    }

    /// Highest whole volume number with a cover: the volumes out so far.
    static func volumesOut(_ covers: [String: String]) -> Int? {
        covers.keys.compactMap { Double($0) }.filter { $0.rounded() == $0 }.map { Int($0) }.max()
    }
}
