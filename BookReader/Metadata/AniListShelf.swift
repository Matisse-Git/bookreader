import Foundation
import Observation

/// A manga on the person's AniList list. Ones that aren't in a library show there greyed.
struct ShelfEntry: Codable, Identifiable, Hashable {
    var media: AniListMedia
    /// AniList's list status: CURRENT, REPEATING, PLANNING, COMPLETED, PAUSED or DROPPED.
    var status: String
    var progressVolumes: Int?

    var id: Int { media.id }

    var readingStatus: ReadingStatus? { ReadingStatus(aniList: status) }

    var statusLabel: String {
        status == "REPEATING" ? "Rereading" : readingStatus?.label ?? "On your list"
    }

    /// "Reading · Vol. 5 on AniList", "Planning on AniList".
    var listLabel: String {
        if let v = progressVolumes, v > 0 { return "\(statusLabel) · Vol. \(v) on AniList" }
        return "\(statusLabel) on AniList"
    }

    var isAdult: Bool { media.isAdult ?? false }

    func title(_ language: TitleLanguage) -> String {
        switch language {
        case .english: media.title.english ?? media.title.romaji ?? media.title.native ?? "Untitled"
        case .romaji: media.title.romaji ?? media.title.english ?? "Untitled"
        case .native: media.title.native ?? media.title.romaji ?? media.title.english ?? "Untitled"
        }
    }

    /// The folder name to suggest on the PC: the English title (romaji if there isn't one), without
    /// characters Windows doesn't allow in names.
    var folderName: String {
        let raw = media.title.english ?? media.title.romaji ?? media.title.native ?? "Untitled"
        let banned = CharacterSet(charactersIn: "<>:\"/\\|?*")
        let cleaned = raw.components(separatedBy: banned).joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}

/// The signed-in person's AniList manga list, kept on the device so missing series show offline too,
/// plus the entries they chose not to see ("Don't Show in Library"). With a Home Server, the hidden
/// list is kept there so every device agrees.
@MainActor
@Observable
final class AniListShelf {
    private(set) var entries: [ShelfEntry] = []
    private(set) var hidden: Set<Int> = []
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    var lastError: String?
    /// Hide/show changes not yet sent to the Home Server.
    @ObservationIgnored private(set) var pending: [Int: Bool] = [:]

    @ObservationIgnored weak var home: HomeServerService?
    private let account: AniListAccount
    private let settings: AppSettings

    private static var cacheURL: URL { AppPaths.support.appendingPathComponent("anilist-list.json") }
    private static let hiddenKey = "anilist.hiddenSeries"
    private static let pendingKey = "anilist.hiddenPending"

    init(account: AniListAccount, settings: AppSettings) {
        self.account = account
        self.settings = settings
        if let data = try? Data(contentsOf: Self.cacheURL), let list = try? JSONDecoder().decode([ShelfEntry].self, from: data) {
            entries = list
        }
        hidden = Set(AppSettings.store.array(forKey: Self.hiddenKey) as? [Int] ?? [])
        if let saved = AppSettings.store.dictionary(forKey: Self.pendingKey) as? [String: Bool] {
            pending = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in Int(k).map { ($0, v) } })
        }
    }

    func entry(_ id: Int) -> ShelfEntry? { entries.first { $0.id == id } }

    /// Entries on the list that aren't in `owned` (AniList ids of a library's series) and aren't hidden.
    func missing(owned: Set<Int>) -> [ShelfEntry] {
        guard settings.showMissingAniList, account.isConnected else { return [] }
        return entries.filter { !owned.contains($0.id) && !hidden.contains($0.id) }
    }

    // MARK: - Fetching the list

    /// Fetches the list when the app opens or comes back (at most every 10 minutes) and on pull-to-refresh.
    func refresh(force: Bool = false) async {
        guard !AppEnvironment.isDemo, !isRefreshing else { return }
        guard let token = account.token else {
            clear()
            return
        }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 10 * 60 { return }
        if account.viewer == nil { await account.loadViewer() }
        guard let userID = account.viewer?.id else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let list = try await AniListClient.shared.fullList(userID: userID, token: token)
            entries = list
            lastRefresh = Date()
            lastError = nil
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: Self.cacheURL, options: .atomic) }
        } catch {
            // Keep the last copy; it's shown until AniList can be reached again.
            lastError = (error as? LocalizedError)?.errorDescription
        }
    }

    /// Signed out of AniList: nothing to show.
    func clear() {
        entries = []
        lastRefresh = nil
        try? FileManager.default.removeItem(at: Self.cacheURL)
    }

    // MARK: - Hidden entries

    func hide(_ id: Int) { setHidden(id, true) }
    func unhide(_ id: Int) { setHidden(id, false) }

    private func setHidden(_ id: Int, _ value: Bool) {
        if value { hidden.insert(id) } else { hidden.remove(id) }
        saveHidden()
        if home?.isPaired == true {
            pending[id] = value
            savePending()
            home?.hiddenChanged()
        }
    }

    /// Rows from the Home Server's sync. A full sync replaces the list (except changes still on their way).
    func applyServer(_ rows: [SyncPayload.HiddenEntry], full: Bool) {
        if full {
            var fresh = Set(rows.filter(\.hidden).map(\.mediaId))
            for (id, value) in pending {
                if value { fresh.insert(id) } else { fresh.remove(id) }
            }
            // Hidden on this device before it was paired: keep them and send them along.
            for id in hidden where !fresh.contains(id) && !rows.contains(where: { $0.mediaId == id }) {
                fresh.insert(id)
                pending[id] = true
            }
            hidden = fresh
            savePending()
        } else {
            for row in rows where pending[row.mediaId] == nil {
                if row.hidden { hidden.insert(row.mediaId) } else { hidden.remove(row.mediaId) }
            }
        }
        saveHidden()
    }

    /// Called after a change reached the server.
    func sent(_ id: Int, value: Bool) {
        if pending[id] == value { pending[id] = nil }
        savePending()
    }

    private func saveHidden() {
        AppSettings.store.set(Array(hidden), forKey: Self.hiddenKey)
    }

    private func savePending() {
        AppSettings.store.set(Dictionary(uniqueKeysWithValues: pending.map { (String($0.key), $0.value) }), forKey: Self.pendingKey)
    }
}
