import SwiftData
import SwiftUI

/// A file in the Needs Review queue on the open inner screen: file name, the guessed series, and why it
/// needs a decision ("3 possible matches", "Low confidence · 61%").
struct ReviewQueueRow: View {
    let series: Series
    var isSelected: Bool
    var action: () -> Void

    private var candidates: [AniListMedia] { series.candidates }
    private var firstVolume: Volume? { series.sortedVolumes.first }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CoverView(urls: firstVolume.map { [$0.thumbnailURL] } ?? [], title: series.fileTitle, width: 40, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(firstVolume?.fileName ?? series.fileTitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(guess)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(reason)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.warning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(isSelected ? Theme.accent.opacity(0.07) : Color.clear)
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle().fill(Theme.accent).frame(width: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// "Senbazuru · Vol. 1" when there are several candidates; "Hollow Orbit?" for one unsure match.
    private var guess: String {
        if candidates.count == 1, let only = candidates.first { return "\(only.displayTitle)?" }
        if let firstVolume { return "\(series.fileTitle) · \(firstVolume.label)" }
        return series.fileTitle
    }

    private var reason: String {
        if candidates.count > 1 { return "\(candidates.count) possible matches" }
        if let c = candidates.first?.confidence { return "Low confidence · \(Int((c * 100).rounded()))%" }
        return "No match found"
    }
}

/// "Choose a match" for one file: search AniList, pick a candidate, then Keep Unmatched or Use This Match.
/// The trailing pane of Needs Review on the open inner screen. Uses the same search and apply as the
/// Change Match sheet.
struct MatchChooser: View {
    let series: Series
    @Environment(MetadataService.self) private var metadata
    @State private var query = ""
    @State private var results: [AniListMedia] = []
    @State private var selected: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var applying = false

    private var selectedMedia: AniListMedia? {
        guard let selected else { return nil }
        return results.first { $0.id == selected }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    heading
                    searchField
                    candidateList
                }
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 12)
            }
            buttons
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .disabled(applying)
        .onAppear(perform: start)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Choose a match")
                .font(.title3.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Text("For \(series.sortedVolumes.first?.fileName ?? series.fileTitle) · \(fileDetail)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search AniList", text: $query)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { Task { await search() } }
            Text("AniList")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var candidateList: some View {
        if loading {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.vertical, 20)
        } else if let error {
            Text(error)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if results.isEmpty {
            Text("No results. Try another spelling.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        VStack(spacing: 8) {
            ForEach(results) { media in
                candidate(media)
            }
        }
    }

    private func candidate(_ media: AniListMedia) -> some View {
        let isOn = selected == media.id
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            selected = media.id
        } label: {
            MediaRow(media: media, isSelected: isOn)
                .padding(10)
                .background(isOn ? Theme.accent.opacity(0.05) : Color.clear, in: shape)
                .overlay(shape.strokeBorder(isOn ? Theme.accent : Color.primary.opacity(0.16), lineWidth: isOn ? 2 : 1))
                .opacity(media.format == "NOVEL" ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button {
                metadata.keepUnmatched(series)
            } label: {
                Text("Keep Unmatched").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).frame(minHeight: 40)
            }
            .buttonStyle(.glass)
            Button {
                Task { await apply() }
            } label: {
                applyLabel.frame(maxWidth: .infinity).frame(minHeight: 40)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
            .disabled(selectedMedia == nil)
        }
        .fontWeight(.semibold)
    }

    @ViewBuilder
    private var applyLabel: some View {
        if applying {
            ProgressView()
        } else {
            Text("Use This Match")
        }
    }

    private var fileDetail: String {
        let pages = series.volumes.reduce(0) { $0 + $1.pageCount }
        let n = series.volumes.count
        return n == 1 ? "\(pages) pages" : "\(n) files · \(pages) pages"
    }

    /// Starts from the candidates found at import; searches AniList when there are none.
    private func start() {
        guard results.isEmpty else { return }
        query = series.fileTitle
        results = series.candidates
        selected = results.first?.id
        if results.isEmpty { Task { await search() } }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true
        error = nil
        do {
            results = try await metadata.search(text.isEmpty ? series.fileTitle : text, for: series)
            if selectedMedia == nil { selected = results.first?.id }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "AniList can’t be reached"
        }
        loading = false
    }

    private func apply() async {
        guard let media = selectedMedia else { return }
        applying = true
        await metadata.apply(media, to: series, confidence: media.confidence)
        applying = false
    }
}
