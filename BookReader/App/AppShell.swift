import SwiftData
import SwiftUI

/// Picks the frame around the app's screens.
///
/// Every screen is written once. On a regular iPhone the frame is the floating tab bar with
/// navigation bars; on iPhone Duo a second shell will place the same screens beside a trailing
/// column (inner screen) and use posture-aware reader layouts. Only this type needs to know.
struct AppShell: View {
    @Environment(AppLock.self) private var lock
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            PhoneShell()
            if lock.isLocked {
                LockedView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: lock.isLocked)
    }
}

/// iPhone: floating Liquid Glass tab bar with Search set apart, navigation bars on each screen.
struct PhoneShell: View {
    @Environment(AppRouter.self) private var router
    @Environment(ImportManager.self) private var importer
    @Query(filter: #Predicate<Series> { $0.matchStateRaw == "needsReview" }) private var reviewSeries: [Series]

    var body: some View {
        @Bindable var router = router
        @Bindable var importer = importer
        TabView(selection: $router.tab) {
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack(path: $router.libraryPath) {
                    LibraryView()
                        .seriesDestinations()
                }
            }
            Tab("Reading Now", systemImage: "book", value: AppTab.readingNow) {
                NavigationStack(path: $router.readingNowPath) {
                    ReadingNowView()
                        .seriesDestinations()
                }
            }
            Tab("Needs Review", systemImage: "questionmark.circle", value: AppTab.review) {
                NavigationStack {
                    NeedsReviewView()
                }
            }
            .badge(reviewSeries.count)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView()
                }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $router.searchPath) {
                    SearchView()
                        .seriesDestinations()
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .top) {
            if let banner = importer.banner {
                AddedBanner(banner: banner)
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: importer.banner)
        .fullScreenCover(item: $router.readingVolume) { volume in
            ReaderView(volume: volume)
        }
        .sheet(isPresented: $importer.showSheet) {
            ImportSheet()
        }
        .sheet(item: $router.changeMatchSeries) { series in
            ChangeMatchSheet(series: series)
        }
        .sheet(item: $router.editSeries) { series in
            EditSeriesSheet(series: series)
        }
        .sheet(item: $router.collectSeries) { series in
            CollectionSheet(series: series)
        }
        .fileImporter(isPresented: $router.showImporter, allowedContentTypes: ImportTypes.all, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importer.importPicked(urls) }
        }
    }
}

extension View {
    /// Series detail pushes, shared by the Library, Reading Now and Search stacks.
    func seriesDestinations() -> some View {
        navigationDestination(for: UUID.self) { id in
            SeriesDestination(id: id)
        }
        .navigationDestination(for: StatsRoute.self) { _ in
            StatsView()
        }
        .navigationDestination(for: ProblemsRoute.self) { _ in
            ProblemsView()
        }
    }
}

struct StatsRoute: Hashable {}
struct ProblemsRoute: Hashable {}

private struct SeriesDestination: View {
    let id: UUID
    @Query private var series: [Series]

    init(id: UUID) {
        self.id = id
        _series = Query(filter: #Predicate<Series> { $0.id == id })
    }

    var body: some View {
        if let s = series.first {
            SeriesDetailView(series: s)
        } else {
            ContentUnavailableView("Series Removed", systemImage: "books.vertical")
        }
    }
}
