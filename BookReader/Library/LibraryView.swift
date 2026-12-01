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

struct LibraryView: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(ImportManager.self) private var importer
    @Environment(MetadataService.self) private var metadata
    @Environment(AppLock.self) private var lock
    @Environment(HomeServerService.self) private var home
    @Query(sort: \Series.addedAt, order: .reverse) private var everySeries: [Series]
    @Query(sort: \LibraryCollection.createdAt) private var collections: [LibraryCollection]
    @AppStorage("librarySort") private var sortRaw = LibrarySort.recentlyRead.rawValue
    @State private var status: ReadingStatus?
    @State private var collectionID: UUID?
    @State private var removing: Series?

    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recentlyRead }

    /// Home Server or this device, once a server is paired.
    private var source: LibrarySource { home.isPaired ? settings.librarySource : .device }
    private var isServer: Bool { source == .server }
    /// The series in the library being shown.
    private var allSeries: [Series] { everySeries.filter { $0.isRemote == isServer } }

    private var shownSeries: [Series] {
        var list = allSeries.filter { !$0.volumes.isEmpty }
        if settings.adultMode == .hide && !lock.adultUnlocked { list = list.filter { !$0.isAdultContent } }
        if let status { list = list.filter { $0.readingStatus == status } }
        if let collectionID { list = list.filter { s in s.collections.contains { $0.id == collectionID } } }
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

    private var continueSeries: Series? {
        allSeries.filter { $0.lastReadAt != nil && $0.continueVolume?.currentPage ?? 0 > 0 }
            .filter { !(settings.adultMode == .hide && $0.isAdultContent && !lock.adultUnlocked) }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }

    private var pendingCount: Int { allSeries.filter { $0.matchState == .pending }.count }

    var body: some View {
        Group {
            if everySeries.isEmpty && !importer.isWorking && !home.isPaired {
                FirstRunView()
            } else {
                ScrollView {
                    content
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
                .background(Theme.groupedBackground)
            }
        }
        .navigationTitle("Library")
        .toolbar { toolbar }
        .removeSeriesDialog($removing)
        .refreshable {
            if isServer {
                if home.isOnline { await home.sync() } else { home.retry() }
            } else {
                importer.scanDocuments()
                importer.scanWatchedFolder()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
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
            if let s = continueSeries, status == nil, collectionID == nil {
                ContinueCard(series: s)
            }
            statusChips
            if !collections.isEmpty && status == nil {
                collectionsRow
            }
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: header) {
                    if collectionID != nil {
                        Button("Show All") { collectionID = nil }.font(.subheadline)
                    } else {
                        Text(sort.label).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14, alignment: .top)], spacing: 20) {
                    ForEach(shownSeries) { series in
                        SeriesTile(series: series)
                            .contextMenu {
                                SeriesMenuItems(series: series) { removing = series }
                            }
                    }
                }
                if shownSeries.isEmpty {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                }
            }
        }
        .padding(.top, 4)
    }

    private var emptyText: String {
        if let status { return "No series are \(status.label.lowercased())." }
        if isServer {
            if home.isSyncing || home.connection == .connecting { return "Loading your server library…" }
            return "No series on \(home.serverName) yet. Add folders to its book folder on the PC, or upload with +."
        }
        return home.isPaired ? "Nothing on this \(home.deviceKind). Series you import here stay on it." : "Nothing here yet."
    }

    private var header: String {
        if let collectionID, let c = collections.first(where: { $0.id == collectionID }) { return c.name }
        if let status { return "\(status.label) · \(shownSeries.count)" }
        return "All Series"
    }

    private var statusChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: "All", isOn: status == nil) { status = nil }
                ForEach(ReadingStatus.allCases.filter { $0 != .dropped || allSeries.contains { $0.readingStatus == .dropped } }) { s in
                    Chip(title: s.label, isOn: status == s) { status = (status == s ? nil : s) }
                }
            }
        }
        .scrollClipDisabled()
    }

    private var collectionsRow: some View {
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
            .scrollClipDisabled()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !allSeries.isEmpty {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: $sortRaw) {
                    ForEach(LibrarySort.allCases) { Text($0.label).tag($0.rawValue) }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            Menu {
                NavigationLink(value: ProblemsRoute()) {
                    Label("Problems", systemImage: "exclamationmark.triangle")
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
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                router.importToServer = isServer
                router.showImporter = true
            } label: {
                Label(isServer ? "Upload to \(home.serverName)" : "Import files", systemImage: "plus")
            }
            .disabled(isServer && !home.isOnline)
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
        }
    }
}

/// A series in the grid: cover with progress, title, "2 of 5 read".
struct SeriesTile: View {
    let series: Series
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
