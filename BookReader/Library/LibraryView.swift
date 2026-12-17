import SwiftData
import SwiftUI

enum LibrarySort: String, CaseIterable, Identifiable {
    case recentlyRead, title, recentlyAdded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recentlyRead: "Recently read"
        case .title: "Title"
        case .recentlyAdded: "Recently added"
        }
    }
}

/// The library.
///
/// iPhone and the Duo's outer screen: one column (Continue card, chips, collections, cover grid).
/// Duo inner screen in landscape (and a landscape iPad): two panes split at the fold. The leading pane
/// holds the title, the source picker and server status, the Continue list and the needs-match link;
/// the trailing pane holds the chips and an even-column grid. At accessibility text sizes the grid
/// becomes a list.
struct LibraryView: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(ImportManager.self) private var importer
    @Environment(MetadataService.self) private var metadata
    @Environment(AppLock.self) private var lock
    @Environment(HomeServerService.self) private var home
    @Environment(AniListShelf.self) private var shelf
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query(sort: \Series.addedAt, order: .reverse) private var everySeries: [Series]
    @Query(sort: \LibraryCollection.createdAt) private var collections: [LibraryCollection]
    @AppStorage("librarySort") private var sortRaw = LibrarySort.recentlyRead.rawValue
    @State private var status: ReadingStatus?
    @State private var collectionID: UUID?
    @State private var removing: Series?
    @State private var ownership: Ownership = .all
    @State private var linking: ShelfEntry?
    /// The Home Server library's "Downloaded" chip.
    @State private var downloadedOnly = false
    /// Width of the grid, for an even number of columns where there's room.
    @State private var gridWidth: CGFloat = 0

    /// Owned series, AniList series missing from this library, or both.
    enum Ownership: Hashable { case all, owned, missing }

    /// A tile in the grid.
    private enum Item: Identifiable {
        case series(Series)
        case missing(ShelfEntry)
        var id: String {
            switch self {
            case .series(let s): "s-\(s.id.uuidString)"
            case .missing(let e): "a-\(e.id)"
            }
        }
    }

    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recentlyRead }

    /// Home Server or this device, once a server is paired.
    private var source: LibrarySource { home.isPaired ? settings.librarySource : .device }
    private var isServer: Bool { source == .server }
    /// The series in the library being shown.
    private var allSeries: [Series] { everySeries.filter { $0.isRemote == isServer } }

    private var hidesAdult: Bool { settings.adultMode == .hide && !lock.adultUnlocked }

    /// Series with files, less hidden 18+ ones.
    private var librarySeries: [Series] {
        let list = allSeries.filter { !$0.volumes.isEmpty }
        return hidesAdult ? list.filter { !$0.isAdultContent } : list
    }

    /// The library inside the chosen collection, before the status filter.
    private var collectionSeries: [Series] {
        guard let collectionID else { return librarySeries }
        return librarySeries.filter { s in s.collections.contains { $0.id == collectionID } }
    }

    /// Only series with volumes saved on this device (Home Server library only).
    private var onlyDownloaded: Bool { downloadedOnly && isServer }
    /// A chip other than All is on.
    private var isFiltered: Bool { status != nil || onlyDownloaded }

    private var shownSeries: [Series] {
        var list = collectionSeries
        if let status { list = list.filter { $0.readingStatus == status } }
        if onlyDownloaded { list = list.filter(\.hasDownloads) }
        switch sort {
        case .recentlyRead:
            list.sort { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
        case .title:
            list.sort { $0.title(settings.titleLanguage).localizedStandardCompare($1.title(settings.titleLanguage)) == .orderedAscending }
        case .recentlyAdded:
            list.sort { $0.addedAt > $1.addedAt }
        }
        return list
    }

    /// AniList series that aren't in this library, before the status filter. None inside a collection.
    private var allMissing: [ShelfEntry] {
        guard collectionID == nil else { return [] }
        let owned = Set(allSeries.filter { !$0.volumes.isEmpty }.compactMap(\.anilistID))
        var list = shelf.missing(owned: owned)
        if hidesAdult { list = list.filter { !$0.isAdult } }
        return list
    }

    /// AniList series that aren't in this library, under the same status filter.
    private var missingSeries: [ShelfEntry] {
        guard !onlyDownloaded else { return [] }
        var list = allMissing
        if let status { list = list.filter { $0.readingStatus == status } }
        return list.sorted { $0.title(settings.titleLanguage).localizedStandardCompare($1.title(settings.titleLanguage)) == .orderedAscending }
    }

    /// The grid: under Title everything is alphabetical; under the date sorts, missing series come after.
    private var items: [Item] {
        let owned = ownership == .missing ? [] : shownSeries
        let missing = ownership == .owned ? [] : missingSeries
        guard sort == .title else { return owned.map(Item.series) + missing.map(Item.missing) }
        let lang = settings.titleLanguage
        var merged: [(String, Item)] = owned.map { ($0.title(lang), .series($0)) } + missing.map { ($0.title(lang), .missing($0)) }
        merged.sort { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        return merged.map(\.1)
    }

    /// Series being read, most recent first.
    private var resumable: [Series] {
        allSeries.filter { $0.lastReadAt != nil && $0.continueVolume?.currentPage ?? 0 > 0 }
            .filter { !(hidesAdult && $0.isAdultContent) }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
    }

    private var continueSeries: Series? { resumable.first }

    private var pendingCount: Int { allSeries.filter { $0.matchState == .pending }.count }
    /// Files waiting in Needs Review, from either library (the tab's badge counts the same).
    private var reviewCount: Int { everySeries.filter { $0.matchState == .needsReview }.count }

    /// "8 series · 41 volumes".
    private var countLine: String {
        let series = librarySeries
        let volumes = series.reduce(0) { $0 + $1.readableVolumes.count }
        return "\(series.count) series · \(volumes) volume\(volumes == 1 ? "" : "s")"
    }

    private var isFirstRun: Bool { everySeries.isEmpty && !importer.isWorking && !home.isPaired }
    private var isAccessibilitySize: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isFirstRun {
                // Pull to refresh finds files copied in from a computer, as it did before.
                FirstRunView()
                    .refreshable { await refresh() }
            } else {
                library
            }
        }
        .navigationTitle("Library")
        .toolbar { toolbar }
        .removeSeriesDialog($removing)
        .sheet(item: $linking) { entry in
            LinkSeriesSheet(entry: entry, server: isServer)
                .trailingSheet()
        }
    }

    private var library: some View {
        FoldReader { isSplit in
            if isSplit {
                splitLayout
            } else {
                singleColumn
            }
        }
        .background(Theme.groupedBackground)
        // Files dragged in from another app (Files in Split View on the inner screen, or on iPad).
        .importsDroppedFiles(importer, isEnabled: !isServer)
    }

    private func refresh() async {
        async let list: Void = shelf.refresh(force: true)
        if isServer {
            if home.isOnline { await home.sync() } else { home.retry() }
        } else {
            importer.scanDocuments()
            importer.scanWatchedFolder()
        }
        await list
    }

    // MARK: - One column (iPhone, Duo outer screen, inner portrait, iPad portrait)

    private var singleColumn: some View {
        ScrollView {
            singleContent
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
        }
        .refreshable { await refresh() }
    }

    private var singleContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            sourceAndStatus
            if let s = continueSeries, !isFiltered, collectionID == nil {
                // At accessibility sizes the card's Resume button leaves no room for the title: a row instead.
                if isAccessibilitySize {
                    ContinueListRow(series: s)
                } else {
                    ContinueCard(series: s)
                }
            }
            statusChips(withCounts: false)
            if !collections.isEmpty && !isFiltered {
                collectionsRow(split: false)
            }
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: header) {
                    headerTrailing
                }
                ownershipPicker
                seriesCollection(split: false)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var headerTrailing: some View {
        if collectionID != nil {
            Button("Show All") { collectionID = nil }.font(.subheadline)
        } else {
            Text(sort.label).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    /// The source picker, server status, uploads, import progress and the offline banner.
    @ViewBuilder
    private var sourceAndStatus: some View {
        if home.isPaired {
            LibrarySourcePicker()
        }
        if isServer {
            ServerStatusCard()
            if !home.uploads.isEmpty { UploadsCard() }
        }
        if importer.isWorking && !importer.showSheet && !isServer {
            ImportProgressRow()
        }
        if metadata.isOffline && pendingCount > 0 && !isServer {
            OfflineBanner(count: pendingCount)
        }
    }

    // MARK: - Two panes at the fold (Duo inner screen in landscape, landscape iPad)

    private var splitLayout: some View {
        FoldSplit {
            ScrollView {
                leadingPane
                    .padding(.leading, 22)
                    .padding(.trailing, 14)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
            }
        } trailing: {
            ScrollView {
                trailingPane
                    .padding(.trailing, 12)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
            }
            .refreshable { await refresh() }
        }
        // The title is drawn in the leading pane, so both panes start at the same height.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    /// Title, source and status, Continue, and the needs-match link.
    private var leadingPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle("Library")
            Text(countLine)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 16) {
                sourceAndStatus
            }
            .padding(.top, 16)
            continueList
            if reviewCount > 0 {
                NeedsMatchLink(count: reviewCount)
                    .padding(.top, 12)
            }
            if let name = settings.watchedFolderName, !isServer {
                WatchingFolderFooter(name: name)
                    .padding(.top, 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var continueList: some View {
        let rows = Array(resumable.prefix(3))
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Continue")
                ForEach(rows) { s in
                    ContinueListRow(series: s)
                        .contextMenu {
                            SeriesMenuItems(series: s) { removing = s }
                        }
                }
            }
            .padding(.top, 22)
        }
    }

    /// Chips, collections, the sort caption and the grid. List controls stay above the list.
    private var trailingPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusChips(withCounts: true)
            if !collections.isEmpty && !isFiltered {
                collectionsRow(split: true)
            }
            splitListHeader
            ownershipPicker
            seriesCollection(split: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Sorted by recently read" above the grid; "All Series" above the list at accessibility sizes.
    @ViewBuilder
    private var splitListHeader: some View {
        if isAccessibilitySize {
            SectionTitle(title: header) {
                headerTrailing
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(splitCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if collectionID != nil {
                    Button("Show All") { collectionID = nil }.font(.footnote)
                }
            }
        }
    }

    /// "Sorted by recently read", or the collection's name.
    private var splitCaption: String {
        if let collectionID, let c = collections.first(where: { $0.id == collectionID }) { return c.name }
        return "Sorted by \(sort.label.lowercased())"
    }

    // MARK: - Grid or list

    @ViewBuilder
    private var ownershipPicker: some View {
        if !missingSeries.isEmpty {
            Picker("Show", selection: $ownership) {
                Text("All \(shownSeries.count + missingSeries.count)").tag(Ownership.all)
                Text("Owned \(shownSeries.count)").tag(Ownership.owned)
                Text("Missing \(missingSeries.count)").tag(Ownership.missing)
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private func seriesCollection(split: Bool) -> some View {
        if isAccessibilitySize {
            seriesList
        } else {
            seriesGrid(split: split)
        }
        if items.isEmpty {
            Text(emptyText)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        }
    }

    private func seriesGrid(split: Bool) -> some View {
        LazyVGrid(columns: gridColumns(split: split), spacing: split ? 18 : 20) {
            ForEach(items) { item in
                tile(item, showsNew: split)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
    }

    /// Fixed 4 columns in the inner pane (6 in a wide iPad pane); an even count at full width when there's
    /// room (inner portrait, iPad portrait), so covers divide cleanly at the fold; adaptive when compact.
    private func gridColumns(split: Bool) -> [GridItem] {
        let count: Int
        if split {
            count = gridWidth > 560 ? 6 : 4
        } else if sizeClass == .regular && gridWidth > 0 {
            let fit = Int((gridWidth + 14) / 118)
            count = max(4, fit - fit % 2)
        } else {
            return [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
    }

    @ViewBuilder
    private func tile(_ item: Item, showsNew: Bool) -> some View {
        switch item {
        case .series(let series):
            SeriesTile(series: series, showsNew: showsNew)
                .contextMenu {
                    SeriesMenuItems(series: series) { removing = series }
                }
        case .missing(let entry):
            MissingSeriesTile(entry: entry, server: isServer)
                .contextMenu {
                    MissingSeriesMenuItems(entry: entry) { linking = entry }
                }
        }
    }

    /// At accessibility text sizes the covers are too small to read beside their titles: one row each.
    private var seriesList: some View {
        let list = items
        let lastID = list.last?.id
        return LazyVStack(spacing: 0) {
            ForEach(list) { item in
                row(item)
                if item.id != lastID {
                    Divider().padding(.leading, 84)
                }
            }
        }
        .cardBackground(cornerRadius: 18)
    }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item {
        case .series(let series):
            LibraryListRow(series: series)
                .contextMenu {
                    SeriesMenuItems(series: series) { removing = series }
                }
        case .missing(let entry):
            MissingListRow(entry: entry, server: isServer)
                .contextMenu {
                    MissingSeriesMenuItems(entry: entry) { linking = entry }
                }
        }
    }

    private var emptyText: String {
        if ownership == .missing { return "Everything on your AniList list is in this library." }
        if let status { return "No series are \(status.label.lowercased())." }
        if onlyDownloaded { return "Nothing is downloaded yet. Touch and hold a series to download it for offline." }
        if isServer {
            if home.isSyncing || home.connection == .connecting { return "Loading your server library…" }
            return "No series on \(home.serverName) yet. Add folders to its book folder on the PC."
        }
        return home.isPaired ? "Nothing on this \(home.deviceKind). Series you import here stay on it." : "Nothing here yet."
    }

    private var header: String {
        if let collectionID, let c = collections.first(where: { $0.id == collectionID }) { return c.name }
        if let status { return "\(status.label) · \(ownership == .missing ? missingSeries.count : shownSeries.count)" }
        if onlyDownloaded { return "Downloaded · \(shownSeries.count)" }
        return "All Series"
    }

    // MARK: - Chips and collections

    private func statusChips(withCounts: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: chipTitle("All", status: nil, withCount: withCounts), isOn: !isFiltered) {
                    status = nil
                    downloadedOnly = false
                }
                ForEach(chipStatuses) { s in
                    Chip(title: chipTitle(s.label, status: s, withCount: withCounts), isOn: status == s) {
                        downloadedOnly = false
                        status = (status == s ? nil : s)
                    }
                }
                if isServer {
                    downloadedChip(withCount: withCounts)
                }
            }
        }
        // In the trailing pane the row stays clipped to the pane, so scrolled chips never reach the crease.
        .scrollClipDisabled(!withCounts)
    }

    /// Series with volumes saved for reading without the server.
    private func downloadedChip(withCount: Bool) -> some View {
        let count = ownership == .missing ? 0 : collectionSeries.filter(\.hasDownloads).count
        let title = withCount ? "Downloaded · \(count)" : "Downloaded"
        return Chip(title: title, isOn: onlyDownloaded) {
            status = nil
            downloadedOnly.toggle()
            // Downloaded hides missing series and the Owned/All/Missing picker, so Missing can't stay picked.
            if downloadedOnly { ownership = .all }
        }
    }

    private var chipStatuses: [ReadingStatus] {
        ReadingStatus.allCases.filter { $0 != .dropped || hasDropped }
    }

    /// "Reading · 4" in the inner pane; plain "Reading" elsewhere.
    private func chipTitle(_ label: String, status: ReadingStatus?, withCount: Bool) -> String {
        guard withCount else { return label }
        return "\(label) · \(chipCount(status))"
    }

    private func chipCount(_ status: ReadingStatus?) -> Int {
        let owned = ownership == .missing ? [] : collectionSeries
        let missing = ownership == .owned ? [] : allMissing
        guard let status else { return owned.count + missing.count }
        return owned.filter { $0.readingStatus == status }.count + missing.filter { $0.readingStatus == status }.count
    }

    private var hasDropped: Bool {
        allSeries.contains { $0.readingStatus == .dropped } || (settings.showMissingAniList && shelf.entries.contains { $0.readingStatus == .dropped })
    }

    /// Clipped to the pane in the split, so cards scrolled sideways never reach the crease.
    private func collectionsRow(split: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Collections")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(collections) { c in
                        Button {
                            collectionID = (collectionID == c.id ? nil : c.id)
                        } label: {
                            CollectionCard(collection: c, isOn: collectionID == c.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollClipDisabled(!split)
        }
    }

    // MARK: - Toolbar

    /// In the trailing column on the Duo, top to bottom: Import (pinned, first after Back), Sort, then the
    /// system's overflow menu with everything else. On a regular iPhone, Import stays at the far right.
    /// The Home Server library has no import: files are added on the PC.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !isServer {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                importButton
            }
            .visibilityPriority(.high)
        }
        if !allSeries.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                sortMenu
            }
            ToolbarOverflowMenu {
                overflowItems
            }
        }
    }

    private var importButton: some View {
        Button {
            router.importToServer = false
            router.showImporter = true
        } label: {
            Label("Import files", systemImage: "plus")
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.accent)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sortRaw) {
                ForEach(LibrarySort.allCases) { Text($0.label).tag($0.rawValue) }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
    }

    @ViewBuilder
    private var overflowItems: some View {
        Button("Problems", systemImage: "exclamationmark.triangle") {
            router.libraryPath.append(ProblemsRoute())
        }
        Button("Refresh All Metadata", systemImage: "arrow.clockwise") {
            Task { await metadata.refreshAll() }
        }
        if !isServer {
            Button("Show in Files", systemImage: "folder") { LibraryActions.showInFiles() }
        }
        if !home.isPaired {
            Button("Add Home Server…", systemImage: "server.rack") { router.showConnectServer = true }
        }
    }
}

/// A series in the grid: cover with progress, title, "2 of 5 read".
struct SeriesTile: View {
    let series: Series
    /// Marks a series with a newly arrived volume (the grid on the open inner screen).
    var showsNew = false
    @Environment(AppSettings.self) private var settings
    @Environment(AppLock.self) private var lock
    @Environment(HomeServerService.self) private var home

    private var hidden: Bool { series.isAdultContent && settings.adultMode == .blur && !lock.adultUnlocked }
    /// A server series with nothing downloaded while the server can't be reached.
    private var unavailable: Bool { series.isRemote && !home.isOnline && !series.volumes.contains(where: \.isDownloaded) }
    private var allDownloaded: Bool {
        series.isRemote && !series.readableVolumes.isEmpty && series.readableVolumes.allSatisfy(\.isDownloaded)
    }

    var body: some View {
        NavigationLink(value: series.id) {
            VStack(alignment: .leading, spacing: 7) {
                CoverView(urls: series.coverURLs, title: series.title(settings.titleLanguage), blurred: hidden)
                    .overlay(alignment: .topTrailing) {
                        if series.isFinishedReading {
                            DoneBadge().padding(5)
                        } else if hidden {
                            Text("18+").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule()).padding(5)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if !series.isFinishedReading && series.progress > 0 {
                            ProgressLine(value: series.progress, height: 3, tint: Theme.accent)
                                .padding(.horizontal, 6).padding(.bottom, 6)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if unavailable || allDownloaded {
                            Image(systemName: unavailable ? "icloud.slash" : "arrow.down.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.black.opacity(0.45), in: Circle())
                                .padding(5)
                                .accessibilityLabel(unavailable ? "Not available offline" : "Downloaded")
                        } else if showsNew && series.hasNewVolume && !hidden {
                            NewBadge().padding(5)
                        }
                    }
                    .opacity(unavailable ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(hidden ? "Hidden title" : series.title(settings.titleLanguage))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                    Text(hidden ? "Face ID to show" : series.progressText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded {
            if hidden && settings.adultRequiresFaceID { Task { await lock.unlockAdult() } }
        })
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("series.\(series.fileTitle)")
    }
}

/// The "Continue" card at the top of Library.
struct ContinueCard: View {
    let series: Series
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let volume = series.continueVolume
        HStack(spacing: 14) {
            CoverView(urls: volume?.coverURLs ?? series.coverURLs, title: series.title(settings.titleLanguage), width: 62, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(text: "Continue")
                Text(series.title(settings.titleLanguage)).font(.headline).lineLimit(1)
                if let v = volume {
                    Text("\(v.label) · \(v.pageText)").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ProgressLine(value: v.progress, height: 4)
                        Text("\(Int(v.progress * 100))%").font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.top, 4)
                }
            }
            Button("Resume") {
                if let v = volume { router.open(v) }
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
            .fontWeight(.semibold)
        }
        .padding(14)
        .cardBackground()
    }
}

struct CollectionCard: View {
    let collection: LibraryCollection
    var isOn: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: -16) {
                ForEach(Array(collection.series.prefix(3).enumerated()), id: \.offset) { _, s in
                    CoverView(urls: s.coverURLs, title: s.title(settings.titleLanguage), width: 38, cornerRadius: 4)
                }
                if collection.series.isEmpty {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.fill).frame(width: 38, height: 57)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(collection.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(collection.series.count) series").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 150, alignment: .leading)
        .cardBackground(cornerRadius: 18)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.accent, lineWidth: isOn ? 2 : 0))
    }
}

struct ImportProgressRow: View {
    @Environment(ImportManager.self) private var importer

    var body: some View {
        Button {
            importer.showSheet = true
        } label: {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Importing \(importer.doneCount) of \(importer.jobs.count)").font(.subheadline.weight(.semibold))
                    Text(importer.phase).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .cardBackground(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }
}

/// "AniList can't be reached" with Try Again.
struct OfflineBanner: View {
    var count: Int
    @Environment(MetadataService.self) private var metadata

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title3)
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text("AniList can’t be reached").font(.subheadline.weight(.semibold))
                Text("\(count) new series will be matched when you’re back online. Until then, covers come from each file’s first page.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Try Again") { Task { await metadata.retryPending() } }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: 18)
    }
}
