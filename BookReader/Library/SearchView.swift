import SwiftData
import SwiftUI

/// Searches series (every title and its romaji), volumes and file names.
///
/// iPhone and the Duo outer screen: the system search field and scopes over one list. Duo inner screen in
/// landscape (and a landscape iPad): the field, recent searches and genres on the leading side of the fold,
/// the scopes and results on the trailing side.
struct SearchView: View {
    @Query private var allSeries: [Series]
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(AppLock.self) private var lock
    @Environment(AniListShelf.self) private var shelf
    @Environment(HomeServerService.self) private var home
    @State private var text = ""
    @State private var scope: Scope = .all
    /// A genre picked from Browse by Genre on the open inner screen.
    @State private var genre: String?
    /// The last few searches, newest first, one per line.
    @AppStorage("recentSearches") private var recentRaw = ""

    enum Scope: String, CaseIterable, Identifiable {
        case all, series, volumes, files
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    private var visibleSeries: [Series] {
        allSeries.filter { !(settings.adultMode == .hide && $0.isAdultContent && !lock.adultUnlocked) }
    }

    private var isSearching: Bool { !text.isEmpty || genre != nil }

    private func inGenre(_ s: Series) -> Bool {
        guard let genre else { return true }
        return s.genres.contains(genre)
    }

    struct SeriesHit: Identifiable {
        let series: Series
        let detail: String
        var id: UUID { series.id }
    }

    private var seriesHits: [SeriesHit] {
        let q = TitleMatcher.normalize(text)
        let pool = visibleSeries.filter { inGenre($0) }
        if q.isEmpty {
            // A genre alone lists every series in it.
            guard genre != nil else { return [] }
            return pool
                .sorted { $0.title(settings.titleLanguage).localizedStandardCompare($1.title(settings.titleLanguage)) == .orderedAscending }
                .map { SeriesHit(series: $0, detail: $0.progressText) }
        }
        return pool.compactMap { s in
            let titles: [(String?, String)] = [(s.englishTitle, "English title"), (s.romajiTitle, "romaji"), (s.nativeTitle, "Japanese"), (s.fileTitle, "file name")]
            for (t, kind) in titles {
                if let t, TitleMatcher.normalize(t).contains(q) {
                    return SeriesHit(series: s, detail: t == s.title(settings.titleLanguage) ? s.progressText : "\(t) · \(kind)")
                }
            }
            if s.synonyms.contains(where: { TitleMatcher.normalize($0).contains(q) }) { return SeriesHit(series: s, detail: s.progressText) }
            return nil
        }
    }

    /// AniList series that aren't in either library, matching the search.
    private var missingHits: [ShelfEntry] {
        let q = TitleMatcher.normalize(text)
        guard !q.isEmpty else { return [] }
        let owned = Set(allSeries.filter { !$0.volumes.isEmpty }.compactMap(\.anilistID))
        return shelf.missing(owned: owned).filter { e in
            if settings.adultMode == .hide && e.isAdult && !lock.adultUnlocked { return false }
            if let genre, !(e.media.genres ?? []).contains(genre) { return false }
            return e.media.allTitles.contains { TitleMatcher.normalize($0).contains(q) }
        }
    }

    /// Missing series open in the library being shown.
    private var inServer: Bool { home.isPaired && settings.librarySource == .server }

    private var volumeHits: [Volume] {
        guard isSearching else { return [] }
        return seriesHits.flatMap { $0.series.readableVolumes.filter { $0.currentPage > 0 && !$0.isFinished } }
    }

    private var fileHits: [Volume] {
        let q = text.lowercased()
        guard !q.isEmpty else { return [] }
        return visibleSeries.filter { inGenre($0) }.flatMap(\.volumes).filter { $0.fileName.lowercased().contains(q) }
    }

    private var genres: [String] {
        var all = Set(visibleSeries.flatMap(\.genres))
        // The picked genre keeps its chip even if no series has it any more, so it can still be turned off.
        if let genre { all.insert(genre) }
        return all.sorted()
    }

    private var recentSearches: [String] {
        recentRaw.split(separator: "\n").map(String.init)
    }

    var body: some View {
        FoldReader { isSplit in
            if isSplit {
                splitLayout
            } else {
                singleList
            }
        }
        .navigationTitle("Search")
        .onChange(of: router.searchPath.count) { old, new in
            // Opening a result counts as a search worth keeping.
            if new > old { remember(text) }
        }
    }

    // MARK: - One list (iPhone, Duo outer screen, inner portrait)

    private var singleList: some View {
        List {
            if let genre {
                // Picked on the open inner screen; kept when the Duo is folded, so it can be cleared here.
                Section("Genre") {
                    HStack {
                        Text(genre)
                        Spacer()
                        Button("Clear") { self.genre = nil }
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
            if !isSearching {
                recentlyReadSection
            }
            resultSections
        }
        .searchable(text: $text, prompt: "Titles, romaji, files")
        .searchScopes($scope) {
            ForEach(Scope.allCases) { Text($0.label).tag($0) }
        }
        .onSubmit(of: .search) { remember(text) }
    }

    // MARK: - Two panes at the fold (Duo inner screen in landscape)

    private var splitLayout: some View {
        FoldSplit {
            ScrollView {
                queryPane
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.top, 24)
                    .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        } trailing: {
            resultsPane
        }
        .background(Theme.groupedBackground)
        // The heading and the field are drawn in the leading pane.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    /// The field, a hint, recent searches and genres.
    private var queryPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                PaneTitle("Search")
                PaneSearchField(text: $text) { remember(text) }
                Text("Matches English, romaji and 日本語 titles, plus file names.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            recentSection
            genreSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Scopes over the results.
    private var resultsPane: some View {
        VStack(spacing: 0) {
            Picker("Scope", selection: $scope) {
                ForEach(Scope.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 4)
            List {
                if !isSearching {
                    recentlyReadSection
                }
                resultSections
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var recentSection: some View {
        let recents = recentSearches
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(title: "Recent") {
                    Button("Clear") { recentRaw = "" }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }
                VStack(spacing: 0) {
                    ForEach(Array(recents.enumerated()), id: \.offset) { i, query in
                        if i > 0 { Divider().padding(.leading, 44) }
                        RecentRow(query: query) { text = query }
                    }
                }
                .cardBackground(cornerRadius: 14)
            }
        }
    }

    @ViewBuilder
    private var genreSection: some View {
        let all = genres
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Browse by Genre")
                ChipFlow(spacing: 8) {
                    ForEach(all, id: \.self) { g in
                        Chip(title: g, isOn: genre == g) {
                            genre = genre == g ? nil : g
                        }
                    }
                }
            }
        }
    }

    // MARK: - Results, shared by both layouts

    private var recentlyReadSection: some View {
        let recent = visibleSeries
            .filter { $0.lastReadAt != nil }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
            .prefix(6)
        return Section("Recently read") {
            ForEach(Array(recent)) { s in
                SeriesRow(series: s, detail: s.progressText, query: "")
            }
        }
    }

    @ViewBuilder
    private var resultSections: some View {
        let series = seriesHits
        let missing = missingHits
        let volumes = volumeHits
        let files = fileHits
        if scope == .all || scope == .series, !series.isEmpty {
            Section("Series") {
                ForEach(series) { hit in
                    SeriesRow(series: hit.series, detail: hit.detail, query: text)
                }
            }
        }
        if scope == .all || scope == .series, !missing.isEmpty {
            Section("On your AniList, not in a library") {
                ForEach(missing) { e in
                    missingRow(e)
                }
            }
        }
        if scope == .all || scope == .volumes, !volumes.isEmpty {
            Section("Volumes") {
                ForEach(volumes) { v in
                    volumeRow(v)
                }
            }
        }
        if scope == .all || scope == .files, !files.isEmpty {
            Section("Files") {
                ForEach(files) { v in
                    fileRow(v)
                }
            }
        }
        if isSearching && series.isEmpty && files.isEmpty && missing.isEmpty {
            noResults
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var noResults: some View {
        if text.isEmpty {
            ContentUnavailableView.search
        } else {
            ContentUnavailableView.search(text: text)
        }
    }

    private func missingRow(_ e: ShelfEntry) -> some View {
        let title = e.title(settings.titleLanguage)
        return NavigationLink(value: MissingSeriesRoute(mediaID: e.id, server: inServer)) {
            HStack(spacing: 12) {
                CoverView(urls: e.media.coverURL.map { [$0] } ?? [], title: title, width: 40, greyed: true,
                          blurred: e.isAdult && settings.adultMode == .blur && !lock.adultUnlocked, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(title, text)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Text(e.listLabel).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
    }

    private func volumeRow(_ v: Volume) -> some View {
        Button {
            remember(text)
            router.open(v)
        } label: {
            HStack(spacing: 12) {
                CoverView(urls: v.coverURLs, title: v.label, width: 36, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted("\(v.series?.title(settings.titleLanguage) ?? ""), \(v.label)", text))
                        .font(.subheadline.weight(.semibold))
                    Text("\(v.pageText) · reading").font(.caption).foregroundStyle(.secondary)
                    if let d = v.lastReadAt { Text("Last read \(d.relativeShort)").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func fileRow(_ v: Volume) -> some View {
        Button {
            remember(text)
            if let s = v.series { router.show(s) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(highlighted(v.fileName, text)).font(.subheadline).lineLimit(1).truncationMode(.middle)
                Text(fileDetail(v)).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func fileDetail(_ v: Volume) -> String {
        guard let s = v.series else { return "" }
        if s.matchState == .needsReview { return "In Needs Review · no match yet" }
        return "\(s.title(settings.titleLanguage)) · \(v.label)"
    }

    /// Keeps a search at the top of Recent, at most five.
    private func remember(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        list.insert(q, at: 0)
        recentRaw = list.prefix(5).joined(separator: "\n")
    }
}

/// The matched part of a title or file name, in bold accent.
private func highlighted(_ string: String, _ query: String) -> AttributedString {
    var result = AttributedString(string)
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, let range = result.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return result }
    result[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Theme.accent
    result[range].inlinePresentationIntent = .stronglyEmphasized
    return result
}

private struct SeriesRow: View {
    let series: Series
    var detail: String
    var query: String
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let title = series.title(settings.titleLanguage)
        NavigationLink(value: series.id) {
            HStack(spacing: 12) {
                CoverView(urls: series.coverURLs, title: title, width: 40, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(title, query)).font(.subheadline.weight(.semibold))
                    Text(highlighted(detail, query)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if detail != series.progressText {
                        // A match on another title: how far along the series is goes on a line of its own.
                        Text(series.progressText).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// A past search: tapping it searches again.
private struct RecentRow: View {
    let query: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(query).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search for \(query)")
    }
}

/// The search field at the top of the leading pane on the open inner screen, where the design keeps it
/// in the content rather than in a bar.
private struct PaneSearchField: View {
    @Binding var text: String
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Titles, romaji, files", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { onSubmit() }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Chips that wrap onto as many lines as they need.
private struct ChipFlow: Layout {
    var spacing: CGFloat = 8

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrange(maxWidth: maxWidth, subviews: subviews)
        let contentWidth = rows.map(\.width).max() ?? 0
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = maxWidth.isFinite ? maxWidth : contentWidth
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(maxWidth: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth && !current.indices.isEmpty {
                let nextY = current.y + current.height + spacing
                rows.append(current)
                current = Row(indices: [index], y: nextY, width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
