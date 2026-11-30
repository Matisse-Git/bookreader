import SwiftData
import SwiftUI

/// Searches series (every title and its romaji), volumes and file names.
struct SearchView: View {
    @Query private var allSeries: [Series]
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(AppLock.self) private var lock
    @State private var text = ""
    @State private var scope: Scope = .all

    enum Scope: String, CaseIterable, Identifiable {
        case all, series, volumes, files
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    private var visibleSeries: [Series] {
        allSeries.filter { !(settings.adultMode == .hide && $0.isAdultContent && !lock.adultUnlocked) }
    }

    struct SeriesHit: Identifiable {
        let series: Series
        let detail: String
        var id: UUID { series.id }
    }

    private var seriesHits: [SeriesHit] {
        let q = TitleMatcher.normalize(text)
        guard !q.isEmpty else { return [] }
        return visibleSeries.compactMap { s in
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

    private var volumeHits: [Volume] {
        let q = TitleMatcher.normalize(text)
        guard !q.isEmpty else { return [] }
        return seriesHits.flatMap { $0.series.readableVolumes.filter { $0.currentPage > 0 && !$0.isFinished } }
    }

    private var fileHits: [Volume] {
        let q = text.lowercased()
        guard !q.isEmpty else { return [] }
        return visibleSeries.flatMap(\.volumes).filter { $0.fileName.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if text.isEmpty {
                Section("Recently read") {
                    ForEach(visibleSeries.filter { $0.lastReadAt != nil }.sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }.prefix(6)) { s in
                        SeriesRow(series: s, detail: s.progressText)
                    }
                }
            }
            if scope == .all || scope == .series, !seriesHits.isEmpty {
                Section("Series") {
                    ForEach(seriesHits) { hit in
                        SeriesRow(series: hit.series, detail: hit.detail)
                    }
                }
            }
            if scope == .all || scope == .volumes, !volumeHits.isEmpty {
                Section("Volumes") {
                    ForEach(volumeHits) { v in
                        Button {
                            router.open(v)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(urls: v.coverURLs, title: v.label, width: 36, cornerRadius: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(v.series?.title(settings.titleLanguage) ?? ""), \(v.label)").font(.subheadline.weight(.semibold))
                                    Text("\(v.pageText) · reading").font(.caption).foregroundStyle(.secondary)
                                    if let d = v.lastReadAt { Text("Last read \(d.relativeShort)").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if scope == .all || scope == .files, !fileHits.isEmpty {
                Section("Files") {
                    ForEach(fileHits) { v in
                        Button {
                            if let s = v.series { router.show(s) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(v.fileName).font(.subheadline).lineLimit(1).truncationMode(.middle)
                                Text(fileDetail(v)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !text.isEmpty && seriesHits.isEmpty && fileHits.isEmpty {
                ContentUnavailableView.search(text: text)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, prompt: "Titles, romaji, files")
        .searchScopes($scope) {
            ForEach(Scope.allCases) { Text($0.label).tag($0) }
        }
    }

    private func fileDetail(_ v: Volume) -> String {
        guard let s = v.series else { return "" }
        if s.matchState == .needsReview { return "In Needs Review · no match yet" }
        return "\(s.title(settings.titleLanguage)) · \(v.label)"
    }
}

private struct SeriesRow: View {
    let series: Series
    var detail: String
    @Environment(AppSettings.self) private var settings

    var body: some View {
        NavigationLink(value: series.id) {
            HStack(spacing: 12) {
                CoverView(urls: series.coverURLs, title: series.title(settings.titleLanguage), width: 40, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(series.title(settings.titleLanguage)).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}
