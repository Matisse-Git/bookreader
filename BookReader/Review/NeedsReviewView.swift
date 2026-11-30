import SwiftData
import SwiftUI

/// Series whose files didn't match AniList confidently.
struct NeedsReviewView: View {
    @Query(filter: #Predicate<Series> { $0.matchStateRaw == "needsReview" }, sort: \Series.addedAt) private var series: [Series]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("These files didn’t match confidently. Pick the right series, or keep them unmatched.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if series.isEmpty {
                    ContentUnavailableView("All Matched", systemImage: "checkmark.seal",
                                           description: Text("New files that need a decision show up here."))
                        .padding(.top, 40)
                }
                ForEach(series) { s in
                    ReviewCard(series: s)
                }
                if !series.isEmpty {
                    Text("Unmatched files stay readable, with a cover made from their first page. Match them any time from the series menu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("Needs Review")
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
