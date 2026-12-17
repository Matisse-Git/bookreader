import Foundation
import Observation
import SwiftData
import SwiftUI

/// Files picked with "+" in the Home Server library, waiting for a destination.
struct UploadBatch: Identifiable {
    let id = UUID()
    var urls: [URL]
}

enum AppTab: Hashable {
    case library, readingNow, review, settings, search
}

/// Navigation state shared by every screen. Kept separate from the layout so the iPhone and
/// iPhone Duo shell (system tab bar) and the iPad shell (trailing column) drive the same screens.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .library
    var libraryPath = NavigationPath()
    var readingNowPath = NavigationPath()
    var searchPath = NavigationPath()
    /// The volume open in the reader.
    var readingVolume: Volume?
    var changeMatchSeries: Series?
    var editSeries: Series?
    var collectSeries: Series?
    var showImporter = false
    /// A pairing QR code was scanned with the Camera app (bookreader://pair?…).
    var pairLink: PairLink?
    var showConnectServer = false
    var showUploadOffer = false
    /// The next file pick ("+") uploads to the Home Server instead of importing here.
    var importToServer = false
    var uploadBatch: UploadBatch?

    func open(_ volume: Volume) {
        guard volume.problem == nil else { return }
        readingVolume = volume
    }

    func show(_ series: Series) {
        switch tab {
        case .readingNow: readingNowPath.append(series.id)
        case .search: searchPath.append(series.id)
        default:
            tab = .library
            libraryPath.append(series.id)
        }
    }
}

@MainActor
final class AppEnvironment {
    nonisolated static let isDemo = ProcessInfo.processInfo.arguments.contains("-demo")

    let container: ModelContainer
    let settings: AppSettings
    let router = AppRouter()
    let metadata: MetadataService
    let importer: ImportManager
    let account: AniListAccount
    let sync: SyncService
    let home: HomeServerService
    let shelf: AniListShelf
    let lock = AppLock()
    let fold = FoldState()

    init() {
        if Self.isDemo {
            let suite = UserDefaults(suiteName: "demo") ?? .standard
            suite.removePersistentDomain(forName: "demo")
            AppSettings.store = suite
        }
        settings = AppSettings()
        // SwiftData doesn't create Application Support on a fresh install, it only logs that it's missing.
        _ = AppPaths.support
        let config = ModelConfiguration(isStoredInMemoryOnly: Self.isDemo)
        do {
            container = try ModelContainer(for: Schema(AppSchema.models), configurations: [config])
        } catch {
            // A schema that can't be migrated shouldn't stop the app from opening; files stay in Documents
            // and are read back in by the next scan.
            let url = config.url
            try? FileManager.default.removeItem(at: url)
            container = try! ModelContainer(for: Schema(AppSchema.models), configurations: [config])
        }
        metadata = MetadataService(container: container, settings: settings)
        importer = ImportManager(container: container, metadata: metadata, settings: settings)
        account = AniListAccount()
        sync = SyncService(container: container, settings: settings, account: account)
        home = HomeServerService(container: container, settings: settings, router: router)
        sync.homeServer = home
        metadata.homeServer = home
        home.metadata = metadata
        shelf = AniListShelf(account: account, settings: settings)
        shelf.home = home
        home.shelf = shelf
        account.onTokenChange = { [weak home, weak shelf] token in
            home?.handOverAniList(token: token)
            Task { await shelf?.refresh(force: true) }
        }
        lock.isLocked = settings.appRequiresFaceID && !Self.isDemo
        if Self.isDemo {
            DemoLibrary.seed(container.mainContext, settings: settings)
        }
    }

    /// File URLs from "Open in…", and bookreader:// links (AniList sign-in, Spotlight).
    func handle(url: URL) {
        if url.isFileURL {
            importer.importIncoming(url)
        } else if url.scheme == "bookreader" {
            if url.host == "anilist" {
                account.handleRedirect(url)
            } else if url.host == "pair", let link = PairLink(url: url) {
                router.pairLink = link
                router.showConnectServer = true
            }
        }
    }

    func appBecameActive() {
        guard !Self.isDemo else { return }
        importer.scanDocuments()
        importer.scanWatchedFolder()
        importer.cleanUpFinished()
        home.appBecameActive()
        Task {
            await metadata.retryPending()
            await sync.syncIfNeeded()
            await shelf.refresh()
        }
    }

    func appWentToBackground() {
        guard !Self.isDemo else { return }
        home.appWentToBackground()
    }
}
