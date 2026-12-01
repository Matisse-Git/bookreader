import Foundation
import UIKit

/// Where streamed pages are kept: a cache that's trimmed to a size limit, and downloads kept for offline reading.
enum PageStore {
    /// Caches/Pages/<server>/<volume>-<version>/0001
    static var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pages", isDirectory: true).ensuringDirectory()
    }

    /// Application Support/BookReader/Offline/<server>/<volume>-<version>/0001
    static var offlineRoot: URL { AppPaths.support.appendingPathComponent("Offline", isDirectory: true).ensuringDirectory() }

    static func folderName(remoteID: Int, version: Int) -> String { "\(remoteID)-\(version)" }

    static func cacheDir(server: String, remoteID: Int, version: Int) -> URL {
        cacheRoot.appendingPathComponent(server, isDirectory: true).appendingPathComponent(folderName(remoteID: remoteID, version: version), isDirectory: true)
    }

    static func offlineDir(server: String, remoteID: Int, version: Int) -> URL {
        offlineRoot.appendingPathComponent(server, isDirectory: true).appendingPathComponent(folderName(remoteID: remoteID, version: version), isDirectory: true)
    }

    static func pageName(_ index: Int) -> String { String(format: "%04d", index) }

    /// Removes cached and downloaded pages of a volume (all versions).
    static func removeAll(server: String, remoteID: Int) {
        for root in [cacheRoot, offlineRoot] {
            let dir = root.appendingPathComponent(server, isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("\(remoteID)-") {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    /// Clears the streaming cache (downloads stay).
    static func removeAll() {
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    static func removeOffline(server: String, remoteID: Int, version: Int) {
        try? FileManager.default.removeItem(at: offlineDir(server: server, remoteID: remoteID, version: version))
    }

    /// Keeps the streaming cache under `limit` bytes, removing the volumes read longest ago first.
    static func trim(limit: Int64) {
        let fm = FileManager.default
        var volumes: [(url: URL, date: Date, size: Int64)] = []
        for server in (try? fm.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil)) ?? [] {
            for v in (try? fm.contentsOfDirectory(at: server, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let date = (try? v.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                volumes.append((v, date, v.allocatedSize))
            }
        }
        var total = volumes.reduce(Int64(0)) { $0 + $1.size }
        for v in volumes.sorted(by: { $0.date < $1.date }) where total > limit {
            try? fm.removeItem(at: v.url)
            total -= v.size
        }
    }

    static var cacheSize: Int64 { cacheRoot.allocatedSize }
    static var offlineSize: Int64 { offlineRoot.allocatedSize }
}

/// A volume on the Home Server. Pages stream on demand, are cached on disk, and the rest of the
/// volume loads in the background so turning pages stays instant. Downloaded volumes read offline.
final class RemoteBook: BookSource, @unchecked Sendable {
    let pageCount: Int
    let chapters: [BookChapter] = []
    let remoteID: Int
    private let cacheDir: URL
    private let offlineDir: URL
    private let locks: [NSLock]
    private var prefetching = false
    private let stateLock = NSLock()
    private var cancelled = false

    init(server: String, remoteID: Int, version: Int, pageCount: Int) {
        self.pageCount = pageCount
        self.remoteID = remoteID
        cacheDir = PageStore.cacheDir(server: server, remoteID: remoteID, version: version)
        offlineDir = PageStore.offlineDir(server: server, remoteID: remoteID, version: version)
        locks = (0..<max(pageCount, 1)).map { _ in NSLock() }
        cacheDir.ensuringDirectory()
        // Mark as recently used so trimming keeps it.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cacheDir.path)
    }

    func cancel() {
        stateLock.lock(); cancelled = true; stateLock.unlock()
    }

    private var isCancelled: Bool { stateLock.lock(); defer { stateLock.unlock() }; return cancelled }

    func hasPage(_ index: Int) -> Bool {
        let name = PageStore.pageName(index)
        let fm = FileManager.default
        return fm.fileExists(atPath: offlineDir.appendingPathComponent(name).path) || fm.fileExists(atPath: cacheDir.appendingPathComponent(name).path)
    }

    /// The page's bytes from disk, or from the server (and then saved).
    func data(at index: Int) -> Data? {
        guard index >= 0 && index < pageCount else { return nil }
        let name = PageStore.pageName(index)
        if let d = try? Data(contentsOf: offlineDir.appendingPathComponent(name)) { return d }
        let file = cacheDir.appendingPathComponent(name)
        locks[index].lock()
        defer { locks[index].unlock() }
        if let d = try? Data(contentsOf: file) { return d }
        guard let client = ClientBox.shared.client, let d = client.pageDataBlocking(volume: remoteID, page: index) else { return nil }
        cacheDir.ensuringDirectory()
        try? d.write(to: file, options: .atomic)
        return d
    }

    func image(at index: Int, maxPixel: CGFloat) -> UIImage? {
        data(at: index).flatMap { ImageDecoding.image(data: $0, maxPixel: maxPixel) }
    }

    func pixelSize(at index: Int) -> CGSize? {
        data(at: index).flatMap { ImageDecoding.size(data: $0) }
    }

    /// Loads every page from `start` onwards, then the ones before it, three at a time.
    func prefetchAll(from start: Int, finished: (@Sendable () -> Void)? = nil) {
        stateLock.lock()
        if prefetching { stateLock.unlock(); return }
        prefetching = true
        stateLock.unlock()
        let order = Array(start..<pageCount) + Array((0..<min(start, pageCount)).reversed())
        let queue = DispatchQueue(label: "bookreader.prefetch", qos: .utility, attributes: .concurrent)
        let gate = DispatchSemaphore(value: 3)
        let group = DispatchGroup()
        queue.async { [self] in
            for i in order {
                if isCancelled { break }
                if hasPage(i) { continue }
                gate.wait()
                group.enter()
                queue.async {
                    _ = self.data(at: i)
                    gate.signal()
                    group.leave()
                }
            }
            group.notify(queue: queue) {
                if !self.isCancelled { finished?() }
            }
        }
    }
}
