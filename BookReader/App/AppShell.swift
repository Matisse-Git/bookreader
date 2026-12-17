import SwiftData
import SwiftUI

/// Picks the frame around the app's screens.
///
/// Every screen is written once. On iPhone and iPhone Duo the frame is the system tab bar with
/// navigation bars; on the Duo the system moves both into a column on the trailing edge (outer screen,
/// and inner screen in landscape), so the Duo needs no shell of its own. Screens split themselves at
/// the fold with `FoldSplit`. iPad keeps its hand-built trailing column.
struct AppShell: View {
    @Environment(AppLock.self) private var lock
    @Environment(AppSettings.self) private var settings
    @State private var windowSize: CGSize = .zero

    var body: some View {
        ZStack {
            if UIDevice.current.userInterfaceIdiom == .pad {
                ColumnShell()
            } else {
                PhoneShell()
            }
            if lock.isLocked {
                LockedView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: lock.isLocked)
        .environment(\.windowSize, windowSize)
        .background {
            // The whole window, safe areas included: folding or unfolding the Duo changes it, and with it
            // which ways the app may turn.
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    windowSize = size
                    OrientationLock.refresh()
                }
        }
    }
}

/// iPhone: floating Liquid Glass tab bar with Search set apart, navigation bars on each screen.
struct PhoneShell: View {
    @Environment(AppRouter.self) private var router
    @Environment(ImportManager.self) private var importer
    @Query(filter: #Predicate<Series> { $0.matchStateRaw == "needsReview" }) private var reviewSeries: [Series]

    var body: some View {
        @Bindable var router = router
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
        .appSheets()
    }
}

/// Banners, the reader and every sheet, shared by the iPhone and iPad shells.
struct AppSheets: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(ImportManager.self) private var importer
    @Environment(\.windowSize) private var windowSize

    /// On the Duo's open inner screen (and a landscape iPad) the banner stays in the leading half,
    /// clear of the crease and of the bar column.
    private var bannerInHalf: Bool { windowSize.width > windowSize.height && windowSize.width >= 700 }

    func body(content: Content) -> some View {
        @Bindable var router = router
        @Bindable var importer = importer
        content
        .overlay(alignment: bannerInHalf ? .topLeading : .top) {
            if let banner = importer.banner {
                AddedBanner(banner: banner)
                    .frame(maxWidth: bannerInHalf ? windowSize.width / 2 - Fold.gutter - 20 : .infinity)
                    .padding(.horizontal, bannerInHalf ? 20 : 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: importer.banner)
        .fullScreenCover(item: $router.readingVolume) { volume in
            ReaderView(volume: volume)
        }
        .sheet(isPresented: $importer.showSheet) {
            ImportSheet()
                .trailingSheet()
        }
        .sheet(item: $router.changeMatchSeries) { series in
            ChangeMatchSheet(series: series)
                .trailingSheet()
        }
        .sheet(item: $router.editSeries) { series in
            EditSeriesSheet(series: series)
                .trailingSheet()
        }
        .sheet(item: $router.collectSeries) { series in
            CollectionSheet(series: series)
                .trailingSheet()
        }
        .sheet(isPresented: $router.showConnectServer, onDismiss: { router.pairLink = nil }) {
            ConnectServerView(link: router.pairLink)
                .trailingSheet()
        }
        .sheet(isPresented: $router.showUploadOffer) {
            UploadOfferSheet()
                .trailingSheet()
        }
        .sheet(item: $router.uploadBatch) { batch in
            UploadDestinationSheet(files: batch.urls)
                .trailingSheet()
        }
        .fileImporter(isPresented: $router.showImporter, allowedContentTypes: ImportTypes.all, allowsMultipleSelection: true) { result in
            let toServer = router.importToServer
            router.importToServer = false
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            if toServer {
                router.uploadBatch = UploadBatch(urls: urls)
            } else {
                importer.importPicked(urls)
            }
        }
    }
}

extension View {
    func appSheets() -> some View { modifier(AppSheets()) }
}

extension View {
    /// Series detail pushes, shared by the Library, Reading Now and Search stacks.
    func seriesDestinations() -> some View {
        navigationDestination(for: UUID.self) { id in
            SeriesDestination(id: id)
        }
        .navigationDestination(for: MissingSeriesRoute.self) { route in
            MissingSeriesView(route: route)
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
