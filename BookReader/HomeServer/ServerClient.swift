import Foundation

struct ServerError: LocalizedError {
    var message: String
    var status: Int = 0
    var errorDescription: String? { message }

    static let unreachable = ServerError(message: "The server can’t be reached.")
}

// MARK: - What the server sends

struct ServerInfo: Decodable {
    var id: String
    var name: String
    var version: String
    var ready: Bool?
}

struct PairResponse: Decodable {
    struct User: Decodable { var id: Int; var name: String }
    struct Server: Decodable { var id: String; var name: String; var version: String }
    var key: String
    var deviceId: Int
    var user: User
    var server: Server
}

struct MeResponse: Decodable {
    struct Server: Decodable {
        var id: String
        var name: String
        var version: String
        var updateAvailable: String?
        var lan: [String]
        var tailscale: String?
        var root: String?
    }
    var deviceId: Int
    var deviceName: String
    var server: Server
}

struct SyncPayload: Decodable {
    struct Library: Decodable { var id: Int; var name: String; var deleted: Bool }
    struct Candidate: Decodable {
        var id: Int
        var title: AniListMedia.Title
        var cover: String?
        var format: String?
        var year: Int?
        var volumes: Int?
        var status: String?
        var score: Double?
    }
    struct Series: Decodable {
        var id: Int
        var libraryId: Int
        var title: String
        var folderName: String
        var kind: String
        var hidden: Bool
        var deleted: Bool
        var mergedInto: Int?
        var anilistId: Int?
        var anilist: AniListMedia?
        var matchState: String
        var candidates: [Candidate]?
        var added: Int64
        var updated: Int64
        var titleEdited: Bool
    }
    struct Volume: Decodable {
        var id: Int
        var seriesId: Int
        var name: String
        var format: String
        var number: Double?
        var issueYear: Int?
        var issueNumber: Int?
        var title: String?
        var pageCount: Int
        var size: Int64
        var added: Int64
        var deleted: Bool
        var error: String?
        var version: Int
    }
    struct Progress: Decodable {
        var volumeId: Int
        var page: Int
        var pageCount: Int
        var finished: Bool
        var updated: Int64
        var device: String?
    }
    struct SeriesState: Decodable {
        var seriesId: Int
        var status: String?
        var score: Double?
        var readingMode: String?
        var updated: Int64
    }
    struct Bookmark: Decodable {
        var id: String
        var volumeId: Int
        var page: Int
        var deleted: Bool
    }
    struct Session: Decodable {
        var id: String
        var volumeId: Int
        var device: String?
        var started: Int64
        var ended: Int64
        var pages: Int
    }

    var seq: Int
    var full: Bool
    var libraries: [Library]
    var series: [Series]
    var volumes: [Volume]
    var progress: [Progress]
    var seriesState: [SeriesState]
    var bookmarks: [Bookmark]
    var sessions: [Session]
    /// AniList entries hidden from the Library ("Don't Show in Library"). Servers before 0.1.3 don't send it.
    var anilistHidden: [HiddenEntry]?

    struct HiddenEntry: Decodable {
        var mediaId: Int
        var hidden: Bool
    }
}

/// A line from /api/v1/events.
struct ServerEvent: Decodable {
    var type: String
    var seq: Int?
    var volumeId: Int?
    var page: Int?
    var device: String?
    var deviceId: Int?
}

struct ProgressReply: Decodable {
    struct P: Decodable { var page: Int; var finished: Bool; var updated: Int64; var device: String? }
    var accepted: Bool
    var progress: P?
}

struct UploadReply: Decodable {
    var ok: Bool
    var path: String
}

// MARK: - Client

/// One BookReader Server reached at one address. Every request carries the device key.
struct ServerClient: Sendable {
    let base: URL
    let key: String

    /// "192.168.1.2:7878", "gaming-desktop.tail08abcc.ts.net:7878" or a full URL → http://host:port.
    static func url(for address: String) -> URL? {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return nil }
        if !a.contains("://") { a = "http://" + a }
        guard var c = URLComponents(string: a), let host = c.host, !host.isEmpty else { return nil }
        if c.port == nil && c.scheme == "http" { c.port = 7878 }
        c.path = ""
        c.query = nil
        return c.url
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private static let decoder = JSONDecoder()

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: Any? = nil, timeout: TimeInterval = 20) -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!, timeoutInterval: timeout)
        r.httpMethod = method
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    static func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw ServerError.unreachable }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ServerError(message: msg ?? "The server answered \(http.statusCode).", status: http.statusCode)
        }
    }

    func send<T: Decodable>(_ r: URLRequest, as: T.Type) async throws -> T {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await Self.session.data(for: r)
        } catch {
            throw ServerError(message: (error as NSError).localizedDescription)
        }
        try Self.check(data, response)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw ServerError(message: "The server sent something this version of BookReader doesn’t understand. Update the app or the server.")
        }
    }

    func send(_ r: URLRequest) async throws {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await Self.session.data(for: r)
        } catch {
            throw ServerError(message: (error as NSError).localizedDescription)
        }
        try Self.check(data, response)
    }

    // MARK: Calls

    func info(timeout: TimeInterval = 4) async throws -> ServerInfo {
        try await send(request("api/v1/info", timeout: timeout), as: ServerInfo.self)
    }

    func pair(code: String, name: String, kind: String) async throws -> PairResponse {
        try await send(request("api/v1/pair", method: "POST", json: ["code": code, "name": name, "kind": kind]), as: PairResponse.self)
    }

    func me() async throws -> MeResponse {
        try await send(request("api/v1/me"), as: MeResponse.self)
    }

    func sync(since: Int) async throws -> SyncPayload {
        try await send(request("api/v1/sync", query: [URLQueryItem(name: "since", value: String(since))], timeout: 60), as: SyncPayload.self)
    }

    func putProgress(volume: Int, page: Int, pageCount: Int, finished: Bool, updated: Int64) async throws -> ProgressReply {
        try await send(request("api/v1/progress/\(volume)", method: "PUT",
                               json: ["page": page, "pageCount": pageCount, "finished": finished, "updated": updated]), as: ProgressReply.self)
    }

    func putState(series: Int, status: String?, score: Double?, readingMode: String?, updated: Int64) async throws {
        try await send(request("api/v1/series/\(series)/state", method: "PUT", json: [
            "status": status as Any? ?? NSNull(), "score": score as Any? ?? NSNull(),
            "readingMode": readingMode as Any? ?? NSNull(), "updated": updated,
        ]))
    }

    func putHidden(mediaID: Int, hidden: Bool) async throws {
        try await send(request("api/v1/anilist/hidden/\(mediaID)", method: "PUT", json: ["hidden": hidden]))
    }

    func putBookmark(id: String, volume: Int, page: Int, deleted: Bool, updated: Int64) async throws {
        try await send(request("api/v1/bookmarks/\(id)", method: "PUT",
                               json: ["volumeId": volume, "page": page, "deleted": deleted, "updated": updated, "created": updated]))
    }

    func postSessions(_ list: [[String: Any]]) async throws {
        var r = request("api/v1/sessions", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: list)
        try await send(r)
    }

    func editSeries(_ id: Int, _ body: [String: Any]) async throws {
        try await send(request("api/v1/series/\(id)", method: "PATCH", json: body))
    }

    func editVolume(_ id: Int, number: Double?) async throws {
        let body: [String: Any] = if let number { ["number": number] } else { ["clearNumber": true] }
        try await send(request("api/v1/volumes/\(id)", method: "PATCH", json: body))
    }

    func merge(_ id: Int, into: Int) async throws {
        try await send(request("api/v1/series/\(id)/merge", method: "POST", json: ["into": into]))
    }

    func hide(_ id: Int) async throws {
        try await send(request("api/v1/series/\(id)/hide", method: "POST"))
    }

    func deleteFromPC(_ id: Int) async throws {
        try await send(request("api/v1/series/\(id)/delete-from-pc", method: "POST", timeout: 150))
    }

    func connectAniList(token: String) async throws {
        try await send(request("api/v1/anilist", method: "POST", json: ["token": token]))
    }

    func disconnectAniList() async throws {
        try await send(request("api/v1/anilist", method: "DELETE"))
    }

    func pageURL(volume: Int, page: Int) -> URL {
        base.appendingPathComponent("api/v1/volumes/\(volume)/pages/\(page)")
    }

    func coverURL(volume: Int) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("api/v1/volumes/\(volume)/cover"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "key", value: key)]
        return c.url!
    }

    /// Fetches one page. Safe to call from any thread; blocks until it arrives (used by the reader's page source).
    func pageDataBlocking(volume: Int, page: Int, timeout: TimeInterval = 30) -> Data? {
        var r = URLRequest(url: pageURL(volume: volume, page: page), timeoutInterval: timeout)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        var out: Data?
        let task = Self.session.dataTask(with: r) { data, response, _ in
            if let data, let http = response as? HTTPURLResponse, http.statusCode == 200 { out = data }
            done.signal()
        }
        task.resume()
        _ = done.wait(timeout: .now() + timeout + 2)
        return out
    }

    /// Live changes. Ends when the connection drops.
    func events() -> AsyncThrowingStream<ServerEvent, Error> {
        let r = request("api/v1/events", timeout: 3600)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await Self.session.bytes(for: r)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ServerError.unreachable }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if let e = try? Self.decoder.decode(ServerEvent.self, from: Data(json.utf8)) { continuation.yield(e) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Sends a file to <book folder>\<library>\<series>\. `progress` gets 0…1.
    func upload(file: URL, library: String, series: String, filename: String, progress: @escaping @Sendable (Double) -> Void) async throws -> UploadReply {
        var r = request("api/v1/upload", method: "POST", query: [
            URLQueryItem(name: "library", value: library), URLQueryItem(name: "series", value: series), URLQueryItem(name: "filename", value: filename),
        ], timeout: 3600)
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = UploadProgress(progress)
        let (data, response) = try await Self.session.upload(for: r, fromFile: file, delegate: delegate)
        try Self.check(data, response)
        return try Self.decoder.decode(UploadReply.self, from: data)
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

/// The client currently in use, readable from any thread (the reader's page source runs off the main thread).
final class ClientBox: @unchecked Sendable {
    static let shared = ClientBox()
    private let lock = NSLock()
    private var _client: ServerClient?

    var client: ServerClient? {
        get { lock.lock(); defer { lock.unlock() }; return _client }
        set { lock.lock(); _client = newValue; lock.unlock() }
    }
}

extension Date {
    var ms: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
    init(ms: Int64) { self.init(timeIntervalSince1970: Double(ms) / 1000) }
}

/// What the pairing QR code holds: bookreader://pair?v=1&id=…&name=…&code=123456&lan=192.168.1.20:7878&ts=pc.tailnet.ts.net:7878
struct PairLink: Equatable, Identifiable {
    var serverID: String
    var name: String
    var code: String
    var lan: [String]
    var tailscale: String?
    var id: String { serverID + code }

    init?(url: URL) {
        guard url.scheme == "bookreader", url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let code = value("code") else { return nil }
        serverID = value("id") ?? ""
        name = value("name") ?? "Home Server"
        self.code = code
        lan = items.filter { $0.name == "lan" }.compactMap(\.value).flatMap { $0.split(separator: ",").map(String.init) }
        tailscale = value("ts")
    }

    init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    /// Home addresses first, then Tailscale.
    var addresses: [String] { lan + (tailscale.map { [$0] } ?? []) }
}
