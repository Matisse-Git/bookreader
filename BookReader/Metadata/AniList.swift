import Foundation

/// A manga (or novel) on AniList. Codable so Needs Review can keep its candidates.
struct AniListMedia: Codable, Hashable, Identifiable {
    struct Title: Codable, Hashable {
        var romaji: String?
        var english: String?
        var native: String?
    }
    struct Cover: Codable, Hashable {
        var extraLarge: String?
        var large: String?
        var color: String?
    }
    struct FuzzyDate: Codable, Hashable {
        var year: Int?
    }
    struct StaffConnection: Codable, Hashable {
        var edges: [StaffEdge]?
    }
    struct StaffEdge: Codable, Hashable {
        var role: String?
        var node: StaffNode?
    }
    struct StaffNode: Codable, Hashable {
        var name: StaffName?
    }
    struct StaffName: Codable, Hashable {
        var full: String?
    }

    var id: Int
    var title: Title
    var synonyms: [String]?
    var format: String?
    var status: String?
    var volumes: Int?
    var chapters: Int?
    var startDate: FuzzyDate?
    var coverImage: Cover?
    var genres: [String]?
    var averageScore: Int?
    var isAdult: Bool?
    var description: String?
    var staff: StaffConnection?
    /// How well it matches the file names, 0…1. Filled in locally.
    var confidence: Double?

    var displayTitle: String { title.english ?? title.romaji ?? title.native ?? "Untitled" }

    var allTitles: [String] {
        [title.romaji, title.english, title.native].compactMap { $0 } + (synonyms ?? [])
    }

    var coverURL: URL? { (coverImage?.extraLarge ?? coverImage?.large).flatMap(URL.init(string:)) }

    var authors: [String] {
        var names: [String] = []
        for edge in staff?.edges ?? [] {
            let role = (edge.role ?? "").lowercased()
            guard role.contains("story") || role.contains("art") || role.contains("original") else { continue }
            if let n = edge.node?.name?.full, !names.contains(n) { names.append(n) }
        }
        return names
    }

    var formatLabel: String {
        switch format {
        case "MANGA": "Manga"
        case "NOVEL": "Light novel"
        case "ONE_SHOT": "One-shot"
        default: format?.capitalized ?? "Manga"
        }
    }

    var statusLabel: String { AniListMedia.statusLabel(status) }

    static func statusLabel(_ status: String?) -> String {
        switch status {
        case "FINISHED": "Finished"
        case "RELEASING": "Releasing"
        case "NOT_YET_RELEASED": "Not yet released"
        case "HIATUS": "On hiatus"
        case "CANCELLED": "Cancelled"
        default: ""
        }
    }

    /// "Manga · 2019 · Finished · 8 vols"
    var summaryLine: String {
        var parts = [formatLabel]
        if let y = startDate?.year { parts.append(String(y)) }
        if !statusLabel.isEmpty { parts.append(statusLabel) }
        if let v = volumes { parts.append("\(v) vol\(v == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    var plainDescription: String? {
        guard let description else { return nil }
        let noTags = description.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return noTags.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "’").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AniListViewer: Codable, Hashable {
    struct Avatar: Codable, Hashable { var medium: String? }
    var id: Int
    var name: String
    var avatar: Avatar?
}

struct AniListListEntry: Codable, Hashable {
    var mediaId: Int
    var status: String?
    var progressVolumes: Int?
    var score: Double?
}

enum AniListError: LocalizedError {
    case offline
    case rateLimited(seconds: Int)
    case notSignedIn
    case server(String)

    var errorDescription: String? {
        switch self {
        case .offline: "AniList can’t be reached"
        case .rateLimited: "AniList asked us to slow down. Try again in a minute."
        case .notSignedIn: "Connect your AniList account first"
        case .server(let message): message
        }
    }
}

/// AniList's GraphQL API. Searching needs no account; syncing uses the signed-in token.
actor AniListClient {
    static let shared = AniListClient()

    private let endpoint = URL(string: "https://graphql.anilist.co")!
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    static let mediaFields = """
    id title { romaji english native } synonyms format status volumes chapters startDate { year }
    coverImage { extraLarge large color } genres averageScore isAdult description(asHtml: false)
    staff(perPage: 4, sort: [RELEVANCE]) { edges { role node { name { full } } } }
    """

    private struct Response<T: Decodable>: Decodable {
        struct GQLError: Decodable { var message: String }
        var data: T?
        var errors: [GQLError]?
    }

    func send<T: Decodable>(_ query: String, variables: [String: Any] = [:], token: String? = nil, as type: T.Type) async throws -> T {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AniListError.offline
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            let wait = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            throw AniListError.rateLimited(seconds: wait)
        }
        let decoded: Response<T>
        do {
            decoded = try JSONDecoder().decode(Response<T>.self, from: data)
        } catch {
            throw AniListError.server("AniList sent something unexpected")
        }
        if let value = decoded.data { return value }
        if let message = decoded.errors?.first?.message {
            if message.lowercased().contains("invalid token") || message.lowercased().contains("unauthorized") { throw AniListError.notSignedIn }
            throw AniListError.server(message)
        }
        throw AniListError.server("AniList sent no data")
    }

    /// Retries once when AniList rate-limits, which happens during big imports.
    private func sendRetrying<T: Decodable>(_ query: String, variables: [String: Any] = [:], token: String? = nil, as type: T.Type) async throws -> T {
        do {
            return try await send(query, variables: variables, token: token, as: type)
        } catch AniListError.rateLimited(let seconds) {
            try await Task.sleep(nanoseconds: UInt64(min(max(seconds, 2), 65)) * 1_000_000_000)
            return try await send(query, variables: variables, token: token, as: type)
        }
    }

    // MARK: Metadata

    private struct PageResult: Decodable {
        struct PageBody: Decodable { var media: [AniListMedia] }
        var Page: PageBody
    }

    private struct MediaResult: Decodable { var Media: AniListMedia }

    func search(_ text: String, formats: [String]? = nil) async throws -> [AniListMedia] {
        let query = """
        query ($search: String, $formats: [MediaFormat]) {
          Page(perPage: 10) { media(search: $search, type: MANGA, format_in: $formats, sort: [SEARCH_MATCH]) { \(Self.mediaFields) } }
        }
        """
        var vars: [String: Any] = ["search": text]
        if let formats { vars["formats"] = formats }
        return try await sendRetrying(query, variables: vars, as: PageResult.self).Page.media
    }

    func media(id: Int) async throws -> AniListMedia {
        let query = "query ($id: Int) { Media(id: $id, type: MANGA) { \(Self.mediaFields) } }"
        return try await sendRetrying(query, variables: ["id": id], as: MediaResult.self).Media
    }

    // MARK: Account

    private struct ViewerResult: Decodable { var Viewer: AniListViewer }

    func viewer(token: String) async throws -> AniListViewer {
        let query = "query { Viewer { id name avatar { medium } } }"
        return try await send(query, token: token, as: ViewerResult.self).Viewer
    }

    private struct ListResult: Decodable {
        struct ListCollection: Decodable {
            struct List: Decodable { var entries: [AniListListEntry]? }
            var lists: [List]?
        }
        var MediaListCollection: ListCollection?
    }

    func listEntries(userID: Int, token: String) async throws -> [Int: AniListListEntry] {
        let query = """
        query ($userId: Int) {
          MediaListCollection(userId: $userId, type: MANGA) { lists { entries { mediaId status progressVolumes score(format: POINT_5) } } }
        }
        """
        let result = try await sendRetrying(query, variables: ["userId": userID], token: token, as: ListResult.self)
        var out: [Int: AniListListEntry] = [:]
        for list in result.MediaListCollection?.lists ?? [] {
            for e in list.entries ?? [] { out[e.mediaId] = e }
        }
        return out
    }

    private struct FullListResult: Decodable {
        struct ListCollection: Decodable {
            struct Entry: Decodable {
                var status: String?
                var progressVolumes: Int?
                var media: AniListMedia?
            }
            struct List: Decodable { var entries: [Entry]? }
            var lists: [List]?
            var hasNextChunk: Bool?
        }
        var MediaListCollection: ListCollection?
    }

    /// Every manga on the person's list with what the Library needs to show it (title, cover, volumes).
    func fullList(userID: Int, token: String) async throws -> [ShelfEntry] {
        let query = """
        query ($userId: Int, $chunk: Int) {
          MediaListCollection(userId: $userId, type: MANGA, chunk: $chunk, perChunk: 500) {
            hasNextChunk
            lists { entries { status progressVolumes media {
              id title { romaji english native } synonyms format status volumes chapters startDate { year }
              coverImage { extraLarge large color } genres averageScore isAdult
            } } }
          }
        }
        """
        var out: [ShelfEntry] = []
        var seen: Set<Int> = []
        var chunk = 1
        while chunk <= 20 {
            let result = try await sendRetrying(query, variables: ["userId": userID, "chunk": chunk], token: token, as: FullListResult.self)
            // An entry can be in a custom list too; keep the first.
            for list in result.MediaListCollection?.lists ?? [] {
                for e in list.entries ?? [] {
                    guard let media = e.media, seen.insert(media.id).inserted else { continue }
                    out.append(ShelfEntry(media: media, status: e.status ?? "PLANNING", progressVolumes: e.progressVolumes))
                }
            }
            guard result.MediaListCollection?.hasNextChunk == true else { break }
            chunk += 1
        }
        return out
    }

    private struct SaveResult: Decodable {
        struct Entry: Decodable { var id: Int }
        var SaveMediaListEntry: Entry?
    }

    /// Saves status, volumes read and score (1–5 stars, sent as AniList's raw 0–100 score).
    func save(mediaID: Int, status: String?, volumes: Int?, stars: Int?, isPrivate: Bool, token: String) async throws {
        let query = """
        mutation ($mediaId: Int, $status: MediaListStatus, $progressVolumes: Int, $scoreRaw: Int, $private: Boolean) {
          SaveMediaListEntry(mediaId: $mediaId, status: $status, progressVolumes: $progressVolumes, scoreRaw: $scoreRaw, private: $private) { id }
        }
        """
        var vars: [String: Any] = ["mediaId": mediaID, "private": isPrivate]
        if let status { vars["status"] = status }
        if let volumes { vars["progressVolumes"] = volumes }
        if let stars, stars > 0 { vars["scoreRaw"] = stars * 20 }
        _ = try await sendRetrying(query, variables: vars, token: token, as: SaveResult.self)
    }

    /// "https://anilist.co/manga/105778/…" → 105778
    static func mediaID(fromLink text: String) -> Int? {
        guard let m = text.firstMatch(of: #/anilist\.co/(?:manga|anime)/(\d+)/#) else { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return Int(m.1)
    }
}
