import Foundation
import ImageIO
import PDFKit
import UIKit
import ZIPFoundation

struct BookChapter: Hashable, Identifiable {
    var title: String
    var startPage: Int
    var id: Int { startPage }
}

enum BookError: LocalizedError, Equatable {
    case unsupported(String)
    case passwordProtected
    case drm
    case unreadable
    case noPages
    case reflowable

    var errorDescription: String? {
        switch self {
        case .unsupported(let reason): reason
        case .passwordProtected: "Password needed"
        case .drm: "DRM · can’t open"
        case .unreadable: "The file is damaged or can’t be read"
        case .noPages: "No pages found"
        case .reflowable: "Reflowable EPUB isn’t supported yet"
        }
    }
}

/// Pages of a book, decoded on demand. Implementations are safe to call from any thread.
protocol BookSource: AnyObject {
    var pageCount: Int { get }
    var chapters: [BookChapter] { get }
    func image(at index: Int, maxPixel: CGFloat) -> UIImage?
    func pixelSize(at index: Int) -> CGSize?
}

enum ImageDecoding {
    static let extensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "avif", "bmp", "tif", "tiff", "jxl"]

    static func isImage(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix("."), !path.contains("__MACOSX") else { return false }
        return extensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func image(data: Data, maxPixel: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    static func image(url: URL, maxPixel: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    static func size(data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    static func size(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    private static func image(source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

enum BookOpener {
    /// What kind of book a file is, or why it can't be imported.
    static func kind(of url: URL) -> Result<BookKind, BookError> {
        if url.isDirectory {
            return folderHasImages(url) ? .success(.folder) : .failure(.noPages)
        }
        switch url.pathExtension.lowercased() {
        case "cbz", "zip": return .success(.archive)
        case "pdf": return .success(.pdf)
        case "epub": return .success(.epub)
        case "cbr", "rar": return .failure(.unsupported("CBR and RAR aren’t supported yet"))
        case "cb7", "7z": return .failure(.unsupported("7-Zip archives aren’t supported yet"))
        default: return .failure(.unsupported("Not a supported format"))
        }
    }

    static func isSupportedFile(_ url: URL) -> Bool {
        if case .success = kind(of: url) { return true }
        return false
    }

    static func folderHasImages(_ url: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return items.contains { ImageDecoding.isImage($0) }
    }

    static func open(_ url: URL, kind: BookKind) throws -> BookSource {
        switch kind {
        case .archive: return try ZipBook(url: url, epub: false)
        case .epub: return try ZipBook(url: url, epub: true)
        case .pdf: return try PDFBook(url: url)
        case .folder: return try FolderBook(url: url)
        }
    }
}

// MARK: - ZIP / CBZ / EPUB

final class ZipBook: BookSource {
    private let archive: Archive
    private let entries: [Entry]
    private let lock = NSLock()
    let chapters: [BookChapter]

    init(url: URL, epub: Bool) throws {
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            throw BookError.unreadable
        }
        if epub {
            if archive["META-INF/rights.xml"] != nil { throw BookError.drm }
            if let enc = Self.read(archive, "META-INF/encryption.xml").flatMap({ String(data: $0, encoding: .utf8) }),
               enc.contains("xmlenc#aes") || enc.contains("EncryptedKey") {
                throw BookError.drm
            }
            let ordered = try EPUBOrder.pages(in: archive)
            let byPath = Dictionary(archive.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            entries = ordered.paths.compactMap { byPath[$0] }
            chapters = ordered.chapters
        } else {
            var images: [Entry] = []
            for entry in archive where entry.type == .file && ImageDecoding.isImage(entry.path) {
                images.append(entry)
            }
            images.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            entries = images
            chapters = Self.folderChapters(images.map(\.path))
        }
        if entries.isEmpty { throw BookError.noPages }
    }

    var pageCount: Int { entries.count }

    func data(at index: Int) -> Data? {
        guard entries.indices.contains(index) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var data = Data()
        do {
            _ = try archive.extract(entries[index], skipCRC32: true) { data.append($0) }
        } catch {
            return nil
        }
        return data
    }

    func image(at index: Int, maxPixel: CGFloat) -> UIImage? {
        data(at: index).flatMap { ImageDecoding.image(data: $0, maxPixel: maxPixel) }
    }

    func pixelSize(at index: Int) -> CGSize? {
        data(at: index).flatMap { ImageDecoding.size(data: $0) }
    }

    static func read(_ archive: Archive, _ path: String) -> Data? {
        guard let entry = archive[path] else { return nil }
        var data = Data()
        do {
            _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
        } catch {
            return nil
        }
        return data
    }

    /// Sub-folders inside an archive ("Ch. 31/001.jpg") become chapters.
    static func folderChapters(_ paths: [String]) -> [BookChapter] {
        var chapters: [BookChapter] = []
        var last: String?
        for (i, p) in paths.enumerated() {
            let dir = (p as NSString).deletingLastPathComponent
            if dir != last {
                chapters.append(BookChapter(title: (dir as NSString).lastPathComponent, startPage: i))
                last = dir
            }
        }
        return chapters.count > 1 ? chapters : []
    }
}

/// Finds the page images of a fixed-layout (image) EPUB in reading order.
enum EPUBOrder {
    static func pages(in archive: Archive) throws -> (paths: [String], chapters: [BookChapter]) {
        guard let containerData = ZipBook.read(archive, "META-INF/container.xml"),
              let container = String(data: containerData, encoding: .utf8),
              let opfPath = firstAttribute("full-path", in: container),
              let opfData = ZipBook.read(archive, opfPath),
              let opf = String(data: opfData, encoding: .utf8) else {
            throw BookError.unreadable
        }
        let opfDir = (opfPath as NSString).deletingLastPathComponent

        var manifest: [String: (href: String, type: String)] = [:]
        var manifestOrder: [String] = []
        for tag in tags("item", in: opf) {
            let a = attributes(tag)
            if let id = a["id"], let href = a["href"] {
                manifest[id] = (resolve(href, from: opfDir), a["media-type"] ?? "")
                manifestOrder.append(id)
            }
        }
        let spine = tags("itemref", in: opf).compactMap { attributes($0)["idref"] }

        var paths: [String] = []
        var textOnlyPages = 0
        for id in spine {
            guard let item = manifest[id] else { continue }
            if item.type.hasPrefix("image/") {
                paths.append(item.href)
                continue
            }
            guard let data = ZipBook.read(archive, item.href), let html = String(data: data, encoding: .utf8) else { continue }
            let dir = (item.href as NSString).deletingLastPathComponent
            var found = false
            for tag in tags("img", in: html) + tags("image", in: html) {
                let a = attributes(tag)
                if let src = a["src"] ?? a["xlink:href"] ?? a["href"] {
                    paths.append(resolve(src, from: dir))
                    found = true
                    break
                }
            }
            if !found && html.count > 1500 { textOnlyPages += 1 }
        }
        if paths.isEmpty || textOnlyPages > max(3, spine.count / 3) {
            let images = manifestOrder.compactMap { manifest[$0] }.filter { $0.type.hasPrefix("image/") }.map(\.href)
            if textOnlyPages > max(3, spine.count / 3) || images.isEmpty { throw BookError.reflowable }
            paths = images
        }
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }
        return (paths, [])
    }

    static func tags(_ name: String, in xml: String) -> [String] {
        let pattern = "<(?:[A-Za-z]+:)?\(name)\\b[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func attributes(_ tag: String) -> [String: String] {
        guard let re = try? NSRegularExpression(pattern: #"([A-Za-z_:][\w:.-]*)\s*=\s*("([^"]*)"|'([^']*)')"#) else { return [:] }
        let ns = tag as NSString
        var out: [String: String] = [:]
        for m in re.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let r = m.range(at: 3).location != NSNotFound ? m.range(at: 3) : m.range(at: 4)
            out[key] = ns.substring(with: r)
        }
        return out
    }

    static func firstAttribute(_ name: String, in xml: String) -> String? {
        for tag in tags("rootfile", in: xml) {
            if let v = attributes(tag)[name] { return v }
        }
        return nil
    }

    /// Joins a relative href onto a folder inside the archive, handling "../" and %20.
    static func resolve(_ href: String, from dir: String) -> String {
        let clean = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
        var parts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
        for piece in clean.split(separator: "/").map(String.init) {
            if piece == ".." { _ = parts.popLast() } else if piece != "." { parts.append(piece) }
        }
        return parts.joined(separator: "/")
    }
}

// MARK: - PDF

final class PDFBook: BookSource {
    private let document: PDFDocument
    private let lock = NSLock()
    let chapters: [BookChapter]

    init(url: URL) throws {
        guard let doc = PDFDocument(url: url) else { throw BookError.unreadable }
        if doc.isLocked { throw BookError.passwordProtected }
        if doc.pageCount == 0 { throw BookError.noPages }
        document = doc
        var chapters: [BookChapter] = []
        if let root = doc.outlineRoot {
            for i in 0..<root.numberOfChildren {
                guard let child = root.child(at: i), let page = child.destination?.page else { continue }
                chapters.append(BookChapter(title: child.label ?? "Chapter \(i + 1)", startPage: doc.index(for: page)))
            }
        }
        self.chapters = chapters
    }

    var pageCount: Int { document.pageCount }

    func image(at index: Int, maxPixel: CGFloat) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let page = document.page(at: index) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        let scale = maxPixel / max(bounds.width, bounds.height, 1)
        return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
    }

    func pixelSize(at index: Int) -> CGSize? {
        lock.lock()
        defer { lock.unlock() }
        return document.page(at: index)?.bounds(for: .mediaBox).size
    }
}

// MARK: - Folder of images

final class FolderBook: BookSource {
    private let files: [URL]
    let chapters: [BookChapter]

    init(url: URL) throws {
        var found: [URL] = []
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let u as URL in e where ImageDecoding.isImage(u.path) {
                found.append(u)
            }
        }
        found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if found.isEmpty { throw BookError.noPages }
        files = found
        let base = url.path
        chapters = ZipBook.folderChapters(found.map { String($0.path.dropFirst(base.count)) })
    }

    var pageCount: Int { files.count }

    func image(at index: Int, maxPixel: CGFloat) -> UIImage? {
        guard files.indices.contains(index) else { return nil }
        return ImageDecoding.image(url: files[index], maxPixel: maxPixel)
    }

    func pixelSize(at index: Int) -> CGSize? {
        guard files.indices.contains(index) else { return nil }
        return ImageDecoding.size(url: files[index])
    }
}
