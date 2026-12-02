import Foundation
import SwiftData

enum MatchState: String, Codable {
    /// Not looked up yet, or waiting for the network.
    case pending
    case matched
    case needsReview
    /// The person chose to keep it without AniList details.
    case keptUnmatched
}

/// Reading statuses use AniList's names so they map one to one once an account is connected.
enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case reading, planning, completed, paused, dropped
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var aniList: String {
        switch self {
        case .reading: "CURRENT"
        case .planning: "PLANNING"
        case .completed: "COMPLETED"
        case .paused: "PAUSED"
        case .dropped: "DROPPED"
        }
    }
    init?(aniList: String) {
        switch aniList {
        case "CURRENT", "REPEATING": self = .reading
        case "PLANNING": self = .planning
        case "COMPLETED": self = .completed
        case "PAUSED": self = .paused
        case "DROPPED": self = .dropped
        default: return nil
        }
    }
}

enum VolumeKind: String, Codable, CaseIterable {
    case volume, chapters, special, duplicate
}

enum VolumeProblem: String, Codable {
    case unreadablePages, passwordNeeded, drm, missingFile
}

enum BookKind: String, Codable {
    case archive, pdf, epub, folder
}

@Model
final class Series {
    @Attribute(.unique) var id: UUID
    /// Series name read from the file names, before any AniList match.
    var fileTitle: String
    /// Normalised `fileTitle`, used to put new files into the right series.
    var fileKey: String

    var englishTitle: String?
    var romajiTitle: String?
    var nativeTitle: String?
    var synonyms: [String] = []

    var anilistID: Int?
    var mangaDexID: String?
    var matchStateRaw: String = MatchState.pending.rawValue
    var matchConfidence: Double = 0
    /// AniList candidates for Needs Review, encoded `[AniListMedia]`.
    var candidatesData: Data?

    var format: String?
    var publishingStatus: String?
    /// Total volumes when finished, or volumes out so far while releasing (from MangaDex).
    var totalVolumes: Int?
    var authors: String?
    var genres: [String] = []
    var averageScore: Int?
    var summary: String?
    var startYear: Int?
    var isAdult: Bool = false
    var markedAdult: Bool = false
    var coverURL: String?
    /// MangaDex covers for volumes not in the library, keyed by volume number ("4", "7").
    var volumeCovers: [String: String] = [:]

    var readingStatusRaw: String?
    /// 0 when unrated, otherwise 1–5.
    var score: Int = 0
    var addedAt: Date
    var lastReadAt: Date?
    var metadataUpdatedAt: Date?
    /// "strip" for webtoons, nil for paged.
    var readingModeRaw: String?

    // Home Server: set when this series lives on a BookReader Server and streams from it.
    /// The paired `HomeServer.id`.
    var serverID: UUID?
    /// The series id on the server.
    var remoteID: Int?
    var isMagazine: Bool = false
    /// Status, score and mode last sent to or read from the server, to spot local changes.
    var syncedState: String?
    var stateUpdatedAt: Date?
    /// The server library it's in.
    var remoteLibraryID: Int?

    @Relationship(deleteRule: .cascade, inverse: \Volume.series) var volumes: [Volume] = []
    @Relationship(inverse: \LibraryCollection.series) var collections: [LibraryCollection] = []

    init(fileTitle: String) {
        self.id = UUID()
        self.fileTitle = fileTitle
        self.fileKey = FileNameParser.key(for: fileTitle)
        self.addedAt = Date()
    }

    var matchState: MatchState {
        get { MatchState(rawValue: matchStateRaw) ?? .pending }
        set { matchStateRaw = newValue.rawValue }
    }

    var readingStatus: ReadingStatus? {
        get { readingStatusRaw.flatMap(ReadingStatus.init(rawValue:)) }
        set { readingStatusRaw = newValue?.rawValue }
    }

    var isStrip: Bool {
        get { readingModeRaw == "strip" }
        set { readingModeRaw = newValue ? "strip" : nil }
    }

    var isAdultContent: Bool { isAdult || markedAdult }

    var isRemote: Bool { serverID != nil }

    func title(_ language: TitleLanguage) -> String {
        switch language {
        case .english: englishTitle ?? romajiTitle ?? nativeTitle ?? fileTitle
        case .romaji: romajiTitle ?? englishTitle ?? fileTitle
        case .native: nativeTitle ?? romajiTitle ?? englishTitle ?? fileTitle
        }
    }

    /// Volumes that count toward progress: duplicates are left out.
    var readableVolumes: [Volume] {
        volumes.filter { $0.kind != .duplicate }.sorted(by: Volume.order)
    }

    var sortedVolumes: [Volume] { volumes.sorted(by: Volume.order) }

    var readCount: Int { readableVolumes.filter(\.isFinished).count }

    var isFinishedReading: Bool {
        let v = readableVolumes
        return !v.isEmpty && v.allSatisfy(\.isFinished)
    }

    /// The volume "Continue" opens: the one read most recently, else the first unread one.
    var continueVolume: Volume? {
        let v = readableVolumes.filter { $0.problem == nil }
        if let recent = v.filter({ !$0.isFinished && $0.lastReadAt != nil }).max(by: { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }) {
            return recent
        }
        return v.first { !$0.isFinished }
    }

    /// Whole volume numbers in the library.
    var ownedNumbers: Set<Int> {
        Set(volumes.compactMap { v in v.kind == .volume ? v.number.map { Int($0) } : nil })
    }

    /// Volume numbers that exist (per AniList / MangaDex) but aren't in the library. Magazines never miss any.
    var missingNumbers: [Int] {
        guard !isMagazine, let total = totalVolumes, total > 0, total < 500 else { return [] }
        let owned = ownedNumbers
        return (1...total).filter { !owned.contains($0) }
    }

    /// "2 of 5 read", "All 3 read", "2 volumes".
    var progressText: String {
        let v = readableVolumes
        let read = v.filter(\.isFinished).count
        if !v.isEmpty && read == v.count { return v.count == 1 ? "Read" : "All \(v.count) read" }
        let started = v.contains { $0.currentPage > 0 }
        if read > 0 || started { return "\(read) of \(max(v.count, totalVolumes ?? 0)) read" }
        return v.count == 1 ? "1 volume" : "\(v.count) volumes"
    }

    /// 0…1 across the series, used for the bar under a cover.
    var progress: Double {
        let v = readableVolumes
        guard !v.isEmpty else { return 0 }
        return v.reduce(0) { $0 + $1.progress } / Double(v.count)
    }

    var candidates: [AniListMedia] {
        get {
            guard let candidatesData else { return [] }
            return (try? JSONDecoder().decode([AniListMedia].self, from: candidatesData)) ?? []
        }
        set { candidatesData = try? JSONEncoder().encode(newValue) }
    }
}

@Model
final class Volume {
    @Attribute(.unique) var id: UUID
    var series: Series?
    var fileName: String
    /// Path relative to Documents.
    var relativePath: String
    var kindRaw: String = BookKind.archive.rawValue
    var number: Double?
    var volumeKindRaw: String = VolumeKind.volume.rawValue
    var chapterRange: String?
    var pageCount: Int = 0
    /// Zero-based page the reader is on.
    var currentPage: Int = 0
    var isFinished: Bool = false
    var finishedAt: Date?
    var lastReadAt: Date?
    var addedAt: Date
    var fileSize: Int64 = 0
    var problemRaw: String?
    var problemDetail: String?
    var bookmarks: [Int] = []
    /// MangaDex cover for this volume number.
    var coverURL: String?
    var readingSeconds: Double = 0
    var sittings: Int = 0
    var isWide: Bool = false

    // Home Server
    var serverID: UUID?
    /// The volume id on the server; pages stream from /api/v1/volumes/<id>/pages/<n>.
    var remoteID: Int?
    /// Changes when the file on the PC changes, so cached pages are thrown away.
    var remoteVersion: Int = 0
    var issueYear: Int?
    var issueNumber: Int?
    /// The page and finished state the server last knew about; -1 when never synced.
    var syncedPage: Int = -1
    var syncedFinished: Bool = false
    var progressUpdatedAt: Date?
    /// The device that last moved the page, when it wasn't this one ("iPad").
    var progressDevice: String?
    var syncedBookmarks: [Int] = []
    /// Every page is saved on this device for reading without the server.
    var isDownloaded: Bool = false

    init(fileName: String, relativePath: String, kind: BookKind) {
        self.id = UUID()
        self.fileName = fileName
        self.relativePath = relativePath
        self.kindRaw = kind.rawValue
        self.addedAt = Date()
    }

    var bookKind: BookKind { BookKind(rawValue: kindRaw) ?? .archive }

    var kind: VolumeKind {
        get { VolumeKind(rawValue: volumeKindRaw) ?? .volume }
        set { volumeKindRaw = newValue.rawValue }
    }

    var problem: VolumeProblem? {
        get { problemRaw.flatMap(VolumeProblem.init(rawValue:)) }
        set { problemRaw = newValue?.rawValue }
    }

    var fileURL: URL { AppPaths.url(forRelativePath: relativePath) }
    var isRemote: Bool { remoteID != nil }
    var thumbnailURL: URL { AppPaths.thumbnail(for: id) }

    var progress: Double {
        if isFinished { return 1 }
        guard pageCount > 1 else { return 0 }
        return min(1, Double(currentPage) / Double(pageCount - 1))
    }

    var isUnread: Bool { !isFinished && currentPage == 0 }

    /// "Vol. 5", "Vol. 5.5", "Ch. 21–26", "Special", "2026 · #52", or the file name.
    var label: String {
        if let issueNumber {
            return issueYear.map { "\($0) · #\(issueNumber)" } ?? "#\(issueNumber)"
        }
        switch kind {
        case .chapters:
            if let chapterRange { return "Ch. \(chapterRange)" }
        case .special:
            if let number { return "Vol. \(Self.format(number)) Special" }
            return "Special"
        default:
            break
        }
        if let number { return "Vol. \(Self.format(number))" }
        return (fileName as NSString).deletingPathExtension
    }

    /// "p. 112 of 192".
    var pageText: String { "p. \(currentPage + 1) of \(pageCount)" }

    static func format(_ n: Double) -> String {
        n.rounded() == n ? String(Int(n)) : String(format: "%g", n)
    }

    static func order(_ a: Volume, _ b: Volume) -> Bool {
        switch (a.number, b.number) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }
    }
}

@Model
final class LibraryCollection {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var series: [Series] = []

    init(name: String) {
        self.id = UUID()
        self.name = name
        self.createdAt = Date()
    }
}

/// One stretch of reading, for Reading Now and Reading Stats.
@Model
final class ReadingSession {
    @Attribute(.unique) var id: UUID
    var start: Date
    var seconds: Double
    var pages: Int
    var seriesID: UUID?
    var volumeID: UUID?
    /// Sent to the Home Server (or came from it).
    var isSynced: Bool = false

    init(start: Date, seconds: Double, pages: Int, seriesID: UUID?, volumeID: UUID?) {
        self.id = UUID()
        self.start = start
        self.seconds = seconds
        self.pages = pages
        self.seriesID = seriesID
        self.volumeID = volumeID
    }
}

enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case komga, kavita, opds, bookreader
    var id: String { rawValue }
    var label: String {
        switch self {
        case .bookreader: "BookReader Server"
        case .komga: "Komga"
        case .kavita: "Kavita"
        case .opds: "OPDS"
        }
    }
}

/// A Komga, Kavita or other OPDS catalogue. The password lives in the keychain.
@Model
final class HomeServer {
    @Attribute(.unique) var id: UUID
    var name: String
    var kindRaw: String
    /// The OPDS catalogue address.
    var address: String
    var username: String
    var libraries: [String] = []
    var addedAt: Date

    // BookReader Server
    /// The server's own id (stays the same whatever address it's reached at).
    var serverUUID: String = ""
    var lanAddress: String?
    var tailscaleAddress: String?
    /// The address that worked last.
    var lastAddress: String?
    var lastSeq: Int = 0
    var deviceID: Int = 0
    var version: String?
    var lastSyncAt: Date?
    /// Server library ids, in the same order as `libraries`.
    var libraryIDs: [Int] = []
    /// The book folder on the PC (each library is a folder in it), to say where missing files go.
    var rootPath: String?

    init(name: String, kind: ServerKind, address: String, username: String) {
        self.id = UUID()
        self.name = name
        self.kindRaw = kind.rawValue
        self.address = address
        self.username = username
        self.addedAt = Date()
    }

    var kind: ServerKind { ServerKind(rawValue: kindRaw) ?? .opds }
}

/// A line in AniList's "Recent activity" list in Settings.
@Model
final class SyncEvent {
    @Attribute(.unique) var id: UUID
    var date: Date
    var seriesTitle: String
    var detail: String
    var seriesID: UUID?
    var isConflict: Bool = false

    init(seriesTitle: String, detail: String, seriesID: UUID?, isConflict: Bool = false) {
        self.id = UUID()
        self.date = Date()
        self.seriesTitle = seriesTitle
        self.detail = detail
        self.seriesID = seriesID
        self.isConflict = isConflict
    }
}

enum AppSchema {
    static let models: [any PersistentModel.Type] = [
        Series.self, Volume.self, LibraryCollection.self, ReadingSession.self, HomeServer.self, SyncEvent.self,
    ]
}
