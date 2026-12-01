import Observation
import SwiftData
import SwiftUI
import UIKit

/// Decodes pages off the main thread and keeps recent ones in memory.
final class PageLoader: @unchecked Sendable {
    let source: BookSource
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "bookreader.pages", qos: .userInitiated, attributes: .concurrent)

    init(source: BookSource) {
        self.source = source
        cache.totalCostLimit = 160 << 20
    }

    var pageCount: Int { source.pageCount }

    func cached(_ index: Int, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: key(index, maxPixel))
    }

    func image(_ index: Int, maxPixel: CGFloat) async -> UIImage? {
        let k = key(index, maxPixel)
        if let img = cache.object(forKey: k) { return img }
        return await withCheckedContinuation { continuation in
            queue.async { [source, cache] in
                let img = source.image(at: index, maxPixel: maxPixel)
                if let img {
                    cache.setObject(img, forKey: k, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
                }
                continuation.resume(returning: img)
            }
        }
    }

    func prefetch(_ indices: [Int], maxPixel: CGFloat) {
        for i in indices where i >= 0 && i < pageCount && cache.object(forKey: key(i, maxPixel)) == nil {
            Task.detached(priority: .utility) { [weak self] in _ = await self?.image(i, maxPixel: maxPixel) }
        }
    }

    private func key(_ index: Int, _ maxPixel: CGFloat) -> NSString {
        "\(index)@\(Int(maxPixel))" as NSString
    }
}

/// State of an open volume: pages, how they're grouped on screen, progress and sittings.
@MainActor
@Observable
final class ReaderModel {
    let volume: Volume
    let settings: AppSettings
    let router: AppRouter
    let sync: SyncService
    let account: AniListAccount
    let context: ModelContext
    let home: HomeServerService?

    var loader: PageLoader?
    var loadError: String?
    var chapters: [BookChapter] = []
    var pageCount = 0
    /// Each position is one screen: one page, or two in a landscape spread (reading order).
    var positions: [[Int]] = []
    var positionIndex = 0
    var isLandscape = false
    var controlsVisible = false
    var showGrid = false
    var showSettings = false
    var finishedThisSitting = false
    /// Longest screen side in pixels, which pages are decoded at; set by the page view once it's on screen.
    var pageMaxPixel: CGFloat = 2622
    private var pageSizes: [Int: CGSize] = [:]
    /// Width ÷ height of a typical page. The page curl's leaf is cut to this shape.
    var pageAspect: CGFloat = 0.7

    @ObservationIgnored private var remoteBook: RemoteBook?
    private var sessionStart = Date()
    private var pagesSeen: Set<Int> = []

    @ObservationIgnored weak var pagedController: PagedReaderController?

    init(volume: Volume, settings: AppSettings, router: AppRouter, sync: SyncService, account: AniListAccount, context: ModelContext,
         home: HomeServerService? = nil) {
        self.home = home
        self.volume = volume
        self.settings = settings
        self.router = router
        self.sync = sync
        self.account = account
        self.context = context
    }

    var series: Series? { volume.series }
    var isRTL: Bool { settings.readingDirection == .rightToLeft }
    var isStrip: Bool { series?.isStrip ?? false }
    var atEnd: Bool { positionIndex >= positions.count }
    var currentPage: Int { atEnd ? max(0, pageCount - 1) : (positions[positionIndex].first ?? 0) }
    var title: String { series?.title(settings.titleLanguage) ?? volume.fileName }

    var chapterTitle: String? {
        chapters.last { $0.startPage <= currentPage }?.title
    }

    var isBookmarked: Bool { volume.bookmarks.contains(currentPage) }

    /// The next volume in the series that's in the library.
    var nextVolume: Volume? {
        guard let s = series else { return nil }
        let list = s.readableVolumes
        guard let i = list.firstIndex(where: { $0.id == volume.id }) else { return nil }
        return list.dropFirst(i + 1).first { $0.problem == nil }
    }

    var nextMissingNumber: Int? {
        guard let s = series, let n = volume.number else { return nil }
        let next = Int(n) + 1
        return s.missingNumbers.contains(next) ? next : nil
    }

    var isLastOfSeries: Bool {
        guard let s = series else { return false }
        return nextVolume == nil && s.missingNumbers.isEmpty && s.publishingStatus == "FINISHED"
    }

    func load() async {
        let url = volume.fileURL
        let kind = volume.bookKind
        do {
            var remote: RemoteBook?
            if volume.isRemote {
                guard let home else { throw BookError.unreadable }
                // Start where you left off on any device.
                await home.prepareToRead(volume)
                remote = try home.book(for: volume)
            }
            let start = min(volume.currentPage, max(0, volume.pageCount - 1))
            let streamed = remote
            let (source, sample) = try await Task.detached(priority: .userInitiated) { () -> (BookSource, CGSize?) in
                if let remote = streamed {
                    // The page you're on first; it also gives the page shape.
                    guard remote.data(at: start) != nil else {
                        throw BookError.unsupported("This volume couldn’t be loaded from the server. Check that the PC is on.")
                    }
                    return (remote, remote.pixelSize(at: start))
                }
                let source = try BookOpener.open(url, kind: kind)
                // Page 2 rather than the cover, which is sometimes a different shape.
                return (source, source.pixelSize(at: min(1, max(0, source.pageCount - 1))))
            }.value
            if let sample, sample.height > 0, sample.width < sample.height * 1.1 { pageAspect = sample.width / sample.height }
            loader = PageLoader(source: source)
            pageCount = source.pageCount
            chapters = source.chapters
            if volume.pageCount != pageCount { volume.pageCount = pageCount }
            rebuildPositions(keepingPage: min(volume.currentPage, max(0, pageCount - 1)))
            sessionStart = Date()
            pagesSeen = [currentPage]
            if let remote {
                remoteBook = remote
                // The rest of the volume loads in the background; spreads are measured again once it's here.
                remote.prefetchAll(from: currentPage) { [weak self] in
                    Task { @MainActor in await self?.measurePages() }
                }
            }
            Task { await measurePages() }
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? "This volume can’t be opened."
        }
    }

    func setLandscape(_ landscape: Bool) {
        guard landscape != isLandscape else { return }
        isLandscape = landscape
        guard loader != nil else { return }
        rebuildPositions(keepingPage: currentPage)
        pagedController?.reload()
        if landscape && pageSizes.isEmpty { Task { await measurePages() } }
    }

    /// Wide pages stay alone in a spread, so landscape pairing needs every page's shape;
    /// the typical shape also sets the size of the page curl's leaf.
    private func measurePages() async {
        guard let loader else { return }
        let count = pageCount
        let sizes = await Task.detached(priority: .utility) { () -> [Int: CGSize] in
            var out: [Int: CGSize] = [:]
            let remote = loader.source as? RemoteBook
            for i in 0..<count {
                // Streamed pages are measured once they've arrived, not fetched just for this.
                if let remote, !remote.hasPage(i) { continue }
                if let s = loader.source.pixelSize(at: i) { out[i] = s }
            }
            return out
        }.value
        pageSizes = sizes
        let tall = sizes.values.filter { $0.height > 0 && $0.width < $0.height * 1.1 }.map { $0.width / $0.height }.sorted()
        if !tall.isEmpty { pageAspect = tall[tall.count / 2] }
        if isLandscape { rebuildPositions(keepingPage: currentPage) }
        pagedController?.reload()
    }

    func isWide(_ page: Int) -> Bool {
        guard let s = pageSizes[page] else { return false }
        return s.width > s.height * 1.1
    }

    func rebuildPositions(keepingPage page: Int) {
        var result: [[Int]] = []
        if isLandscape && pageCount > 1 {
            result.append([0])
            var i = 1
            while i < pageCount {
                if isWide(i) || i + 1 >= pageCount || isWide(i + 1) {
                    result.append([i])
                    i += 1
                } else {
                    result.append([i, i + 1])
                    i += 2
                }
            }
        } else {
            result = (0..<pageCount).map { [$0] }
        }
        positions = result
        positionIndex = result.firstIndex { $0.contains(page) } ?? 0
    }

    func position(ofPage page: Int) -> Int {
        positions.firstIndex { $0.contains(page) } ?? 0
    }

    /// Called whenever the visible screen changes.
    func didShow(position: Int) {
        positionIndex = position
        if atEnd {
            finishVolume()
        } else {
            for p in positions[position] { pagesSeen.insert(p) }
            volume.currentPage = currentPage
            home?.pageChanged(volume)
            volume.lastReadAt = Date()
            series?.lastReadAt = Date()
            if let s = series, s.readingStatus == nil || s.readingStatus == .planning { s.readingStatus = .reading }
            let maxPixel = pageMaxPixel
            let around = (positions[safe: position + 1] ?? []) + (positions[safe: position + 2] ?? []) + (positions[safe: position - 1] ?? [])
            loader?.prefetch(around, maxPixel: maxPixel)
        }
    }

    /// Set to scroll the long-strip reader to a page.
    var stripJump: Int?

    func jump(toPage page: Int) {
        if isStrip {
            stripJump = page
            return
        }
        let target = position(ofPage: page)
        pagedController?.go(to: target, animated: false)
        didShow(position: target)
    }

    func turn(forward: Bool) {
        let target = positionIndex + (forward ? 1 : -1)
        guard target >= 0, target <= positions.count else { return }
        pagedController?.go(to: target, animated: true)
    }

    func toggleBookmark() {
        if let i = volume.bookmarks.firstIndex(of: currentPage) {
            volume.bookmarks.remove(at: i)
        } else {
            volume.bookmarks.append(currentPage)
            volume.bookmarks.sort()
        }
        try? context.save()
        if let s = series { home?.changed(s) }
    }

    func finishVolume() {
        guard !finishedThisSitting else { return }
        finishedThisSitting = true
        volume.currentPage = max(0, pageCount - 1)
        if !volume.isFinished {
            volume.isFinished = true
            volume.finishedAt = Date()
        }
        home?.pageChanged(volume)
        if let s = series {
            LibraryActions.updateStatusAfterProgress(s)
            try? context.save()
            sync.push(s)
        }
    }

    /// "Undo" on the end card: the volume goes back to unfinished on its last page.
    func undoFinish() {
        volume.isFinished = false
        volume.finishedAt = nil
        home?.pageChanged(volume)
        finishedThisSitting = false
        if let s = series {
            if s.readingStatus == .completed { s.readingStatus = .reading }
            try? context.save()
            sync.push(s)
        }
        jump(toPage: max(0, pageCount - 1))
    }

    func rate(_ stars: Int) {
        guard let s = series else { return }
        s.score = stars
        s.readingStatus = .completed
        try? context.save()
        sync.push(s)
    }

    var sittingSeconds: Double { Date().timeIntervalSince(sessionStart) }

    /// Records this sitting for Reading Now and stats.
    func endSession() {
        let seconds = sittingSeconds
        guard seconds > 8, pageCount > 0 else { return }
        volume.readingSeconds += seconds
        volume.sittings += 1
        context.insert(ReadingSession(start: sessionStart, seconds: seconds, pages: pagesSeen.count, seriesID: series?.id, volumeID: volume.id))
        try? context.save()
        if let s = series { home?.changed(s) }
        sessionStart = Date()
        pagesSeen = [currentPage]
    }

    /// The reader closed: stop loading pages nobody will look at.
    func close() {
        remoteBook?.cancel()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
