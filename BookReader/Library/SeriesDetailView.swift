import SwiftData
import SwiftUI

/// Columns for volume covers. One column of content (iPhone, the Duo's outer screen, its inner screen in
/// portrait) keeps the adaptive grid. A pane beside the fold (the Duo's open inner screen in landscape, a
/// landscape iPad) gets a fixed, even count, so the grid stays inside its half.
enum VolumeGrid {
    static let single = [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 14, alignment: .top)]
    static let pane = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)
}

/// A series: details from AniList, its volumes (with missing ones greyed), and problems.
///
/// On the Duo's open inner screen the page splits at the fold: the series on the leading half, its
/// volumes on the trailing half. Everywhere else it is one column.
struct SeriesDetailView: View {
    let series: Series
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(SyncService.self) private var sync
    @Environment(ImportManager.self) private var importer
    @Environment(HomeServerService.self) private var home
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    enum Filter: Hashable { case all, owned, missing }
    @State private var filter: Filter = .all
    @State private var removing: Series?
    @State private var addingNumber: Int?
    @State private var pcNote: PCPathNote?
    @State private var problemVolume: Volume?
    @State private var showFullSummary = false
    @State private var confirmRemoveDownloads = false
    /// Magazines: the year whose issues are shown (nil shows every year), and the order.
    @State private var year: Int?
    @State private var newestFirst = true

    private var title: String { series.title(settings.titleLanguage) }

    private var subtitle: String? {
        guard settings.showRomajiSubtitle else { return nil }
        let other = settings.titleLanguage == .romaji ? series.englishTitle : series.romajiTitle
        let parts = [other == title ? nil : other, series.nativeTitle].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private enum Item: Identifiable {
        case owned(Volume)
        case missing(Int)
        var id: String {
            switch self {
            case .owned(let v): v.id.uuidString
            case .missing(let n): "missing-\(n)"
            }
        }
        var sortKey: Double {
            switch self {
            case .owned(let v): v.number ?? 10_000
            case .missing(let n): Double(n)
            }
        }
    }

    private var items: [Item] { itemList(filter) }

    private func itemList(_ filter: Filter) -> [Item] {
        if series.isMagazine { return issues.map { Item.owned($0) } }
        var list: [Item] = []
        if filter != .missing { list += series.sortedVolumes.map { Item.owned($0) } }
        if filter != .owned { list += series.missingNumbers.map { Item.missing($0) } }
        return list.sorted { $0.sortKey < $1.sortKey }
    }

    // MARK: - Magazines

    private struct IssueYear: Hashable {
        var year: Int
        var count: Int
    }

    /// Newest issue first: by year and issue number, then by file name.
    private static func newer(_ a: Volume, _ b: Volume) -> Bool {
        let ya = a.issueYear ?? 0, yb = b.issueYear ?? 0
        if ya != yb { return ya > yb }
        let na = a.issueNumber ?? 0, nb = b.issueNumber ?? 0
        if na != nb { return na > nb }
        return Volume.order(b, a)
    }

    /// The issues shown, in the order picked under Sort.
    private var issues: [Volume] {
        // A year only filters while its chip is on screen, so a year whose issues are gone (or the last
        // year left, when the chips hide) can't leave the grid empty with nothing to clear it.
        let years = issueYears
        let active: Int? = (years.count > 1 && years.contains(where: { $0.year == year })) ? year : nil
        let shown = series.sortedVolumes.filter { active == nil || $0.issueYear == active }
        let newest = shown.sorted(by: Self.newer)
        return newestFirst ? newest : Array(newest.reversed())
    }

    /// "2026 · 52", "2025 · 11": the years with issues, newest first.
    private var issueYears: [IssueYear] {
        var counts: [Int: Int] = [:]
        for v in series.volumes {
            if let y = v.issueYear { counts[y, default: 0] += 1 }
        }
        return counts.keys.sorted(by: >).map { IssueYear(year: $0, count: counts[$0] ?? 0) }
    }

    /// What Read opens on a magazine: the newest issue not read yet.
    private var nextIssue: Volume? {
        series.readableVolumes.filter { $0.problem == nil && !$0.isFinished }.sorted(by: Self.newer).first
    }

    // MARK: - Offline (Home Server)

    private var downloadable: [Volume] { series.readableVolumes.filter { $0.problem == nil } }
    private var hasUndownloaded: Bool { downloadable.contains { !$0.isDownloaded } }
    private var allDownloaded: Bool { !downloadable.isEmpty && !hasUndownloaded }
    private var isDownloading: Bool { series.volumes.contains { home.downloads[$0.id] != nil } }

    // MARK: - Body

    var body: some View {
        FoldSplit {
            ScrollView { infoPane }
        } trailing: {
            ScrollView { volumesPane }
        } single: {
            ScrollView { singleColumn }
        }
        .background(alignment: .top) { backdrop }
        .background(Theme.groupedBackground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .removeSeriesDialog($removing) { dismiss() }
        .confirmationDialog("Remove downloads of \(title)?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
            Button("Remove Downloads", role: .destructive) { home.removeDownloads(series) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The volumes stay on your home server and can be downloaded again.")
        }
        .fileImporter(isPresented: Binding(get: { addingNumber != nil }, set: { if !$0 { addingNumber = nil } }),
                      allowedContentTypes: ImportTypes.all) { result in
            if case .success(let url) = result, let n = addingNumber, !series.isRemote {
                importer.importVolume(url, into: series, number: n)
            }
            addingNumber = nil
        }
        .pcPathAlert($pcNote)
        .alert(problemTitle, isPresented: Binding(get: { problemVolume != nil }, set: { if !$0 { problemVolume = nil } }), presenting: problemVolume) { volume in
            Button("OK", role: .cancel) {}
            if !volume.isRemote {
                Button("Show in Files") { LibraryActions.showInFiles(volume.fileURL) }
                Button("Remove from Library", role: .destructive) { importer.remove(volume) }
            }
        } message: { volume in
            Text(problemMessage(volume))
        }
    }

    /// iPhone, the Duo's outer screen and its inner screen in portrait: one column.
    private var singleColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            summary
            if !series.isMagazine { stats }
            volumesSection
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 30)
    }

    /// The leading half beside the fold: the series, what to read, and the volume filter.
    /// 22 pt from the screen edge and 24 pt from the crease (FoldSplit keeps the first 12).
    private var infoPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerTop(showsStatus: series.isRemote && !series.isMagazine)
                .padding(.top, 8)
            infoPaneBody
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .padding(.bottom, 30)
    }

    /// Magazines: Read and how issues are named (MagazineIn). Server series: summary, Continue and
    /// offline (SeriesSrvIn). Series on this device: Continue, progress and collection, summary, then
    /// what's missing and the volume filter (SeriesV2, VolumesIn).
    @ViewBuilder
    private var infoPaneBody: some View {
        if series.isMagazine {
            readButton
            magazineNote
        } else if series.isRemote {
            summary
            readButton
            offlineSection
        } else {
            readButton
            stats
            summary
            missingCard
            filterPicker
            releasingNote
        }
    }

    /// The trailing half beside the fold: the volumes, four to a row. Magazines with issues from more
    /// than one year lead with the year chips instead of a heading.
    private var volumesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if series.isMagazine && issueYears.count > 1 {
                yearChips
            } else {
                volumesHeading(showsProgress: true, showsDownloadAll: false)
            }
            // Server series have no filter beside the fold, so a filter picked in one column doesn't stick.
            volumeGrid(columns: VolumeGrid.pane, items: series.isRemote ? itemList(.all) : items)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 16)
        .padding(.top, 14)
        .padding(.bottom, 30)
    }

    // MARK: - Toolbar

    /// In the trailing column on the Duo: Back, then one item for this kind of series, then the system's
    /// overflow menu with everything else.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if series.isMagazine {
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
                .visibilityPriority(.high)
        } else if series.isRemote {
            ToolbarItem(placement: .topBarTrailing) { downloadButton }
                .visibilityPriority(.high)
        } else {
            ToolbarItem(placement: .topBarTrailing) { markReadButton }
                .visibilityPriority(.high)
        }
        ToolbarOverflowMenu {
            SeriesMenuItems(series: series) { removing = series }
        }
    }

    private var markReadButton: some View {
        Button {
            LibraryActions.markRead(series, read: !series.isFinishedReading, context: context, sync: sync)
        } label: {
            Label(series.isFinishedReading ? "Mark Series as Unread" : "Mark Series as Read",
                  systemImage: series.isFinishedReading ? "checkmark.circle.fill" : "checkmark.circle")
        }
    }

    private var downloadButton: some View {
        Button {
            // Removing every offline copy is one tap away, so it asks first; downloading doesn't need to.
            if allDownloaded { confirmRemoveDownloads = true } else { home.download(series) }
        } label: {
            Label(allDownloaded ? "Remove Download" : "Download for Offline",
                  systemImage: allDownloaded ? "arrow.down.circle.fill" : "arrow.down.circle")
        }
        .disabled(!allDownloaded && (!home.isOnline || isDownloading || !hasUndownloaded))
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $newestFirst) {
                Text("Newest First").tag(true)
                Text("Oldest First").tag(false)
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
    }

    // MARK: - Series

    private var backdrop: some View {
        CachedImage(urls: series.coverURLs, maxPixel: 300) { Color.clear }
            .frame(height: 420)
            .blur(radius: 50)
            .opacity(0.5)
            .mask(LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerTop(showsStatus: false)
            readButton
        }
        .padding(.top, 8)
    }

    /// Cover, title and details. `showsStatus` adds the reading status as a pill (server series beside
    /// the fold, where there are no stat cards).
    private func headerTop(showsStatus: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            CoverView(urls: series.coverURLs, title: title, width: 118, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.weight(.bold)).lineLimit(3)
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(detailLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if series.isRemote && !series.isMagazine {
                    Text(serverLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if series.matchState != .matched && !series.isMagazine {
                    Button {
                        router.changeMatchSeries = series
                    } label: {
                        Label(series.matchState == .pending ? "Waiting for AniList" : "Find on AniList", systemImage: "magnifyingglass")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.top, 2)
                }
                if showsStatus, let status = series.readingStatus {
                    statusPill(status.label)
                }
            }
        }
    }

    private func statusPill(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.accent.opacity(0.12), in: Capsule())
            .padding(.top, 3)
    }

    @ViewBuilder
    private var readButton: some View {
        if series.isMagazine, let v = nextIssue {
            ProminentButton(title: v.currentPage > 0 ? continueTitle(v) : "Read \(v.label)", systemImage: "book.fill") { router.open(v) }
        } else if let v = series.continueVolume {
            ProminentButton(title: continueTitle(v), systemImage: "book.fill") { router.open(v) }
        } else if series.isFinishedReading, let first = series.readableVolumes.first {
            Button {
                router.open(first)
            } label: {
                Label("Read Again", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(.glass)
        }
    }

    private func continueTitle(_ v: Volume) -> String {
        v.currentPage > 0 ? "Continue · \(v.label), p. \(v.currentPage + 1)" : "Start \(v.label)"
    }

    private var detailLine: String {
        if series.isMagazine {
            let n = series.volumes.count
            let count = "\(n) issue\(n == 1 ? "" : "s")"
            return series.isRemote ? "Magazine · \(count) on \(home.serverName)" : "Magazine · \(count)"
        }
        var parts: [String] = []
        if let a = series.authors { parts.append(a) }
        if !series.genres.isEmpty { parts.append(series.genres.prefix(2).joined(separator: ", ")) }
        if let s = series.averageScore { parts.append("AniList \(s)%") }
        if parts.isEmpty { parts.append("\(series.volumes.count) file\(series.volumes.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// "4 volumes on Gaming-Desktop".
    private var serverLine: String {
        let n = series.volumes.count
        return "\(n) volume\(n == 1 ? "" : "s") on \(home.serverName)"
    }

    @ViewBuilder
    private var summary: some View {
        if let text = series.summary, !text.isEmpty {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(showFullSummary ? nil : 3)
                .onTapGesture { withAnimation { showFullSummary.toggle() } }
        }
    }

    private var stats: some View {
        HStack(spacing: 10) {
            StatBox(label: series.readingStatus?.label ?? "Progress",
                    value: "\(series.readCount)", suffix: " / \(max(series.readableVolumes.count, 1))", detail: "read")
            StatBox(label: "Collection", value: "\(series.ownedNumbers.count)",
                    suffix: series.totalVolumes.map { " / \($0)" } ?? "",
                    detail: series.publishingStatus == "FINISHED" ? "volumes" : (series.totalVolumes != nil ? "out so far" : "volumes"))
        }
    }

    /// Download All for Offline, and how streaming works. Only on the leading half; the toolbar has the
    /// same action everywhere.
    private var offlineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasUndownloaded {
                Button {
                    home.download(series)
                } label: {
                    Label("Download All for Offline", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.glass)
                .disabled(!home.isOnline || isDownloading)
            }
            Text("Volumes stream from \(home.serverName). Downloads stay linked to the server, so progress still syncs.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    private var magazineNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text("Issues are found from names like “2026 Issue 52” and shown as 2026 · #52. Magazines aren’t matched on AniList and never show missing issues.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: 18)
    }

    /// "5 of 9 volumes · Missing 4, 7, 8, 9" with a bar of owned and missing volumes. Leading half only.
    @ViewBuilder
    private var missingCard: some View {
        let missing = series.missingNumbers
        if !missing.isEmpty, let total = series.totalVolumes {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(total - missing.count) of \(total) volumes")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(missingLine(missing))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if total <= 60 {
                    volumeBar(total: total, missing: Set(missing))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(cornerRadius: 18)
        }
    }

    private func missingLine(_ missing: [Int]) -> String {
        "Missing " + missing.map(String.init).joined(separator: ", ")
    }

    /// One segment per volume: filled when owned, grey when missing.
    private func volumeBar(total: Int, missing: Set<Int>) -> some View {
        HStack(spacing: 3) {
            ForEach(1...total, id: \.self) { n in
                Capsule()
                    .fill(missing.contains(n) ? AnyShapeStyle(HierarchicalShapeStyle.quaternary) : AnyShapeStyle(Theme.accent))
                    .frame(height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    /// For a series still coming out, where the volumes it shows come from.
    @ViewBuilder
    private var releasingNote: some View {
        if series.publishingStatus == "RELEASING" && settings.mangaDexCovers && !series.isRemote {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Series still releasing?").font(.caption.weight(.semibold))
                    Text("AniList gives no total until a series ends, so the volumes out so far and their covers come from MangaDex.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(cornerRadius: 18)
        }
    }

    // MARK: - Volumes

    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            volumesHeading(showsProgress: false, showsDownloadAll: series.isRemote)
            if series.isMagazine { yearChips } else { filterPicker }
            volumeGrid(columns: VolumeGrid.single, items: items)
        }
    }

    private func volumesHeading(showsProgress: Bool, showsDownloadAll: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(series.isMagazine ? "Issues" : "Volumes").font(.title3.weight(.bold))
            Spacer()
            if showsDownloadAll && hasUndownloaded {
                Button("Download All") { home.download(series) }
                    .font(.subheadline.weight(.semibold))
                    .disabled(!home.isOnline || isDownloading)
            } else if showsProgress, let line = progressLine {
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// "2 read · 1 reading".
    private var progressLine: String? {
        let v = series.readableVolumes
        let read = v.filter(\.isFinished).count
        let reading = v.filter { !$0.isFinished && $0.currentPage > 0 }.count
        var parts: [String] = []
        if read > 0 { parts.append("\(read) read") }
        if reading > 0 { parts.append("\(reading) reading") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var filterPicker: some View {
        if !series.missingNumbers.isEmpty {
            Picker("Show", selection: $filter) {
                Text("All \(series.sortedVolumes.count + series.missingNumbers.count)").tag(Filter.all)
                Text("Owned \(series.sortedVolumes.count)").tag(Filter.owned)
                Text("Missing \(series.missingNumbers.count)").tag(Filter.missing)
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var yearChips: some View {
        if issueYears.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(issueYears, id: \.year) { y in
                        Chip(title: "\(y.year) · \(y.count)", isOn: year == y.year) {
                            withAnimation { year = year == y.year ? nil : y.year }
                        }
                    }
                }
            }
        }
    }

    private func volumeGrid(columns: [GridItem], items: [Item]) -> some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(items) { item in
                tile(for: item)
            }
        }
    }

    @ViewBuilder
    private func tile(for item: Item) -> some View {
        switch item {
        case .owned(let v):
            VolumeTile(volume: v, seriesTitle: title) {
                if v.problem != nil { problemVolume = v } else { router.open(v) }
            }
        case .missing(let n):
            MissingVolumeTile(number: n, coverURL: series.volumeCovers[String(n)], seriesTitle: title, canAdd: !series.isRemote) {
                if series.isRemote {
                    // Files for the server are added on the PC.
                    pcNote = MissingSeriesActions.note(volume: n, folder: series.fileTitle,
                                                       library: home.libraryName(series.remoteLibraryID), home: home)
                } else {
                    addingNumber = n
                }
            }
        }
    }

    private var problemTitle: String {
        guard let v = problemVolume else { return "" }
        switch v.problem {
        case .drm?: return "Can’t Open “\(title) \(v.number.map(Volume.format) ?? "")”"
        case .passwordNeeded?: return "Password Needed"
        case .missingFile?: return "File Missing"
        default: return "Can’t Open This Volume"
        }
    }

    private func problemMessage(_ v: Volume) -> String {
        switch v.problem {
        case .drm?: return "The store it came from protects it with DRM. Open it in that store’s app instead."
        case .passwordNeeded?: return "This PDF is locked with a password. Remove the password on a computer, then import it again."
        case .missingFile?: return "The file was moved or deleted. Add it again from Files to keep your progress."
        default: return v.problemDetail ?? "Some pages can’t be read."
        }
    }
}

private struct StatBox: View {
    var label: String
    var value: String
    var suffix: String
    var detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: label)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(value).font(.title2.weight(.bold)).monospacedDigit()
                Text(suffix).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(" " + detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: 18)
    }
}

/// An owned volume: cover, progress or "Read", or its problem.
struct VolumeTile: View {
    let volume: Volume
    var seriesTitle: String
    var action: () -> Void
    @Environment(SyncService.self) private var sync
    @Environment(ImportManager.self) private var importer
    @Environment(HomeServerService.self) private var home
    @Environment(\.modelContext) private var context

    /// Streams from the server, which can't be reached now.
    private var unavailable: Bool { volume.isRemote && !volume.isDownloaded && !home.isOnline }
    private var isNew: Bool {
        volume.isRemote && volume.isUnread && Date().timeIntervalSince(volume.addedAt) < 3 * 24 * 3600
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(urls: volume.coverURLs, title: "\(seriesTitle)\n\(volume.label)", greyed: volume.problem != nil)
                    .overlay(alignment: .topTrailing) {
                        if volume.isFinished { DoneBadge(size: 20).padding(5) } else if isNew { NewBadge().padding(5) }
                    }
                    .overlay(alignment: .topLeading) {
                        if let p = home.downloads[volume.id] {
                            ProgressView(value: p)
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                                .padding(5)
                                .background(.black.opacity(0.45), in: Circle())
                                .padding(5)
                        } else if volume.isDownloaded || unavailable {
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
                    .overlay(alignment: .bottom) {
                        if !volume.isFinished && volume.currentPage > 0 {
                            ProgressLine(value: volume.progress).padding(.horizontal, 6).padding(.bottom, 6)
                        }
                    }
                    .overlay {
                        if let p = volume.problem {
                            Image(systemName: p == .drm || p == .passwordNeeded ? "lock.fill" : "exclamationmark.triangle.fill")
                                .font(.title2)
                                .foregroundStyle(.white)
                                .shadow(radius: 3)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(volume.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(statusText).font(.system(size: 12)).foregroundStyle(statusColor).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if volume.problem == nil {
                Button {
                    LibraryActions.markRead(volume, read: !volume.isFinished, context: context, sync: sync)
                } label: {
                    Label(volume.isFinished ? "Mark as Unread" : "Mark as Read", systemImage: "checkmark.circle")
                }
            }
            if volume.isRemote {
                if volume.isDownloaded {
                    Button("Remove Download", systemImage: "xmark.circle") { home.removeDownload(volume) }
                } else if volume.problem == nil {
                    Button("Download for Offline", systemImage: "arrow.down.circle") { home.download(volume) }
                        .disabled(!home.isOnline || home.downloads[volume.id] != nil)
                }
            } else {
                Button("Show in Files", systemImage: "folder") { LibraryActions.showInFiles(volume.fileURL) }
                Button(role: .destructive) {
                    importer.remove(volume)
                } label: {
                    Label("Remove Volume", systemImage: "trash")
                }
            }
        }
    }

    private var statusText: String {
        switch volume.problem {
        case .drm?: return "DRM · can’t open"
        case .passwordNeeded?: return "Password needed"
        case .missingFile?: return "File missing"
        case .unreadablePages?: return volume.problemDetail ?? "Pages unreadable"
        case nil: break
        }
        if volume.kind == .duplicate { return "Duplicate" }
        if volume.isFinished { return "Read" }
        if volume.currentPage > 0 {
            if let device = volume.progressDevice { return "\(Int(volume.progress * 100))% · on \(device)" }
            return "\(Int(volume.progress * 100))%"
        }
        if unavailable { return "Not downloaded" }
        return "Unread"
    }

    private var statusColor: Color {
        if volume.problem != nil { return Theme.warning }
        return .secondary
    }
}

/// A volume that exists but isn't in the library: its own cover greyed, with a plus to add the file
/// (on this device; for the Home Server, files are added on the PC).
struct MissingVolumeTile: View {
    var number: Int
    var coverURL: String?
    var seriesTitle: String
    var canAdd = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(urls: coverURL.flatMap(URL.init(string:)).map { [$0] } ?? [], title: "\(seriesTitle)\nVol. \(number)", greyed: true)
                    .overlay {
                        if canAdd {
                            Image(systemName: "plus")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 40, height: 40)
                                .glassEffect(.regular.interactive(), in: Circle())
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Vol. \(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    Text(canAdd ? "Not in library" : "Not on server").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(canAdd ? "Volume \(number), not in library. Add" : "Volume \(number), not on the server")
    }
}
