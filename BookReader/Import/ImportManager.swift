import Foundation
import Observation
import SwiftData
import UIKit

/// What import learns about a file without keeping it open.
struct BookProbe: Sendable {
    var pageCount = 0
    var thumbnail: Data?
    var isWide = false
    var looksLikeStrip = false
    var error: BookError?
}

/// Copies files into the library, reads them, groups them into series and starts matching.
@MainActor
@Observable
final class ImportManager {
    enum JobState: Equatable {
        case queued, reading, matching, fetching, matched, review, skipped, failed

        var label: String {
            switch self {
            case .queued: "Queued"
            case .reading: "Reading"
            case .matching: "Matching"
            case .fetching: "Fetching"
            case .matched: "Matched"
            case .review: "Review"
            case .skipped: "Skipped"
            case .failed: "Failed"
            }
        }

        var isDone: Bool { [.matched, .review, .skipped, .failed].contains(self) }
    }

    struct Job: Identifiable, Equatable {
        let id = UUID()
        var fileName: String
        var state: JobState = .queued
        var detail = ""
        var seriesID: UUID?
        var volumeID: UUID?
    }

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var detail: String
        var volumeID: UUID?
        var seriesID: UUID?
        var needsReview: Int
    }

    var jobs: [Job] = []
    var showSheet = false
    var banner: Banner?
    var isWorking = false
    var phase = ""

    var doneCount: Int { jobs.filter { $0.state.isDone }.count }
    var reviewCount: Int { jobs.filter { $0.state == .review }.count }

    private let container: ModelContainer
    private let metadata: MetadataService
    private let settings: AppSettings
    private var queue: [(url: URL, jobID: UUID, source: String)] = []
    private var context: ModelContext { container.mainContext }

    init(container: ModelContainer, metadata: MetadataService, settings: AppSettings) {
        self.container = container
        self.metadata = metadata
        self.settings = settings
    }

    // MARK: Entry points

    /// Files and folders picked in the Files sheet. They're copied into the app's Documents folder.
    /// `afterCopy` runs once every file has been copied in (dropped files use it to clear their temporary copies).
    func importPicked(_ urls: [URL], afterCopy: (@Sendable () -> Void)? = nil) {
        let showSheetForThis = urls.count > 3 || !settings.hasImportedBefore
        Task {
            var copied: [(URL, String)] = []
            for url in urls {
                let name = url.lastPathComponent
                if case .failure(let error) = BookOpener.kind(of: url), !url.hasDirectoryPath {
                    var job = Job(fileName: name)
                    job.state = .skipped
                    job.detail = error.errorDescription ?? "Not supported"
                    jobs.append(job)
                    continue
                }
                if let dest = await Self.copyIn(url) { copied.append((dest, name)) }
            }
            afterCopy?()
            enqueue(copied, source: "Files", showSheet: showSheetForThis)
        }
    }

    /// A file shared from another app ("Open in…", AirDrop, Safari downloads).
    func importIncoming(_ url: URL) {
        Task {
            guard BookOpener.isSupportedFile(url) || url.hasDirectoryPath, let dest = await Self.copyIn(url) else { return }
            if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
            enqueue([(dest, url.lastPathComponent)], source: "another app", showSheet: false)
        }
    }

    /// Picks up files that arrived in Documents some other way: the Files app or a computer over USB.
    func scanDocuments() {
        let known = Set(((try? context.fetch(FetchDescriptor<Volume>())) ?? []).map(\.relativePath))
        var found: [(URL, String)] = []
        for url in Self.books(in: AppPaths.documents) {
            let rel = AppPaths.relativePath(of: url)
            if !known.contains(rel) { found.append((url, url.lastPathComponent)) }
        }
        // Files that disappeared
        for volume in (try? context.fetch(FetchDescriptor<Volume>())) ?? [] where !volume.isRemote {
            let exists = FileManager.default.fileExists(atPath: volume.fileURL.path)
            if !exists && volume.problem != .missingFile {
                volume.problem = .missingFile
            } else if exists && volume.problem == .missingFile {
                volume.problem = nil
            }
        }
        try? context.save()
        if !found.isEmpty { enqueue(found, source: "Files", showSheet: found.count > 3) }
    }

    /// New files in the watched folder (for example iCloud Drive › Manga) are copied in.
    func scanWatchedFolder() {
        guard let bookmark = settings.watchedFolderBookmark else { return }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        if stale, let fresh = try? folder.bookmarkData() { settings.watchedFolderBookmark = fresh }
        let seen = Set(settings.watchedFolderSeen)
        Task {
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            var copied: [(URL, String)] = []
            var newSeen = seen
            for url in Self.books(in: folder) {
                let key = String(url.path.dropFirst(folder.path.count))
                guard !seen.contains(key) else { continue }
                if let dest = await Self.copyIn(url) {
                    copied.append((dest, url.lastPathComponent))
                    newSeen.insert(key)
                }
            }
            settings.watchedFolderSeen = Array(newSeen)
            if !copied.isEmpty { enqueue(copied, source: settings.watchedFolderName ?? "your folder", showSheet: copied.count > 3) }
        }
    }

    func setWatchedFolder(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        settings.watchedFolderBookmark = try? url.bookmarkData()
        settings.watchedFolderName = url.lastPathComponent
        settings.watchedFolderSeen = []
        scanWatchedFolder()
    }

    /// Adds a file as a specific volume of a series ("+" on a missing volume).
    func importVolume(_ url: URL, into series: Series, number: Int) {
        Task {
            guard let dest = await Self.copyIn(url) else { return }
            enqueue([(dest, url.lastPathComponent)], source: "Files", showSheet: false, forcedSeries: series.id, forcedNumber: Double(number))
        }
    }

    /// Adds files to a series, whatever their names say ("Add Files" on a missing AniList series).
    func importFiles(_ urls: [URL], into series: Series) {
        let seriesID = series.id
        Task {
            var copied: [(URL, String)] = []
            for url in urls {
                if let dest = await Self.copyIn(url) { copied.append((dest, url.lastPathComponent)) }
            }
            enqueue(copied, source: "Files", showSheet: copied.count > 3, forcedSeries: seriesID)
        }
    }

    /// A book downloaded from a home server, already in Documents.
    func importDownloaded(_ url: URL, source: String) {
        enqueue([(url, url.lastPathComponent)], source: source, showSheet: false)
    }

    func clearFinishedJobs() {
        if !isWorking { jobs.removeAll() }
    }

    // MARK: Processing

    private var forced: [UUID: (series: UUID, number: Double?)] = [:]

    private func enqueue(_ items: [(URL, String)], source: String, showSheet: Bool, forcedSeries: UUID? = nil, forcedNumber: Double? = nil) {
        guard !items.isEmpty else { return }
        if jobs.allSatisfy({ $0.state.isDone }) && !isWorking { jobs.removeAll() }
        for (url, name) in items {
            let job = Job(fileName: name)
            jobs.append(job)
            queue.append((url, job.id, source))
            if let forcedSeries { forced[job.id] = (forcedSeries, forcedNumber) }
        }
        if showSheet { self.showSheet = true }
        if !isWorking { Task { await run(showBanner: !showSheet) } }
    }

    private func run(showBanner: Bool) async {
        isWorking = true
        phase = "Reading pages…"
        var touched: [Series] = []
        var lastAdded: (Volume, String)?
        while !queue.isEmpty {
            let item = queue.removeFirst()
            if let volume = await process(item.url, jobID: item.jobID) {
                lastAdded = (volume, item.source)
                if let s = volume.series, !touched.contains(where: { $0.id == s.id }) { touched.append(s) }
            }
        }
        // Match each new series once, however many of its files came in.
        phase = "Matching series on AniList…"
        for series in touched where series.matchState == .pending {
            setJobs(for: series.id, state: .matching, detail: nil)
            let outcome = await metadata.match(series)
            switch outcome {
            case .matched:
                updateJobsAfterMatch(series)
            case .review(let n):
                setJobs(for: series.id, state: .review, detail: "\(n) possible match\(n == 1 ? "" : "es")")
            case .noResults:
                setJobs(for: series.id, state: AppEnvironment.isDemo ? .matched : .review, detail: AppEnvironment.isDemo ? nil : "No match found")
            case .offline:
                setJobs(for: series.id, state: .matched, detail: "\(series.fileTitle) · waiting for AniList")
            }
        }
        for series in touched where series.matchState == .matched {
            updateJobsAfterMatch(series)
        }
        try? context.save()
        settings.hasImportedBefore = true
        isWorking = false
        phase = ""
        SpotlightIndexer.shared.reindex(container: container, settings: settings)

        if showBanner, !showSheet, let (volume, source) = lastAdded, let series = volume.series {
            let title = series.title(settings.titleLanguage)
            let detail: String
            switch series.matchState {
            case .matched: detail = "Matched to \(title) · from \(source)"
            case .needsReview: detail = "Needs a match · from \(source)"
            default: detail = "Added from \(source)"
            }
            let pending = ((try? context.fetch(FetchDescriptor<Series>())) ?? []).filter { $0.matchState == .needsReview }.count
            banner = Banner(title: "\(title), \(volume.label)", detail: detail, volumeID: volume.id, seriesID: series.id,
                            needsReview: series.matchState == .needsReview ? max(0, pending - 1) : pending)
        }
    }

    private func updateJobsAfterMatch(_ series: Series) {
        for i in jobs.indices where jobs[i].seriesID == series.id && !(jobs[i].state == .skipped || jobs[i].state == .failed) {
            let volume = series.volumes.first { $0.id == jobs[i].volumeID }
            jobs[i].state = .matched
            jobs[i].detail = "\(series.title(settings.titleLanguage)) · \(volume?.label ?? "")"
        }
    }

    private func setJobs(for seriesID: UUID, state: JobState, detail: String?) {
        for i in jobs.indices where jobs[i].seriesID == seriesID && jobs[i].state != .skipped && jobs[i].state != .failed {
            jobs[i].state = state
            if let detail { jobs[i].detail = detail }
        }
    }

    private func updateJob(_ id: UUID, _ change: (inout Job) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { change(&jobs[i]) }
    }

    /// Reads one file and adds it to the library. Returns the new volume.
    private func process(_ url: URL, jobID: UUID) async -> Volume? {
        updateJob(jobID) { $0.state = .reading; $0.detail = "Reading pages…" }
        let kind: BookKind
        switch BookOpener.kind(of: url) {
        case .success(let k): kind = k
        case .failure(let e):
            updateJob(jobID) { $0.state = .skipped; $0.detail = e.errorDescription ?? "Not supported" }
            return nil
        }
        let probe = await Task.detached(priority: .userInitiated) { ImportManager.probe(url, kind: kind) }.value
        if case .unsupported? = probe.error {
            updateJob(jobID) { $0.state = .skipped; $0.detail = probe.error?.errorDescription ?? "" }
            return nil
        }
        if probe.error == .noPages || probe.error == .unreadable || probe.error == .reflowable {
            updateJob(jobID) { $0.state = .failed; $0.detail = probe.error?.errorDescription ?? "" }
            return nil
        }

        let parsed = Self.parse(url)
        let rel = AppPaths.relativePath(of: url)
        let volume = Volume(fileName: url.lastPathComponent, relativePath: rel, kind: kind)
        volume.pageCount = probe.pageCount
        volume.fileSize = url.allocatedSize
        volume.isWide = probe.isWide
        volume.number = parsed.volume
        if parsed.chapterRange != nil && parsed.volume == nil {
            volume.kind = .chapters
            volume.chapterRange = parsed.chapterRange
        } else if parsed.isSpecial {
            volume.kind = .special
        }
        switch probe.error {
        case .passwordProtected?: volume.problem = .passwordNeeded
        case .drm?: volume.problem = .drm
        default: break
        }

        let series: Series
        if let f = forced[jobID], let s = fetchSeries(id: f.series) {
            series = s
            if let n = f.number { volume.number = n; volume.kind = .volume }
            forced[jobID] = nil
        } else {
            series = findOrCreateSeries(named: parsed.series)
        }
        context.insert(volume)
        volume.series = series
        if let n = volume.number { volume.coverURL = series.volumeCovers[Volume.format(n)] }
        if probe.looksLikeStrip { series.isStrip = true }

        // The same volume number with the same page count is a duplicate copy.
        if volume.kind == .volume, let n = volume.number,
           series.volumes.contains(where: { $0.id != volume.id && $0.number == n && $0.pageCount == volume.pageCount && $0.kind == .volume }) {
            volume.kind = .duplicate
        }
        if let data = probe.thumbnail { try? data.write(to: volume.thumbnailURL) }
        try? context.save()

        let state: JobState = series.matchState == .pending ? .fetching : .matched
        updateJob(jobID) {
            $0.state = state
            $0.seriesID = series.id
            $0.volumeID = volume.id
            $0.detail = "\(series.title(settings.titleLanguage)) · \(volume.label)"
        }
        return volume
    }

    private func fetchSeries(id: UUID) -> Series? {
        ((try? context.fetch(FetchDescriptor<Series>())) ?? []).first { $0.id == id }
    }

    private func findOrCreateSeries(named name: String) -> Series {
        let key = FileNameParser.key(for: name)
        let all = ((try? context.fetch(FetchDescriptor<Series>())) ?? []).filter { !$0.isRemote }
        if let s = all.first(where: { $0.fileKey == key }) { return s }
        if let s = all.first(where: { s in
            ([s.englishTitle, s.romajiTitle, s.nativeTitle].compactMap { $0 } + s.synonyms).contains { FileNameParser.key(for: $0) == key }
        }) { return s }
        let s = Series(fileTitle: name)
        context.insert(s)
        return s
    }

    /// Series name and number from the file name; a file inside a series folder ("Tidebreaker/v01.cbz") takes the folder's name.
    static func parse(_ url: URL) -> ParsedFileName {
        var parsed = FileNameParser.parse(url.lastPathComponent)
        let parent = url.deletingLastPathComponent()
        let stem = (url.lastPathComponent as NSString).deletingPathExtension
        let inSubfolder = parent.standardizedFileURL.path != AppPaths.documents.standardizedFileURL.path
        if inSubfolder && (FileNameParser.key(for: parsed.series).count < 3 || (parsed.volume == nil && parsed.series == stem)) {
            let folderName = FileNameParser.parse(parent.lastPathComponent).series
            if parsed.volume == nil, let n = Double(stem.filter(\.isNumber)), stem.count <= 6 { parsed.volume = n }
            parsed.series = folderName
        }
        return parsed
    }

    // MARK: Background work

    nonisolated static func probe(_ url: URL, kind: BookKind) -> BookProbe {
        var probe = BookProbe()
        do {
            let book = try BookOpener.open(url, kind: kind)
            probe.pageCount = book.pageCount
            if let image = book.image(at: 0, maxPixel: 640) {
                probe.thumbnail = image.jpegData(compressionQuality: 0.82)
            }
            if let size = book.pixelSize(at: min(1, book.pageCount - 1)) {
                probe.isWide = size.width > size.height * 1.1
            }
            // Webtoons: pages far taller than they are wide.
            let sample = (0..<min(4, book.pageCount)).compactMap { book.pixelSize(at: $0) }
            if !sample.isEmpty {
                let tall = sample.filter { $0.height > $0.width * 2.2 }.count
                probe.looksLikeStrip = tall * 2 > sample.count
            }
        } catch let error as BookError {
            probe.error = error
        } catch {
            probe.error = .unreadable
        }
        return probe
    }

    /// Copies a file or folder into Documents (reading through the security scope if needed).
    nonisolated static func copyIn(_ url: URL) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if url.standardizedFileURL.path.hasPrefix(AppPaths.documents.standardizedFileURL.path) && !url.path.contains("/Inbox/") {
                return url
            }
            let dest = AppPaths.uniqueDestination(for: url.lastPathComponent)
            var result: URL?
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { readURL in
                do {
                    try FileManager.default.copyItem(at: readURL, to: dest)
                    result = dest
                } catch {
                    result = nil
                }
            }
            return result
        }.value
    }

    /// Books inside a folder: supported files, and folders of images. Folders of books are searched too.
    nonisolated static func books(in folder: URL) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        for url in items.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
            let name = url.lastPathComponent
            if name == "Inbox" || name == ".Trash" { continue }
            if url.isDirectory {
                if BookOpener.folderHasImages(url) { out.append(url) } else { out += books(in: url) }
            } else if BookOpener.isSupportedFile(url) {
                out.append(url)
            }
        }
        return out
    }

    // MARK: Removing

    func remove(_ volume: Volume) {
        guard !volume.isRemote else { return }
        try? FileManager.default.removeItem(at: volume.fileURL)
        try? FileManager.default.removeItem(at: volume.thumbnailURL)
        let series = volume.series
        context.delete(volume)
        if let series, series.volumes.filter({ $0.id != volume.id }).isEmpty, series.anilistID == nil {
            context.delete(series)
        }
        try? context.save()
    }

    func remove(_ series: Series) {
        guard !series.isRemote else { return }
        for v in series.volumes {
            try? FileManager.default.removeItem(at: v.fileURL)
            try? FileManager.default.removeItem(at: v.thumbnailURL)
        }
        context.delete(series)
        try? context.save()
        SpotlightIndexer.shared.reindex(container: container, settings: settings)
    }

    /// Deletes the files of finished volumes but keeps the series and its progress.
    func removeFiles(of series: Series, onlyFinished: Bool) {
        for v in series.volumes where (!onlyFinished || v.isFinished) && !v.isRemote {
            try? FileManager.default.removeItem(at: v.fileURL)
            try? FileManager.default.removeItem(at: v.thumbnailURL)
            context.delete(v)
        }
        try? context.save()
    }

    /// "Remove Finished Volumes after 30 days".
    func cleanUpFinished() {
        guard settings.removeFinishedAfter30Days else { return }
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        for v in (try? context.fetch(FetchDescriptor<Volume>())) ?? [] where v.isFinished && !v.isRemote && (v.finishedAt ?? .distantFuture) < cutoff {
            try? FileManager.default.removeItem(at: v.fileURL)
            v.problem = .missingFile
        }
        try? context.save()
    }
}
