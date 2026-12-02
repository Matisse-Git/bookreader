import Foundation
import Network
import Observation
import SwiftData
import SwiftUI
import UIKit
import ZIPFoundation

/// "You're on p. 112 on iPad · Go There".
struct JumpPrompt: Equatable, Identifiable {
    let id = UUID()
    var volumeID: UUID
    var page: Int
    var device: String
    var date: Date
}

/// A file going to the server.
struct UploadJob: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var size: Int64
    var progress: Double = 0
    var state: State = .waiting
    var error: String?
    enum State: Equatable { case waiting, uploading, done, failed }
}

/// Keeps the library in step with the paired BookReader Server: mirrors its series and volumes,
/// streams pages, sends progress, listens for live changes, uploads and offline downloads.
@MainActor
@Observable
final class HomeServerService {
    enum Connection: Equatable {
        case none
        case connecting
        case online(viaTailscale: Bool)
        case offline(String)
    }

    private(set) var connection: Connection = .none
    var jump: JumpPrompt?
    var uploads: [UploadJob] = []
    /// Volumes being downloaded for offline, 0…1.
    var downloads: [UUID: Double] = [:]
    var lastError: String?
    var updateAvailable: String?
    var isSyncing = false
    /// The last time new volumes arrived ("3 volumes added just now").
    var lastAdded: (count: Int, date: Date)?

    private let container: ModelContainer
    private let settings: AppSettings
    private let router: AppRouter
    private var context: ModelContext { container.mainContext }
    private var eventsTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var syncAgain = false
    private var connectTask: Task<Void, Never>?
    /// Volume covers come from MangaDex, looked up here like for files on this device.
    @ObservationIgnored weak var metadata: MetadataService?
    /// The AniList list; its hidden entries are kept on the server.
    @ObservationIgnored weak var shelf: AniListShelf?
    @ObservationIgnored private var coversTried: Set<Int> = []

    init(container: ModelContainer, settings: AppSettings, router: AppRouter) {
        self.container = container
        self.settings = settings
        self.router = router
        loadServer()
    }

    // MARK: - The paired server

    /// The paired server (one at a time).
    private(set) var server: HomeServer?

    private func loadServer() {
        let all = (try? context.fetch(FetchDescriptor<HomeServer>(sortBy: [SortDescriptor(\.addedAt)]))) ?? []
        server = all.first { $0.kind == .bookreader }
    }

    var isPaired: Bool { server != nil }
    var isOnline: Bool { if case .online = connection { return true } else { return false } }
    var serverName: String { server?.name ?? "Home Server" }

    var client: ServerClient? { ClientBox.shared.client }

    static func keyName(_ s: HomeServer) -> String { "server.\(s.id.uuidString)" }

    var deviceName: String { UIDevice.current.name }
    var deviceKind: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    /// Pairs with a server: a code from its status page, at an address from the QR code, Bonjour or typed.
    func pair(addresses: [String], code: String, tailscale: String?) async throws {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { throw ServerError(message: "The code has 6 digits.") }
        var lastError: Error = ServerError.unreachable
        for address in addresses {
            guard let base = ServerClient.url(for: address) else { continue }
            let anon = ServerClient(base: base, key: "")
            do {
                let reply = try await anon.pair(code: digits, name: deviceName, kind: deviceKind)
                let client = ServerClient(base: base, key: reply.key)
                let me = try? await client.me()
                // One BookReader Server at a time: replace any earlier pairing.
                if let old = server { forget(old) }
                let s = HomeServer(name: reply.server.name, kind: .bookreader, address: base.absoluteString, username: "")
                s.serverUUID = reply.server.id
                s.deviceID = reply.deviceId
                s.version = reply.server.version
                s.lanAddress = me?.server.lan.first ?? (address.hasPrefix("100.") ? nil : address)
                s.tailscaleAddress = me?.server.tailscale ?? tailscale
                s.lastAddress = base.absoluteString
                context.insert(s)
                try? context.save()
                server = s
                Keychain.set(reply.key, for: Self.keyName(s))
                ClientBox.shared.client = client
                connection = .online(viaTailscale: isTailscale(base))
                settings.librarySource = .server
                RemoteCovers.update(client)
                await sync()
                startEvents()
                offerUploadIfNeeded()
                // Signed in to AniList here already: the server takes over keeping the list up to date.
                if let token = Keychain.get("anilist.token") { handOverAniList(token: token) }
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// "Move this iPhone's library to the server?", once, when there's a library here to move.
    private func offerUploadIfNeeded() {
        guard !settings.uploadOfferAnswered else { return }
        let local = ((try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.serverID == nil }))) ?? []).filter { !$0.volumes.isEmpty }
        guard !local.isEmpty else { return }
        Task {
            // After the pairing sheet has gone.
            try? await Task.sleep(for: .seconds(1))
            router.showUploadOffer = true
        }
    }

    /// Unpairs: removes the server's series from this device (they stay on the PC).
    func disconnect() {
        guard let s = server else { return }
        forget(s)
        settings.librarySource = .device
    }

    private func forget(_ s: HomeServer) {
        eventsTask?.cancel()
        eventsTask = nil
        let sid = s.id
        let series = (try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.serverID == sid }))) ?? []
        for x in series {
            for v in x.volumes { try? FileManager.default.removeItem(at: v.thumbnailURL) }
            context.delete(x)
        }
        try? FileManager.default.removeItem(at: PageStore.cacheRoot.appendingPathComponent(s.serverUUID))
        try? FileManager.default.removeItem(at: PageStore.offlineRoot.appendingPathComponent(s.serverUUID))
        Keychain.set(nil, for: Self.keyName(s))
        context.delete(s)
        try? context.save()
        server = nil
        ClientBox.shared.client = nil
        RemoteCovers.update(nil)
        connection = .none
    }

    private func isTailscale(_ url: URL) -> Bool {
        guard let h = url.host else { return false }
        if h.hasSuffix(".ts.net") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64..<128).contains(parts[1])
    }

    // MARK: - Connecting

    /// Finds an address that answers: the one that worked last, the home address, then Tailscale.
    func connect() {
        guard !AppEnvironment.isDemo, let s = server, connectTask == nil else { return }
        guard let key = Keychain.get(Self.keyName(s)) else {
            connection = .offline("Pair this device again.")
            return
        }
        if case .online = connection, eventsTask != nil { return }
        connection = .connecting
        let candidates = [s.lastAddress, s.lanAddress, s.tailscaleAddress, s.address].compactMap { $0 }
        let wanted = s.serverUUID
        connectTask = Task {
            defer { connectTask = nil }
            var seen = Set<String>()
            for address in candidates {
                guard let base = ServerClient.url(for: address), seen.insert(base.absoluteString).inserted else { continue }
                let c = ServerClient(base: base, key: key)
                guard let info = try? await c.info(timeout: isTailscale(base) ? 8 : 3), info.id == wanted else { continue }
                ClientBox.shared.client = c
                RemoteCovers.update(c)
                s.lastAddress = base.absoluteString
                s.name = info.name
                s.version = info.version
                connection = .online(viaTailscale: isTailscale(base))
                lastError = nil
                await refreshMe()
                await sync()
                startEvents()
                return
            }
            ClientBox.shared.client = nil
            RemoteCovers.update(nil)
            connection = .offline("Can’t reach \(s.name)")
        }
    }

    func retry() {
        connection = .none
        connect()
    }

    func appBecameActive() {
        guard isPaired else { return }
        if let c = client { RemoteCovers.update(c) }
        connect()
        PageStore.trim(limit: Int64(settings.streamCacheMB) << 20)
    }

    func appWentToBackground() {
        flushNow()
    }

    private func refreshMe() async {
        guard let c = client, let s = server, let me = try? await c.me() else { return }
        if let lan = me.server.lan.first { s.lanAddress = lan }
        if let ts = me.server.tailscale { s.tailscaleAddress = ts }
        updateAvailable = me.server.updateAvailable
        s.deviceID = me.deviceId
        if let root = me.server.root { s.rootPath = root }
        try? context.save()
    }

    private func startEvents() {
        eventsTask?.cancel()
        guard let c = client else { return }
        let myDevice = server?.deviceID ?? -1
        eventsTask = Task {
            do {
                for try await e in c.events() {
                    if Task.isCancelled { return }
                    switch e.type {
                    case "progress":
                        if e.deviceId != myDevice { await sync() }
                    case "library", "changed":
                        await sync()
                    default:
                        break
                    }
                }
            } catch {}
            guard !Task.isCancelled else { return }
            // The connection dropped: find the server again (it may have moved from Wi-Fi to Tailscale).
            eventsTask = nil
            try? await Task.sleep(for: .seconds(3))
            if UIApplication.shared.applicationState != .background {
                connection = .none
                connect()
            }
        }
    }

    // MARK: - Pulling changes

    func sync() async {
        guard let c = client, let s = server else { return }
        if isSyncing {
            syncAgain = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            do {
                let payload = try await c.sync(since: s.lastSeq)
                apply(payload, server: s)
                s.lastSyncAt = Date()
                try? context.save()
            } catch {
                lastError = error.localizedDescription
                if (error as? ServerError)?.status == 401 { connection = .offline("This device was signed out on the server. Pair it again.") }
                return
            }
        } while syncAgain
        await flush()
        await fetchCovers()
    }

    private func fetchCovers() async {
        guard settings.mangaDexCovers, let metadata, let s = server else { return }
        let sid = s.id
        let list = (try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.serverID == sid }))) ?? []
        for x in list {
            guard let id = x.anilistID, x.volumeCovers.isEmpty, coversTried.insert(id).inserted else { continue }
            await metadata.fetchMangaDex(for: x)
        }
    }

    private func apply(_ p: SyncPayload, server s: HomeServer) {
        let sid = s.id
        let tag = s.serverUUID
        var seriesByRemote: [Int: Series] = [:]
        for x in (try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.serverID == sid }))) ?? [] {
            if let r = x.remoteID { seriesByRemote[r] = x }
        }
        var volumesByRemote: [Int: Volume] = [:]
        for x in (try? context.fetch(FetchDescriptor<Volume>(predicate: #Predicate { $0.serverID == sid }))) ?? [] {
            if let r = x.remoteID { volumesByRemote[r] = x }
        }
        // Libraries
        var libs = Dictionary(uniqueKeysWithValues: zip(s.libraryIDs, s.libraries))
        for l in p.libraries {
            if l.deleted { libs[l.id] = nil } else { libs[l.id] = l.name }
        }
        let sortedLibs = libs.sorted { $0.key < $1.key }
        s.libraryIDs = sortedLibs.map(\.key)
        s.libraries = sortedLibs.map(\.value)

        // Series
        for dto in p.series {
            if dto.deleted || dto.hidden {
                if let x = seriesByRemote.removeValue(forKey: dto.id) {
                    for v in x.volumes {
                        if let r = v.remoteID {
                            volumesByRemote[r] = nil
                            PageStore.removeAll(server: tag, remoteID: r)
                        }
                        try? FileManager.default.removeItem(at: v.thumbnailURL)
                    }
                    context.delete(x)
                }
                continue
            }
            let x: Series
            if let existing = seriesByRemote[dto.id] {
                x = existing
            } else {
                x = Series(fileTitle: dto.folderName)
                x.serverID = sid
                x.remoteID = dto.id
                x.addedAt = Date(ms: dto.added)
                context.insert(x)
                seriesByRemote[dto.id] = x
            }
            // The folder on the PC; uploads into this series go there.
            x.fileTitle = dto.folderName
            x.fileKey = FileNameParser.key(for: dto.folderName)
            x.remoteLibraryID = dto.libraryId
            x.isMagazine = dto.kind == "magazine"
            Self.fill(x, media: dto.anilist)
            if dto.titleEdited || (dto.anilist == nil && dto.title != dto.folderName) {
                // Renamed in the app, or named by ComicInfo.xml.
                x.englishTitle = dto.title
                x.romajiTitle = dto.title
            }
            switch dto.matchState {
            case "auto", "manual": x.matchState = dto.anilist == nil ? .needsReview : .matched
            case "review", "none": x.matchState = x.isMagazine ? .keptUnmatched : .needsReview
            case "kept": x.matchState = .keptUnmatched
            default: x.matchState = x.isMagazine ? .keptUnmatched : .pending
            }
            x.candidates = (dto.candidates ?? []).map { c in
                AniListMedia(id: c.id, title: c.title, synonyms: nil, format: c.format, status: c.status, volumes: c.volumes, chapters: nil,
                             startDate: AniListMedia.FuzzyDate(year: c.year),
                             coverImage: AniListMedia.Cover(extraLarge: nil, large: c.cover, color: nil),
                             genres: nil, averageScore: nil, isAdult: nil, description: nil, staff: nil, confidence: c.score)
            }
            if x.matchState != .needsReview { x.candidatesData = nil }
        }

        // Volumes
        var added = 0
        for dto in p.volumes {
            if dto.deleted {
                if let v = volumesByRemote.removeValue(forKey: dto.id) {
                    PageStore.removeAll(server: tag, remoteID: dto.id)
                    try? FileManager.default.removeItem(at: v.thumbnailURL)
                    context.delete(v)
                }
                continue
            }
            guard let parent = seriesByRemote[dto.seriesId] else { continue }
            let v: Volume
            if let existing = volumesByRemote[dto.id] {
                v = existing
                if v.remoteVersion != dto.version {
                    // The file changed on the PC: its pages may be different.
                    PageStore.removeAll(server: tag, remoteID: dto.id)
                    try? FileManager.default.removeItem(at: v.thumbnailURL)
                    v.isDownloaded = false
                }
            } else {
                v = Volume(fileName: dto.name, relativePath: ".remote/\(tag)/\(dto.id)", kind: Self.kind(dto.format))
                v.serverID = sid
                v.remoteID = dto.id
                v.addedAt = Date(ms: dto.added)
                context.insert(v)
                volumesByRemote[dto.id] = v
                if !p.full { added += 1 }
            }
            if v.series !== parent { v.series = parent }
            v.fileName = dto.name
            v.kindRaw = Self.kind(dto.format).rawValue
            v.number = dto.number
            v.issueYear = dto.issueYear
            v.issueNumber = dto.issueNumber
            v.pageCount = dto.pageCount
            v.fileSize = dto.size
            v.remoteVersion = dto.version
            if let n = dto.number, v.coverURL == nil, let c = parent.volumeCovers[Volume.format(n)] { v.coverURL = c }
            if let e = dto.error {
                v.problem = .unreadablePages
                v.problemDetail = e
            } else if v.problem != nil {
                v.problem = nil
                v.problemDetail = nil
            }
        }
        if added > 0 { lastAdded = (added, Date()) }

        if p.full {
            // A full listing: anything not in it is gone from the server.
            let liveSeries = Set(p.series.filter { !$0.deleted && !$0.hidden }.map(\.id))
            let liveVolumes = Set(p.volumes.filter { !$0.deleted }.map(\.id))
            for (r, v) in volumesByRemote where !liveVolumes.contains(r) {
                PageStore.removeAll(server: tag, remoteID: r)
                context.delete(v)
                volumesByRemote[r] = nil
            }
            for (r, x) in seriesByRemote where !liveSeries.contains(r) {
                context.delete(x)
                seriesByRemote[r] = nil
            }
        }

        // Progress: newest change wins
        let openVolume = router.readingVolume
        for dto in p.progress {
            guard let v = volumesByRemote[dto.volumeId] else { continue }
            let localDirty = v.currentPage != v.syncedPage || v.isFinished != v.syncedFinished
            let localTime = v.progressUpdatedAt?.ms ?? 0
            if localDirty && localTime > dto.updated { continue }
            let fromOther = dto.device != nil && dto.device != deviceName
            if let open = openVolume, open.id == v.id {
                // The reader has it open: ask instead of moving the page.
                v.syncedPage = dto.page
                v.syncedFinished = dto.finished
                if fromOther && abs(dto.page - v.currentPage) > 1 && dto.updated > localTime {
                    jump = JumpPrompt(volumeID: v.id, page: dto.page, device: dto.device ?? "another device", date: Date(ms: dto.updated))
                }
                continue
            }
            v.currentPage = min(max(0, dto.page), max(0, v.pageCount - 1))
            v.isFinished = dto.finished
            if dto.finished && v.finishedAt == nil { v.finishedAt = Date(ms: dto.updated) }
            if !dto.finished { v.finishedAt = nil }
            v.syncedPage = v.currentPage
            v.syncedFinished = v.isFinished
            v.progressUpdatedAt = Date(ms: dto.updated)
            v.progressDevice = fromOther ? dto.device : nil
            let when = Date(ms: dto.updated)
            if dto.page > 0 || dto.finished {
                if (v.lastReadAt ?? .distantPast) < when { v.lastReadAt = when }
                if let ser = v.series, (ser.lastReadAt ?? .distantPast) < when { ser.lastReadAt = when }
            }
        }

        // Status, score, reading mode
        for dto in p.seriesState {
            guard let x = seriesByRemote[dto.seriesId] else { continue }
            let dirty = x.syncedState != Self.stateKey(x)
            if dirty && (x.stateUpdatedAt?.ms ?? 0) > dto.updated { continue }
            x.readingStatus = dto.status.flatMap(ReadingStatus.init(rawValue:))
            x.score = dto.score.map { Int(($0 / 2).rounded()) } ?? 0
            x.readingModeRaw = dto.readingMode
            x.syncedState = Self.stateKey(x)
            x.stateUpdatedAt = Date(ms: dto.updated)
        }

        // Bookmarks
        for dto in p.bookmarks {
            guard let v = volumesByRemote[dto.volumeId] else { continue }
            if dto.deleted {
                v.bookmarks.removeAll { $0 == dto.page }
                v.syncedBookmarks.removeAll { $0 == dto.page }
            } else {
                if !v.bookmarks.contains(dto.page) { v.bookmarks.append(dto.page); v.bookmarks.sort() }
                if !v.syncedBookmarks.contains(dto.page) { v.syncedBookmarks.append(dto.page) }
            }
        }

        // Reading sessions from other devices, for stats
        if !p.sessions.isEmpty {
            let known = Set(((try? context.fetch(FetchDescriptor<ReadingSession>())) ?? []).map(\.id))
            for dto in p.sessions {
                guard let id = UUID(uuidString: dto.id), !known.contains(id), let v = volumesByRemote[dto.volumeId] else { continue }
                let start = Date(ms: dto.started)
                let r = ReadingSession(start: start, seconds: max(0, Double(dto.ended - dto.started) / 1000), pages: dto.pages,
                                       seriesID: v.series?.id, volumeID: v.id)
                r.id = id
                r.isSynced = true
                context.insert(r)
            }
        }
        // AniList entries hidden from the Library
        if let hidden = p.anilistHidden { shelf?.applyServer(hidden, full: p.full) }

        s.lastSeq = p.seq
    }

    static func kind(_ format: String) -> BookKind {
        switch format {
        case "pdf": .pdf
        case "epub": .epub
        case "folder": .folder
        default: .archive
        }
    }

    static func stateKey(_ s: Series) -> String {
        "\(s.readingStatusRaw ?? "-")|\(s.score)|\(s.readingModeRaw ?? "-")"
    }

    /// Titles, cover and details from the AniList entry the server matched.
    static func fill(_ x: Series, media: AniListMedia?) {
        guard let m = media else {
            x.anilistID = nil
            x.englishTitle = nil
            x.romajiTitle = nil
            x.nativeTitle = nil
            x.coverURL = nil
            return
        }
        if x.anilistID != m.id {
            x.mangaDexID = nil
            x.volumeCovers = [:]
            for v in x.volumes { v.coverURL = nil }
        }
        x.anilistID = m.id
        x.englishTitle = m.title.english
        x.romajiTitle = m.title.romaji
        x.nativeTitle = m.title.native
        x.synonyms = m.synonyms ?? []
        x.format = m.format
        x.publishingStatus = m.status
        if x.totalVolumes == nil || m.status == "FINISHED" { x.totalVolumes = m.volumes ?? x.totalVolumes }
        x.authors = m.authors.isEmpty ? nil : m.authors.joined(separator: ", ")
        x.genres = m.genres ?? []
        x.averageScore = m.averageScore
        x.summary = m.plainDescription
        x.startYear = m.startDate?.year
        x.isAdult = m.isAdult ?? false
        x.coverURL = m.coverURL?.absoluteString
        x.metadataUpdatedAt = Date()
    }

    // MARK: - Sending changes

    /// Called after progress or status changes; sends them shortly after (or when back online).
    /// "Don't Show in Library" changed: send it soon.
    func hiddenChanged() {
        scheduleFlush(after: 0.5)
    }

    /// Where a series' folder is on the PC (D:\BookServer\Manga\Berserk), when the server said where its book folder is.
    func pcPath(library: String?, folder: String) -> String? {
        guard var root = server?.rootPath, !root.isEmpty else { return nil }
        while root.hasSuffix("\\") || root.hasSuffix("/") { root.removeLast() }
        return ([root] + [library, folder].compactMap { $0 }).joined(separator: "\\")
    }

    func libraryName(_ id: Int?) -> String? {
        guard let id, let s = server else { return nil }
        return zip(s.libraryIDs, s.libraries).first { $0.0 == id }?.1
    }

    /// The library a new series would most likely go in: one called Manga, else the first.
    var defaultLibrary: String? {
        guard let s = server else { return nil }
        return s.libraries.first { $0.localizedCaseInsensitiveCompare("Manga") == .orderedSame } ?? s.libraries.first
    }

    func changed(_ series: Series) {
        guard series.isRemote else { return }
        if series.syncedState != Self.stateKey(series) {
            series.stateUpdatedAt = Date()
        }
        scheduleFlush(after: 1)
    }

    /// Called as pages turn.
    func pageChanged(_ volume: Volume) {
        guard volume.isRemote else { return }
        volume.progressUpdatedAt = Date()
        volume.progressDevice = nil
        scheduleFlush(after: 3)
    }

    private func scheduleFlush(after seconds: Double) {
        flushTask?.cancel()
        flushTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await flush()
        }
    }

    func flushNow() {
        flushTask?.cancel()
        let id = UIApplication.shared.beginBackgroundTask(withName: "Send reading progress")
        Task {
            await flush()
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private var flushing = false

    func flush() async {
        guard let c = client, let s = server, !flushing else { return }
        flushing = true
        defer { flushing = false }
        for (id, value) in shelf?.pending ?? [:] {
            do {
                try await c.putHidden(mediaID: id, hidden: value)
                shelf?.sent(id, value: value)
            } catch {
                // A server before 0.1.3 doesn't know the list: it stays on this device.
                if (error as? ServerError)?.status == 404 { shelf?.sent(id, value: value) } else { noteFailure(error); return }
            }
        }
        let sid = s.id
        let volumes = (try? context.fetch(FetchDescriptor<Volume>(predicate: #Predicate { $0.serverID == sid }))) ?? []
        let openID = router.readingVolume?.id
        for v in volumes {
            guard let rid = v.remoteID else { continue }
            if v.currentPage != v.syncedPage || v.isFinished != v.syncedFinished {
                let updated = (v.progressUpdatedAt ?? Date()).ms
                let page = v.currentPage, finished = v.isFinished
                do {
                    let reply = try await c.putProgress(volume: rid, page: page, pageCount: v.pageCount, finished: finished, updated: updated)
                    if reply.accepted {
                        v.syncedPage = page
                        v.syncedFinished = finished
                    } else if let p = reply.progress {
                        // Changed later on another device.
                        v.syncedPage = p.page
                        v.syncedFinished = p.finished
                        if v.id != openID {
                            v.currentPage = min(max(0, p.page), max(0, v.pageCount - 1))
                            v.isFinished = p.finished
                            v.progressUpdatedAt = Date(ms: p.updated)
                        }
                    }
                } catch {
                    noteFailure(error)
                    return
                }
            }
            if Set(v.bookmarks) != Set(v.syncedBookmarks) {
                let now = Date().ms
                let add = Set(v.bookmarks).subtracting(v.syncedBookmarks)
                let remove = Set(v.syncedBookmarks).subtracting(v.bookmarks)
                do {
                    for p in add { try await c.putBookmark(id: "v\(rid)p\(p)", volume: rid, page: p, deleted: false, updated: now) }
                    for p in remove { try await c.putBookmark(id: "v\(rid)p\(p)", volume: rid, page: p, deleted: true, updated: now) }
                    v.syncedBookmarks = v.bookmarks
                } catch {
                    noteFailure(error)
                    return
                }
            }
        }
        let series = (try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.serverID == sid }))) ?? []
        for x in series {
            guard let rid = x.remoteID else { continue }
            let key = Self.stateKey(x)
            if x.syncedState != key {
                let updated = Date().ms
                do {
                    try await c.putState(series: rid, status: x.readingStatusRaw, score: x.score > 0 ? Double(x.score * 2) : nil,
                                         readingMode: x.readingModeRaw, updated: updated)
                    x.syncedState = key
                    x.stateUpdatedAt = Date(ms: updated)
                } catch {
                    noteFailure(error)
                    return
                }
            }
        }
        // Reading sessions on server volumes, for stats on every device
        let unsent = ((try? context.fetch(FetchDescriptor<ReadingSession>(predicate: #Predicate { !$0.isSynced }))) ?? [])
        let byID = Dictionary(volumes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var batch: [[String: Any]] = []
        var sent: [ReadingSession] = []
        for r in unsent {
            guard let vid = r.volumeID, let v = byID[vid], let rid = v.remoteID else { continue }
            batch.append(["id": r.id.uuidString, "volumeId": rid, "started": r.start.ms,
                          "ended": r.start.addingTimeInterval(r.seconds).ms, "pages": r.pages])
            sent.append(r)
        }
        if !batch.isEmpty {
            do {
                try await c.postSessions(batch)
                for r in sent { r.isSynced = true }
            } catch {
                noteFailure(error)
            }
        }
        try? context.save()
    }

    private func noteFailure(_ error: Error) {
        lastError = error.localizedDescription
        if (error as? ServerError)?.status == 0 {
            connection = .offline("Can’t reach \(serverName)")
            ClientBox.shared.client = nil
        }
        try? context.save()
    }

    // MARK: - Opening a volume

    /// Pulls the newest position before the reader opens, so it starts where you left off on any device.
    func prepareToRead(_ volume: Volume) async {
        guard volume.isRemote, isOnline else { return }
        let task = Task { await sync() }
        _ = await withTaskGroup(of: Void.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(for: .seconds(2)) }
            await group.next()
            group.cancelAll()
        }
    }

    func book(for volume: Volume) throws -> RemoteBook {
        guard let s = server, let rid = volume.remoteID else { throw BookError.unreadable }
        let book = RemoteBook(server: s.serverUUID, remoteID: rid, version: volume.remoteVersion, pageCount: volume.pageCount)
        if !isOnline && !book.hasPage(min(volume.currentPage, max(0, volume.pageCount - 1))) {
            throw BookError.unsupported("Can’t reach \(s.name). Download volumes for offline to read them away from home.")
        }
        if volume.pageCount == 0 { throw BookError.noPages }
        return book
    }

    // MARK: - Library actions

    func hide(_ series: Series) async throws {
        guard let c = client, let rid = series.remoteID else { throw ServerError.unreachable }
        try await c.hide(rid)
        await sync()
    }

    func deleteFromPC(_ series: Series) async throws {
        guard let c = client, let rid = series.remoteID else { throw ServerError.unreachable }
        try await c.deleteFromPC(rid)
        await sync()
    }

    func setMatch(_ series: Series, anilistID: Int?) async throws {
        guard let c = client, let rid = series.remoteID else { throw ServerError.unreachable }
        let body: [String: Any] = if let anilistID { ["anilistId": anilistID] } else { ["clearMatch": true] }
        try await c.editSeries(rid, body)
        await sync()
    }

    func rename(_ series: Series, to title: String?) async throws {
        guard let c = client, let rid = series.remoteID else { throw ServerError.unreachable }
        let body: [String: Any] = if let title { ["title": title] } else { ["clearTitle": true] }
        try await c.editSeries(rid, body)
        await sync()
    }

    func setNumber(_ volume: Volume, _ number: Double?) async throws {
        guard let c = client, let rid = volume.remoteID else { throw ServerError.unreachable }
        try await c.editVolume(rid, number: number)
    }

    func merge(_ series: Series, into target: Series) async throws {
        guard let c = client, let a = series.remoteID, let b = target.remoteID else { throw ServerError.unreachable }
        try await c.merge(a, into: b)
        await sync()
    }

    /// The app signed in to AniList: the server keeps the list up to date from now on.
    func handOverAniList(token: String?) {
        guard let c = client else { return }
        Task {
            if let token { try? await c.connectAniList(token: token) } else { try? await c.disconnectAniList() }
        }
    }

    // MARK: - Offline downloads

    func download(_ volume: Volume) {
        guard let s = server, let rid = volume.remoteID, downloads[volume.id] == nil, !volume.isDownloaded else { return }
        let book = RemoteBook(server: s.serverUUID, remoteID: rid, version: volume.remoteVersion, pageCount: volume.pageCount)
        let dir = PageStore.offlineDir(server: s.serverUUID, remoteID: rid, version: volume.remoteVersion)
        let count = volume.pageCount
        let vid = volume.id
        downloads[vid] = 0
        Task {
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                dir.ensuringDirectory()
                for i in 0..<count {
                    let file = dir.appendingPathComponent(PageStore.pageName(i))
                    if FileManager.default.fileExists(atPath: file.path) { continue }
                    guard let data = book.data(at: i) else { return false }
                    try? data.write(to: file, options: .atomic)
                    if i % 8 == 0 {
                        let p = Double(i + 1) / Double(max(count, 1))
                        await MainActor.run { self.downloads[vid] = p }
                    }
                }
                return true
            }.value
            downloads[vid] = nil
            if ok {
                volume.isDownloaded = true
                try? context.save()
            } else {
                lastError = "Some pages couldn’t be downloaded. Try again on your home Wi-Fi."
            }
        }
    }

    func download(_ series: Series) {
        for v in series.sortedVolumes where !v.isDownloaded && v.problem == nil { download(v) }
    }

    func removeDownload(_ volume: Volume) {
        guard let s = server, let rid = volume.remoteID else { return }
        PageStore.removeOffline(server: s.serverUUID, remoteID: rid, version: volume.remoteVersion)
        volume.isDownloaded = false
        try? context.save()
    }

    func removeDownloads(_ series: Series) {
        for v in series.volumes where v.isDownloaded { removeDownload(v) }
    }

    // MARK: - Uploads

    /// Uploads files to <library>\<series>. Each shows up in the library as soon as the server has it.
    func upload(_ urls: [URL], library: String, series: String?) {
        let fresh = urls.map { u -> (URL, UploadJob) in
            let size = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return (u, UploadJob(name: u.lastPathComponent, size: size))
        }
        if uploads.allSatisfy({ $0.state == .done || $0.state == .failed }) { uploads.removeAll() }
        uploads += fresh.map(\.1)
        Task {
            for (url, job) in fresh {
                let name = series ?? FileNameParser.parse(url.lastPathComponent).series
                _ = await uploadOne(url, jobID: job.id, library: library, series: name)
            }
        }
    }

    /// Sends one file; returns the server's path for it ("Manga\Series\File.cbz").
    func uploadOne(_ url: URL, jobID: UUID, library: String, series: String) async -> String? {
        guard let c = client else {
            update(jobID) { $0.state = .failed; $0.error = "Not connected" }
            return nil
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        var file = url
        var temp: URL?
        if url.hasDirectoryPath || url.isDirectory {
            // A folder of images goes up as a CBZ.
            let zip = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent + ".cbz")
            try? FileManager.default.removeItem(at: zip)
            do {
                try FileManager.default.zipItem(at: url, to: zip, shouldKeepParent: false)
            } catch {
                update(jobID) { $0.state = .failed; $0.error = "Couldn’t pack the folder" }
                return nil
            }
            file = zip
            temp = zip
        }
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        update(jobID) { $0.state = .uploading; $0.size = file.allocatedSize }
        do {
            let reply = try await c.upload(file: file, library: library, series: series, filename: file.lastPathComponent) { p in
                Task { @MainActor in self.update(jobID) { $0.progress = p } }
            }
            update(jobID) { $0.state = .done; $0.progress = 1 }
            return reply.path
        } catch {
            update(jobID) { $0.state = .failed; $0.error = error.localizedDescription }
            return nil
        }
    }

    private func update(_ id: UUID, _ change: (inout UploadJob) -> Void) {
        if let i = uploads.firstIndex(where: { $0.id == id }) { change(&uploads[i]) }
    }

    /// "Move this iPhone's library": uploads each local series and carries progress, ratings and bookmarks over.
    func moveLocalLibrary(_ list: [Series], library: String) async {
        struct Pending { var volume: Volume; var folder: String; var stem: String }
        var pending: [Pending] = []
        var items: [(Volume, UploadJob, String)] = []
        for s in list {
            let folder = s.title(.romaji)
            for v in s.sortedVolumes where v.problem == nil {
                let job = UploadJob(name: v.fileName, size: v.fileSize)
                items.append((v, job, folder))
            }
        }
        if uploads.allSatisfy({ $0.state == .done || $0.state == .failed }) { uploads.removeAll() }
        uploads += items.map(\.1)
        for (v, job, folder) in items {
            guard let path = await uploadOne(v.fileURL, jobID: job.id, library: library, series: folder) else { continue }
            // "Manga\Series\File.cbz": the server may have cleaned up the names.
            let parts = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
            let file = parts.last ?? v.fileName
            let dir = parts.count >= 2 ? parts[parts.count - 2] : folder
            pending.append(Pending(volume: v, folder: dir, stem: (file as NSString).deletingPathExtension))
        }
        // Wait for the server to pick the files up, then copy progress onto its volumes.
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(3))
            await sync()
            guard let s = server else { return }
            let sid = s.id
            let remote = (try? context.fetch(FetchDescriptor<Volume>(predicate: #Predicate { $0.serverID == sid }))) ?? []
            var left: [Pending] = []
            for p in pending {
                guard let r = remote.first(where: { $0.fileName == p.stem && $0.series?.fileTitle == p.folder }) else {
                    left.append(p)
                    continue
                }
                let l = p.volume
                if l.currentPage > 0 || l.isFinished {
                    r.currentPage = min(l.currentPage, max(0, r.pageCount - 1))
                    r.isFinished = l.isFinished
                    r.finishedAt = l.finishedAt
                    r.lastReadAt = l.lastReadAt
                    r.progressUpdatedAt = l.lastReadAt ?? Date()
                }
                r.bookmarks = l.bookmarks
                r.readingSeconds = l.readingSeconds
                r.sittings = l.sittings
                if let rs = r.series, let ls = l.series {
                    if rs.readingStatus == nil { rs.readingStatus = ls.readingStatus }
                    if rs.score == 0 { rs.score = ls.score }
                    if rs.readingModeRaw == nil { rs.readingModeRaw = ls.readingModeRaw }
                    rs.lastReadAt = max(rs.lastReadAt ?? .distantPast, ls.lastReadAt ?? .distantPast)
                    let lid = l.id, rid = r.id, rsid = rs.id
                    for session in (try? context.fetch(FetchDescriptor<ReadingSession>(predicate: #Predicate { $0.volumeID == lid }))) ?? [] {
                        session.volumeID = rid
                        session.seriesID = rsid
                        session.isSynced = false
                    }
                }
            }
            pending = left
            try? context.save()
            if pending.isEmpty { break }
        }
        await flush()
    }
}

/// Server cover URLs for volumes, readable from model extensions.
enum RemoteCovers {
    nonisolated(unsafe) private static var client: ServerClient?
    private static let lock = NSLock()

    static func update(_ c: ServerClient?) {
        lock.lock(); client = c; lock.unlock()
    }

    static func url(for volume: Int, version: Int) -> URL? {
        lock.lock(); defer { lock.unlock() }
        // Offline, covers still come from the disk cache (it ignores the address).
        let u = client?.coverURL(volume: volume) ?? URL(string: "http://offline.invalid/api/v1/volumes/\(volume)/cover")
        guard let u, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "v", value: String(version))]
        return c.url
    }
}
