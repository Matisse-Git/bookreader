import Foundation
import Observation

enum TitleLanguage: String, CaseIterable, Identifiable {
    case english, romaji, native
    var id: String { rawValue }
    var label: String {
        switch self {
        case .english: "English"
        case .romaji: "Romaji"
        case .native: "Japanese"
        }
    }
}

enum ReadingDirection: String, CaseIterable, Identifiable {
    case rightToLeft, leftToRight
    var id: String { rawValue }
    var label: String { self == .rightToLeft ? "Right to Left" : "Left to Right" }
}

enum PageTurnStyle: String, CaseIterable, Identifiable {
    /// `instant` turns without any animation (shown as "None").
    case curl, slide, instant = "none"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .curl: "Curl"
        case .slide: "Slide"
        case .instant: "None"
        }
    }
}

/// One page or two on screen. Auto shows spreads when the screen is wider than tall.
enum PageLayout: String, CaseIterable, Identifiable {
    case auto, single, spread
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Auto"
        case .single: "Single"
        case .spread: "Spread"
        }
    }
}

enum ReaderBackground: String, CaseIterable, Identifiable {
    case black, charcoal, paper, sepia
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Which library the Library tab shows.
enum LibrarySource: String {
    case server, device
}

enum AdultContentMode: String, CaseIterable, Identifiable {
    case show, blur, hide
    var id: String { rawValue }
    var label: String {
        switch self {
        case .show: "Show"
        case .blur: "Blur Covers"
        case .hide: "Hide"
        }
    }
}

/// User preferences, stored in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static var store: UserDefaults = .standard

    var titleLanguage: TitleLanguage = TitleLanguage(rawValue: AppSettings.store.string(forKey: "titleLanguage") ?? "") ?? .english {
        didSet { Self.store.set(titleLanguage.rawValue, forKey: "titleLanguage") }
    }
    var showRomajiSubtitle: Bool = AppSettings.store.object(forKey: "showRomajiSubtitle") as? Bool ?? true {
        didSet { Self.store.set(showRomajiSubtitle, forKey: "showRomajiSubtitle") }
    }
    /// Matches at or above this confidence are applied without asking.
    var autoMatchThreshold: Double = AppSettings.store.object(forKey: "autoMatchThreshold") as? Double ?? 0.85 {
        didSet { Self.store.set(autoMatchThreshold, forKey: "autoMatchThreshold") }
    }
    var mangaDexCovers: Bool = AppSettings.store.object(forKey: "mangaDexCovers") as? Bool ?? true {
        didSet { Self.store.set(mangaDexCovers, forKey: "mangaDexCovers") }
    }
    /// Manga on the AniList list that aren't in a library show there greyed.
    var showMissingAniList: Bool = AppSettings.store.object(forKey: "showMissingAniList") as? Bool ?? true {
        didSet { Self.store.set(showMissingAniList, forKey: "showMissingAniList") }
    }
    var metadataUpdatedAt: Date? = AppSettings.store.object(forKey: "metadataUpdatedAt") as? Date {
        didSet { Self.store.set(metadataUpdatedAt, forKey: "metadataUpdatedAt") }
    }

    // Reader defaults
    var readingDirection: ReadingDirection = ReadingDirection(rawValue: AppSettings.store.string(forKey: "readingDirection") ?? "") ?? .rightToLeft {
        didSet { Self.store.set(readingDirection.rawValue, forKey: "readingDirection") }
    }
    var pageTurn: PageTurnStyle = PageTurnStyle(rawValue: AppSettings.store.string(forKey: "pageTurn") ?? "") ?? .curl {
        didSet { Self.store.set(pageTurn.rawValue, forKey: "pageTurn") }
    }
    var readerBackground: ReaderBackground = ReaderBackground(rawValue: AppSettings.store.string(forKey: "readerBackground") ?? "") ?? .black {
        didSet { Self.store.set(readerBackground.rawValue, forKey: "readerBackground") }
    }
    var keepScreenAwake: Bool = AppSettings.store.object(forKey: "keepScreenAwake") as? Bool ?? true {
        didSet { Self.store.set(keepScreenAwake, forKey: "keepScreenAwake") }
    }
    var liveTextLookUp: Bool = AppSettings.store.object(forKey: "liveTextLookUp") as? Bool ?? true {
        didSet { Self.store.set(liveTextLookUp, forKey: "liveTextLookUp") }
    }
    /// Layout chosen per series (series ID → PageLayout raw value). Missing means Auto.
    var seriesPageLayouts: [String: String] = AppSettings.store.dictionary(forKey: "seriesPageLayouts") as? [String: String] ?? [:] {
        didSet { Self.store.set(seriesPageLayouts, forKey: "seriesPageLayouts") }
    }
    /// Series whose spreads pair one page later than usual, so facing pages meet at the fold.
    var seriesShiftedPairing: [String] = AppSettings.store.stringArray(forKey: "seriesShiftedPairing") ?? [] {
        didSet { Self.store.set(seriesShiftedPairing, forKey: "seriesShiftedPairing") }
    }

    func pageLayout(for seriesID: UUID?) -> PageLayout {
        guard let key = seriesID?.uuidString, let raw = seriesPageLayouts[key] else { return .auto }
        return PageLayout(rawValue: raw) ?? .auto
    }

    func setPageLayout(_ layout: PageLayout, for seriesID: UUID?) {
        guard let key = seriesID?.uuidString else { return }
        seriesPageLayouts[key] = layout == .auto ? nil : layout.rawValue
    }

    func shiftsPairing(for seriesID: UUID?) -> Bool {
        guard let key = seriesID?.uuidString else { return false }
        return seriesShiftedPairing.contains(key)
    }

    func setShiftsPairing(_ shifted: Bool, for seriesID: UUID?) {
        guard let key = seriesID?.uuidString else { return }
        seriesShiftedPairing.removeAll { $0 == key }
        if shifted { seriesShiftedPairing.append(key) }
    }

    // Watched folder (e.g. iCloud Drive › Manga): new files are copied in when the app opens.
    var watchedFolderBookmark: Data? = AppSettings.store.data(forKey: "watchedFolderBookmark") {
        didSet { Self.store.set(watchedFolderBookmark, forKey: "watchedFolderBookmark") }
    }
    var watchedFolderName: String? = AppSettings.store.string(forKey: "watchedFolderName") {
        didSet { Self.store.set(watchedFolderName, forKey: "watchedFolderName") }
    }
    var watchedFolderSeen: [String] = AppSettings.store.stringArray(forKey: "watchedFolderSeen") ?? [] {
        didSet { Self.store.set(watchedFolderSeen, forKey: "watchedFolderSeen") }
    }

    // Home Server
    var librarySource: LibrarySource = LibrarySource(rawValue: AppSettings.store.string(forKey: "librarySource") ?? "") ?? .server {
        didSet { Self.store.set(librarySource.rawValue, forKey: "librarySource") }
    }
    /// Size limit of streamed pages kept on this device, in MB.
    var streamCacheMB: Int = AppSettings.store.object(forKey: "streamCacheMB") as? Int ?? 1024 {
        didSet { Self.store.set(streamCacheMB, forKey: "streamCacheMB") }
    }
    /// The "Move this iPhone's library to the server?" offer was answered.
    var uploadOfferAnswered: Bool = AppSettings.store.bool(forKey: "uploadOfferAnswered") {
        didSet { Self.store.set(uploadOfferAnswered, forKey: "uploadOfferAnswered") }
    }

    // Storage
    var removeFinishedAfter30Days: Bool = AppSettings.store.object(forKey: "removeFinishedAfter30Days") as? Bool ?? false {
        didSet { Self.store.set(removeFinishedAfter30Days, forKey: "removeFinishedAfter30Days") }
    }

    // Privacy
    var adultMode: AdultContentMode = AdultContentMode(rawValue: AppSettings.store.string(forKey: "adultMode") ?? "") ?? .blur {
        didSet { Self.store.set(adultMode.rawValue, forKey: "adultMode") }
    }
    var adultRequiresFaceID: Bool = AppSettings.store.object(forKey: "adultRequiresFaceID") as? Bool ?? false {
        didSet { Self.store.set(adultRequiresFaceID, forKey: "adultRequiresFaceID") }
    }
    var hideAdultFromSpotlight: Bool = AppSettings.store.object(forKey: "hideAdultFromSpotlight") as? Bool ?? true {
        didSet { Self.store.set(hideAdultFromSpotlight, forKey: "hideAdultFromSpotlight") }
    }
    var appRequiresFaceID: Bool = AppSettings.store.object(forKey: "appRequiresFaceID") as? Bool ?? false {
        didSet { Self.store.set(appRequiresFaceID, forKey: "appRequiresFaceID") }
    }

    // AniList sync
    var syncVolumes: Bool = AppSettings.store.object(forKey: "syncVolumes") as? Bool ?? true {
        didSet { Self.store.set(syncVolumes, forKey: "syncVolumes") }
    }
    var syncStatus: Bool = AppSettings.store.object(forKey: "syncStatus") as? Bool ?? true {
        didSet { Self.store.set(syncStatus, forKey: "syncStatus") }
    }
    var syncScore: Bool = AppSettings.store.object(forKey: "syncScore") as? Bool ?? true {
        didSet { Self.store.set(syncScore, forKey: "syncScore") }
    }
    var privateEntries: Bool = AppSettings.store.object(forKey: "privateEntries") as? Bool ?? false {
        didSet { Self.store.set(privateEntries, forKey: "privateEntries") }
    }
    var alwaysUseFurthest: Bool = AppSettings.store.object(forKey: "alwaysUseFurthest") as? Bool ?? false {
        didSet { Self.store.set(alwaysUseFurthest, forKey: "alwaysUseFurthest") }
    }

    var hasImportedBefore: Bool = AppSettings.store.bool(forKey: "hasImportedBefore") {
        didSet { Self.store.set(hasImportedBefore, forKey: "hasImportedBefore") }
    }
}
