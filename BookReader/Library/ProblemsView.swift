import SwiftData
import SwiftUI

/// Everything that needs attention: series waiting for AniList and volumes that can't be opened.
///
/// On the Duo's open inner screen (and a landscape iPad) the series waiting for a match sit in the leading
/// half and the volumes with problems in the trailing half. Everywhere else it's one scrolling column.
struct ProblemsView: View {
    @Query(sort: \Series.fileTitle) private var allSeries: [Series]
    @Environment(MetadataService.self) private var metadata
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @State private var showsWaiting = false

    private var waiting: [Series] { allSeries.filter { $0.matchState == .pending } }
    private var broken: [Series] { allSeries.filter { s in s.volumes.contains { $0.problem != nil } } }

    var body: some View {
        content
            .background(Theme.groupedBackground)
            .navigationTitle("Problems")
            .toolbar { toolbarContent }
    }

    @ViewBuilder private var content: some View {
        if waiting.isEmpty && broken.isEmpty {
            ContentUnavailableView("No Problems", systemImage: "checkmark.circle", description: Text("Every file opens and every series is matched or kept."))
        } else {
            FoldSplit {
                leadingPane
            } trailing: {
                trailingPane
            } single: {
                singleColumn
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Show in Files", systemImage: "folder") { LibraryActions.showInFiles() }
        }
        if !waiting.isEmpty {
            ToolbarOverflowMenu {
                Button("Try Again", systemImage: "arrow.clockwise") { Task { await metadata.retryPending() } }
            }
        }
    }

    // MARK: - One column (iPhone, Duo outer screen, inner portrait)

    private var singleColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !waiting.isEmpty {
                    offlineCard
                    waitingDisclosure
                }
                brokenSections
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
    }

    /// "3 series waiting for a match", opening to their covers.
    private var waitingDisclosure: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) { showsWaiting.toggle() }
            } label: {
                HStack {
                    Text("\(waiting.count) series waiting for a match")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsWaiting ? 90 : 0))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
                .cardBackground(cornerRadius: 14)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(showsWaiting ? .isSelected : [])
            if showsWaiting {
                waitingGrid(coverWidth: 84)
            }
        }
    }

    // MARK: - Two panes at the fold (Duo inner screen in landscape)

    /// AniList can't be reached, and the series waiting for it.
    private var leadingPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaneTitle("Problems")
                if waiting.isEmpty {
                    Text("Every series is matched or kept.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    offlineCard
                    SectionTitle("Waiting for a Match")
                    waitingGrid(coverWidth: 96)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 12)
            .padding(.top, 24)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The heading is drawn in the leading pane; Back stays in the bar column.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    /// The volumes that can't be opened, by series.
    private var trailingPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if broken.isEmpty {
                    Text("Every file opens.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    brokenSections
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 24)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Pieces

    private var offlineCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color.gray, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(metadata.isOffline ? "AniList can’t be reached" : "Waiting for a match")
                    .font(.subheadline.weight(.bold))
                Text("\(waiting.count) new series will be matched when you’re back online. Until then, covers come from each file’s first page.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Try Again") { Task { await metadata.retryPending() } }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: 16)
    }

    private func columns(_ width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 60, maximum: width), spacing: 22, alignment: .top), count: 3)
    }

    private func waitingGrid(coverWidth: CGFloat) -> some View {
        LazyVGrid(columns: columns(coverWidth), alignment: .leading, spacing: 16) {
            ForEach(waiting) { s in
                Button {
                    router.show(s)
                } label: {
                    ProblemTile(urls: s.coverURLs, title: s.fileTitle, detail: "Waiting for AniList")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var brokenSections: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(broken) { s in
                brokenSeries(s)
            }
            Text("Tapping a volume with a problem explains it first. Nothing opens a damaged or locked file without asking.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func brokenSeries(_ s: Series) -> some View {
        let volumes = s.sortedVolumes.filter { $0.problem != nil }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title(settings.titleLanguage))
                    .font(.title2.weight(.heavy))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(seriesDetail(s))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns(84), alignment: .leading, spacing: 16) {
                ForEach(volumes) { v in
                    Button {
                        router.show(s)
                    } label: {
                        ProblemTile(urls: v.coverURLs, title: v.label, detail: problemText(v), problem: v.problem)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func seriesDetail(_ s: Series) -> String {
        let n = s.readableVolumes.count
        return "\(n) volume\(n == 1 ? "" : "s") · \(s.readCount) read"
    }

    private func problemText(_ v: Volume) -> String {
        switch v.problem {
        case .drm?: "DRM · can’t open"
        case .passwordNeeded?: "Password needed"
        case .missingFile?: "File missing"
        case .unreadablePages?: v.problemDetail ?? "Pages unreadable"
        case nil: ""
        }
    }
}

/// A cover with its name and state underneath, and a badge for the problem.
private struct ProblemTile: View {
    var urls: [URL]
    var title: String
    var detail: String
    var problem: VolumeProblem? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(urls: urls, title: title, greyed: isGreyed, cornerRadius: 5)
                .overlay(alignment: .topTrailing) { badge }
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.top, 7)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(problem == nil ? Color.secondary : Theme.warning)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var isGreyed: Bool { problem == .drm || problem == .missingFile }

    @ViewBuilder private var badge: some View {
        if let problem {
            Image(systemName: symbol(problem))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(color(problem), in: Circle())
                .overlay(Circle().strokeBorder(Theme.groupedBackground, lineWidth: 2))
                .offset(x: 7, y: -7)
                .accessibilityHidden(true)
        }
    }

    private func symbol(_ p: VolumeProblem) -> String {
        switch p {
        case .unreadablePages: "exclamationmark"
        case .passwordNeeded: "lock.fill"
        case .drm: "nosign"
        case .missingFile: "questionmark"
        }
    }

    private func color(_ p: VolumeProblem) -> Color {
        switch p {
        case .unreadablePages: Theme.warning
        case .passwordNeeded: Color(uiColor: .systemGray)
        case .drm: Color(uiColor: .systemRed)
        case .missingFile: Color(uiColor: .systemGray)
        }
    }
}
