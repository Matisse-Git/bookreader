import Foundation

struct OPDSEntry: Identifiable, Hashable {
    var id: String
    var title: String
    var author: String?
    var summary: String?
    var navigationURL: URL?
    var acquisitionURL: URL?
    var acquisitionType: String?
    var thumbnailURL: URL?
    var isBook: Bool { acquisitionURL != nil }
}

struct OPDSFeed {
    var title: String
    var entries: [OPDSEntry]
    var nextURL: URL?
}

enum OPDSError: LocalizedError {
    case unauthorized, notOPDS, offline, http(Int)
    /// The connection failed; carries the system's reason, which says more than "offline".
    case network(String)
    var errorDescription: String? {
        switch self {
        case .unauthorized: "The username or password is wrong."
        case .notOPDS: "That address doesn’t serve an OPDS catalogue."
        case .offline: "The server can’t be reached. Check the address and that you’re on the same network."
        case .http(let code): "The server answered with error \(code)."
        case .network(let reason): "The server can’t be reached: \(reason)"
        }
    }
}

/// Reads OPDS 1.x catalogues (Komga, Kavita, Calibre and others) with basic auth.
struct OPDSClient {
    var username: String
    var password: String

    /// Komga's catalogue lives under /opds/v1.2/catalog; other servers give the full address.
    static func catalogURL(for address: String, kind: ServerKind) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http") {
            // "host:25600" is almost always a plain-http home server; a bare name is usually behind https.
            let hasPort = text.split(separator: "/").first?.contains(":") ?? false
            text = (hasPort ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        if kind == .komga && !text.contains("/opds") { text += "/opds/v1.2/catalog" }
        return URL(string: text)
    }

    private var session: URLSession {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }

    func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        if !username.isEmpty {
            let token = Data("\(username):\(password)".utf8).base64EncodedString()
            r.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        r.setValue("application/atom+xml, application/xml, */*", forHTTPHeaderField: "Accept")
        return r
    }

    func data(_ url: URL) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request(url))
        } catch {
            throw OPDSError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw OPDSError.unauthorized }
            if http.statusCode >= 400 { throw OPDSError.http(http.statusCode) }
        }
        return data
    }

    func feed(_ url: URL) async throws -> OPDSFeed {
        let data = try await data(url)
        guard let feed = OPDSParser(base: url).parse(data) else { throw OPDSError.notOPDS }
        return feed
    }

    /// Downloads a book into Documents and returns where it landed.
    func download(_ entry: OPDSEntry) async throws -> URL {
        guard let url = entry.acquisitionURL else { throw OPDSError.notOPDS }
        let temp: URL
        let response: URLResponse
        do {
            (temp, response) = try await session.download(for: request(url))
        } catch {
            throw OPDSError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 { throw OPDSError.http(http.statusCode) }
        var name = response.suggestedFilename ?? entry.title
        if (name as NSString).pathExtension.isEmpty {
            name += "." + Self.fileExtension(for: entry.acquisitionType ?? response.mimeType ?? "")
        }
        let dest = AppPaths.uniqueDestination(for: name.replacingOccurrences(of: "/", with: "-"))
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }

    static func fileExtension(for mime: String) -> String {
        let m = mime.lowercased()
        if m.contains("pdf") { return "pdf" }
        if m.contains("epub") { return "epub" }
        if m.contains("rar") { return "cbr" }
        return "cbz"
    }
}

/// Atom feed parser that keeps only what browsing needs.
final class OPDSParser: NSObject, XMLParserDelegate {
    private let base: URL
    private var title = ""
    private var entries: [OPDSEntry] = []
    private var next: URL?
    private var current: OPDSEntry?
    private var text = ""
    private var inAuthor = false
    private var sawFeed = false

    init(base: URL) { self.base = base }

    func parse(_ data: Data) -> OPDSFeed? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        guard parser.parse(), sawFeed else { return nil }
        return OPDSFeed(title: title, entries: entries, nextURL: next)
    }

    private func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let name = local(elementName)
        text = ""
        switch name {
        case "feed": sawFeed = true
        case "entry": current = OPDSEntry(id: UUID().uuidString, title: "")
        case "author": inAuthor = true
        case "link":
            let rel = attributes["rel"] ?? ""
            let type = attributes["type"] ?? ""
            guard let href = attributes["href"], let url = URL(string: href, relativeTo: base)?.absoluteURL else { return }
            if current == nil {
                if rel == "next" { next = url }
                return
            }
            if rel.hasPrefix("http://opds-spec.org/acquisition") {
                if current?.acquisitionURL == nil || type.contains("zip") || type.contains("cbz") {
                    current?.acquisitionURL = url
                    current?.acquisitionType = type
                }
            } else if rel == "http://opds-spec.org/image/thumbnail" || rel == "x-stanza-cover-image-thumbnail" {
                current?.thumbnailURL = url
            } else if rel == "http://opds-spec.org/image" || rel == "x-stanza-cover-image" {
                if current?.thumbnailURL == nil { current?.thumbnailURL = url }
            } else if type.contains("atom+xml") || rel == "subsection" || rel.contains("sort/") {
                if current?.navigationURL == nil { current?.navigationURL = url }
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = local(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title":
            if current != nil { current?.title = value } else if title.isEmpty { title = value }
        case "id":
            if current != nil, !value.isEmpty { current?.id = value }
        case "name":
            if inAuthor, current != nil { current?.author = value }
        case "author":
            inAuthor = false
        case "summary", "content":
            if current != nil, !value.isEmpty { current?.summary = value }
        case "entry":
            if let e = current { entries.append(e) }
            current = nil
        default: break
        }
        text = ""
    }
}
