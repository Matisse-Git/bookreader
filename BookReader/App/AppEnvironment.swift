import Foundation
import Observation
import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case library, readingNow, review, settings, search
}

/// Navigation state shared by every screen. Kept separate from the layout so the
/// iPhone shell (tab bar) and a future iPhone Duo shell (trailing column) drive the same screens.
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
    let lock = AppLock()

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
            }
        }
    }

    func appBecameActive() {
        guard !Self.isDemo else { return }
        importer.scanDocuments()
        importer.scanWatchedFolder()
        importer.cleanUpFinished()
        Task {
            await metadata.retryPending()
            await sync.syncIfNeeded()
        }
    }
}
