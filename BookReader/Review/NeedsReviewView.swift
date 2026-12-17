import SwiftData
import SwiftUI

/// Series whose files didn't match AniList confidently.
///
/// iPhone and the Duo's outer screen: stacked cards. Open inner screen in landscape (and a landscape iPad):
/// the queue on the leading side and "Choose a match" for the selected file on the trailing side.
struct NeedsReviewView: View {
    @Query(filter: #Predicate<Series> { $0.matchStateRaw == "needsReview" }, sort: \Series.addedAt) private var series: [Series]
    @State private var selectedID: UUID?

    /// The chosen file, or the first one; moves on by itself when the chosen one is resolved.
    private var selected: Series? {
        series.first { $0.id == selectedID } ?? series.first
    }

    var body: some View {
        FoldReader { isSplit in
            if isSplit, let selected {
                splitLayout(selected)
            } else {
                singleColumn
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("Needs Review")
    }

    // MARK: - One column

    private var singleColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                intro
                if series.isEmpty {
                    ContentUnavailableView("All Matched", systemImage: "checkmark.seal",
                                           description: Text("New files that need a decision show up here."))
                        .padding(.top, 40)
                }
                ForEach(series) { s in
                    ReviewCard(series: s)
                }
                if !series.isEmpty {
                    footnote
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
    }

    private var intro: some View {
        Text("These files didn’t match confidently. Pick the right series, or keep them unmatched.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private var footnote: some View {
        Text("Unmatched files stay readable, with a cover made from their first page. Match them any time from the series menu.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    // MARK: - Two panes at the fold

    private func splitLayout(_ current: Series) -> some View {
        FoldSplit {
            ScrollView {
                queue(current)
                    .padding(.leading, 22)
                    .padding(.trailing, 14)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
            }
        } trailing: {
            MatchChooser(series: current)
                .id(current.id)
                .padding(.trailing, 12)
                .padding(.vertical, 10)
        }
        // The title is drawn in the leading pane, so both panes start at the same height.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    private func queue(_ current: Series) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle("Needs Review")
            intro
                .padding(.top, 4)
            VStack(spacing: 0) {
                ForEach(series) { s in
                    ReviewQueueRow(series: s, isSelected: s.id == current.id) {
                        selectedID = s.id
                    }
                    if s.id != series.last?.id {
                        Divider().padding(.leading, 66)
                    }
                }
            }
            .cardBackground(cornerRadius: 16)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.top, 16)
            footnote
                .padding(.top, 22)
                .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReviewCard: View {
    let series: Series
    @Environment(MetadataService.self) private var metadata
    @Environment(AppRouter.self) private var router
    @State private var showOthers = false
    @State private var choice: Int?
    @State private var working = false

    private var candidates: [AniListMedia] { series.candidates }
    private var best: AniListMedia? {
        if let choice, let c = candidates.first(where: { $0.id == choice }) { return c }
        return candidates.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                CoverView(urls: series.sortedVolumes.first.map { [$0.thumbnailURL] } ?? [], title: series.fileTitle, width: 40, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(series.sortedVolumes.first?.fileName ?? series.fileTitle).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(fileDetail).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let best {
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: choice == nil ? "Best match on AniList" : "Your choice")
                    HStack(alignment: .top, spacing: 12) {
                        CoverView(urls: best.coverURL.map { [$0] } ?? [], title: best.displayTitle, width: 64, cornerRadius: 5)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(best.displayTitle).font(.headline).lineLimit(2)
                            if let romaji = best.title.romaji, romaji != best.displayTitle {
                                Text(romaji).font(.caption).foregroundStyle(.secondary)
                            }
                            if let native = best.title.native {
                                Text(native).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(best.summaryLine).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let c = best.confidence {
                            Text("\(Int((c * 100).rounded()))%")
                                .font(.title3.weight(.bold)).monospacedDigit()
                                .foregroundStyle(c >= 0.7 ? Theme.warning : .secondary)
                        }
                    }
                    if candidates.count > 1 {
                        Button {
                            withAnimation { showOthers.toggle() }
                        } label: {
                            Label("\(candidates.count - 1) other match\(candidates.count == 2 ? "" : "es")",
                                  systemImage: showOthers ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        if showOthers {
                            ForEach(candidates.filter { $0.id != best.id }) { m in
                                Button {
                                    choice = m.id
                                    showOthers = false
                                } label: {
                                    MediaRow(media: m, isSelected: false)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else {
                Text("No match found on AniList.").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    metadata.keepUnmatched(series)
                } label: {
                    Text("Keep Unmatched").frame(maxWidth: .infinity).frame(height: 40)
                }
                .buttonStyle(.glass)
                if let best {
                    Button {
                        working = true
                        Task {
                            await metadata.apply(best, to: series, confidence: best.confidence)
                            working = false
                        }
                    } label: {
                        Group {
                            if working { ProgressView() } else { Text("Use This Match") }
                        }
                        .frame(maxWidth: .infinity).frame(height: 40)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                } else {
                    Button {
                        router.changeMatchSeries = series
                    } label: {
                        Text("Search AniList").frame(maxWidth: .infinity).frame(height: 40)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                }
            }
            .fontWeight(.semibold)
            if best != nil {
                Button("Search AniList") { router.changeMatchSeries = series }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .cardBackground()
    }

    private var fileDetail: String {
        let pages = series.volumes.reduce(0) { $0 + $1.pageCount }
        let n = series.volumes.count
        return n == 1 ? "\(pages) pages" : "\(n) files · \(pages) pages"
    }
}
