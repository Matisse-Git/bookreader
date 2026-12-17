import SwiftData
import SwiftUI
import UIKit

/// A manga on the AniList list that isn't in the library being shown (server or this device).
struct MissingSeriesRoute: Hashable {
    var mediaID: Int
    /// Which library it's missing from: the Home Server's, or this device's.
    var server: Bool
}

/// "Vol. 5 isn't on Gaming-Desktop": where a missing file goes on the PC.
struct PCPathNote: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var path: String?
}

extension View {
    func pcPathAlert(_ note: Binding<PCPathNote?>) -> some View {
        alert(note.wrappedValue?.title ?? "", isPresented: Binding(get: { note.wrappedValue != nil }, set: { if !$0 { note.wrappedValue = nil } }),
              presenting: note.wrappedValue) { n in
            if let path = n.path {
                Button("Copy Path") { UIPasteboard.general.string = path }
            }
            Button("OK", role: .cancel) {}
        } message: { n in
            Text(n.message)
        }
    }
}

@MainActor
enum MissingSeriesActions {
    /// The series a missing AniList entry becomes on this device when files are added to it: matched to
    /// that entry from the start, so it never lands in Needs Review.
    static func localSeries(for media: AniListMedia, context: ModelContext, metadata: MetadataService) -> Series {
        let all = (try? context.fetch(FetchDescriptor<Series>())) ?? []
        if let s = all.first(where: { !$0.isRemote && $0.anilistID == media.id }) { return s }
        let s = Series(fileTitle: media.title.english ?? media.title.romaji ?? media.title.native ?? "Untitled")
        s.anilistID = media.id
        s.englishTitle = media.title.english
        s.romajiTitle = media.title.romaji
        s.nativeTitle = media.title.native
        s.coverURL = media.coverURL?.absoluteString
        s.totalVolumes = media.volumes
        s.publishingStatus = media.status
        s.isAdult = media.isAdult ?? false
        s.matchState = .matched
        s.matchConfidence = 1
        context.insert(s)
        try? context.save()
        Task { await metadata.apply(media, to: s, confidence: 1) }
        return s
    }

    /// I Have This…: an unmatched series in the library is this AniList entry.
    static func link(_ series: Series, to entry: ShelfEntry, metadata: MetadataService) async {
        let media = (try? await AniListClient.shared.media(id: entry.id)) ?? entry.media
        await metadata.apply(media, to: series, confidence: 1)
    }

    /// "D:\BookServer\Manga\Berserk", or nil when the server hasn't said where its book folder is.
    static func note(volume: Int?, folder: String, library: String?, home: HomeServerService) -> PCPathNote {
        let path = home.pcPath(library: library, folder: folder)
        let what = volume.map { "Vol. \($0)" } ?? "This series"
        let place = path ?? "the “\(folder)” folder\(library.map { " in the \($0) library" } ?? "") in the book folder"
        let message = volume == nil
            ? "Add a folder named “\(folder)” with its volumes to \(library.map { "the \($0) library" } ?? "a library") on your PC\(path.map { ":\n\($0)" } ?? ""). It shows up here a few seconds later."
            : "Put the file in \(place) on your PC. It shows up here a few seconds later."
        return PCPathNote(title: "\(what) Isn’t on \(home.serverName)", message: message, path: path)
    }
}

// MARK: - Library tile

/// A greyed series in the Library grid: its AniList cover, title and list status.
struct MissingSeriesTile: View {
    let entry: ShelfEntry
    var server: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(AppLock.self) private var lock

    private var blurred: Bool { entry.isAdult && settings.adultMode == .blur && !lock.adultUnlocked }

    var body: some View {
        NavigationLink(value: MissingSeriesRoute(mediaID: entry.id, server: server)) {
            VStack(alignment: .leading, spacing: 7) {
                CoverView(urls: entry.media.coverURL.map { [$0] } ?? [], title: entry.title(settings.titleLanguage), greyed: true, blurred: blurred)
                    .overlay(alignment: .topTrailing) {
                        if blurred {
                            Text("18+").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule()).padding(5)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(blurred ? "Hidden title" : entry.title(settings.titleLanguage))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text(blurred ? "Face ID to show" : entry.listLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded {
            if blurred && settings.adultRequiresFaceID { Task { await lock.unlockAdult() } }
        })
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title(settings.titleLanguage)), not in library, \(entry.listLabel)")
    }
}

/// Don't Show in Library, I Have This…
struct MissingSeriesMenuItems: View {
    let entry: ShelfEntry
    var onLink: () -> Void
    @Environment(AniListShelf.self) private var shelf

    var body: some View {
        Button("I Have This…", systemImage: "link") { onLink() }
        Button("Don’t Show in Library", systemImage: "eye.slash") { shelf.hide(entry.id) }
    }
}

// MARK: - The series page

/// A missing series: AniList details and every volume greyed. Turns into the real series page as soon as
/// files for it arrive in this library.
struct MissingSeriesView: View {
    let route: MissingSeriesRoute
    @Query private var everySeries: [Series]

    private var owned: Series? {
        everySeries.first { $0.anilistID == route.mediaID && $0.isRemote == route.server && !$0.volumes.isEmpty }
    }

    var body: some View {
        if let owned {
            SeriesDetailView(series: owned)
        } else {
            MissingSeriesPage(route: route)
        }
    }
}

private struct MissingSeriesPage: View {
    let route: MissingSeriesRoute
    @Environment(AniListShelf.self) private var shelf
    @Environment(AppSettings.self) private var settings
    @Environment(HomeServerService.self) private var home
    @Environment(ImportManager.self) private var importer
    @Environment(MetadataService.self) private var metadata
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var media: AniListMedia?
    @State private var covers: [String: String] = [:]
    @State private var volumesOut: Int?
    /// Files being picked: all of them (nil number) or one volume.
    @State private var adding: AddTarget?
    @State private var note: PCPathNote?
    @State private var linking: ShelfEntry?
    @State private var showFullSummary = false

    private struct AddTarget: Equatable { var number: Int? }

    private var entry: ShelfEntry? { shelf.entry(route.mediaID) }
    private var shown: AniListMedia? { media ?? entry?.media }
    private var title: String {
        if let entry { return entry.title(settings.titleLanguage) }
        return shown?.displayTitle ?? "Series"
    }

    private var folder: String {
        entry?.folderName ?? ShelfEntry(media: shown ?? AniListMedia(id: route.mediaID, title: .init()), status: "PLANNING").folderName
    }

    /// Volumes out: AniList's count, or MangaDex's for a series still releasing.
    private var totalVolumes: Int? {
        let total = max(shown?.volumes ?? 0, shown?.status == "FINISHED" ? 0 : (volumesOut ?? 0))
        return total > 0 && total < 500 ? total : nil
    }

    /// One column on iPhone, the Duo's outer screen and its inner screen in portrait. On the open inner
    /// screen the series sits on the leading half and its volumes on the trailing half.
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
        .task { await load() }
        .fileImporter(isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
                      allowedContentTypes: ImportTypes.all, allowsMultipleSelection: adding?.number == nil) { result in
            let target = adding
            adding = nil
            guard case .success(let urls) = result, !urls.isEmpty, let target, let media = shown else { return }
            // Matched to this AniList entry from the start, whatever the files are called.
            let series = MissingSeriesActions.localSeries(for: media, context: context, metadata: metadata)
            if let n = target.number, let url = urls.first {
                importer.importVolume(url, into: series, number: n)
            } else {
                importer.importFiles(urls, into: series)
            }
        }
        .pcPathAlert($note)
        .sheet(item: $linking) { entry in
            LinkSeriesSheet(entry: entry, server: route.server)
        }
    }

    private var singleColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if route.server { serverCard }
            summary
            volumesSection(columns: VolumeGrid.single)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 30)
    }

    /// The leading half beside the fold, 22 pt from the screen edge and 24 pt from the crease.
    private var infoPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if route.server { serverCard }
            summary
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .padding(.bottom, 30)
    }

    /// The trailing half beside the fold: every volume, four to a row.
    private var volumesPane: some View {
        volumesSection(columns: VolumeGrid.pane)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .padding(.top, 14)
            .padding(.bottom, 30)
    }

    /// I Have This… and Don’t Show in Library go in the system's overflow menu, at the end of the column.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let entry {
            ToolbarOverflowMenu {
                Button("I Have This…", systemImage: "link") { linking = entry }
                Button("Don’t Show in Library", systemImage: "eye.slash") {
                    shelf.hide(entry.id)
                    dismiss()
                }
            }
        }
    }

    private var backdrop: some View {
        CachedImage(urls: shown?.coverURL.map { [$0] } ?? [], maxPixel: 300) { Color.clear }
            .frame(height: 420)
            .blur(radius: 50)
            .saturation(0)
            .opacity(0.4)
            .mask(LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var summary: some View {
        if let text = shown?.plainDescription, !text.isEmpty {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(showFullSummary ? nil : 3)
                .onTapGesture { withAnimation { showFullSummary.toggle() } }
        }
    }

    private func load() async {
        if media == nil { media = try? await AniListClient.shared.media(id: route.mediaID) }
        guard settings.mangaDexCovers, covers.isEmpty, let m = shown else { return }
        let titles = [m.title.romaji, m.title.english].compactMap { $0 }
        if let id = try? await MangaDexClient.shared.findManga(anilistID: m.id, titles: titles),
           let found = try? await MangaDexClient.shared.volumeCovers(mangaID: id) {
            covers = found
            volumesOut = MangaDexClient.volumesOut(found)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(urls: shown?.coverURL.map { [$0] } ?? [], title: title, width: 118, greyed: true, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.title2.weight(.bold)).lineLimit(3)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                    if let line = shown?.summaryLine { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    if let entry {
                        Label(entry.listLabel, systemImage: "list.bullet")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.top, 2)
                    }
                }
            }
            if !route.server {
                ProminentButton(title: "Add Files", systemImage: "plus") { adding = AddTarget(number: nil) }
            }
        }
        .padding(.top, 8)
    }

    private var subtitle: String? {
        guard settings.showRomajiSubtitle, let m = shown else { return nil }
        let other = settings.titleLanguage == .romaji ? m.title.english : m.title.romaji
        let parts = [other == title ? nil : other, m.title.native].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The server view never adds files: they go in the book folder on the PC.
    private var serverCard: some View {
        let library = home.defaultLibrary
        let path = home.pcPath(library: library, folder: folder)
        return VStack(alignment: .leading, spacing: 8) {
            Label("Not on \(home.serverName)", systemImage: "desktopcomputer")
                .font(.subheadline.weight(.semibold))
            Text("Add a folder named “\(folder)” with its volumes to \(library.map { "the \($0) library" } ?? "a library") on your PC. It shows up here a few seconds later.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let path {
                HStack(spacing: 10) {
                    Text(path)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Copy Path") { UIPasteboard.general.string = path }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.glass)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: 18)
    }

    private func volumesSection(columns: [GridItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Volumes").font(.title3.weight(.bold))
            if let total = totalVolumes {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(1...total, id: \.self) { n in
                        MissingVolumeTile(number: n, coverURL: covers[String(n)], seriesTitle: title, canAdd: !route.server) {
                            if route.server {
                                note = MissingSeriesActions.note(volume: n, folder: folder, library: home.defaultLibrary, home: home)
                            } else {
                                adding = AddTarget(number: n)
                            }
                        }
                    }
                }
            } else {
                Text(route.server ? "AniList doesn’t list this series’ volumes yet." : "AniList doesn’t list this series’ volumes yet. Add Files brings in whatever you have.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - I Have This…

/// Picks the unmatched series in the library that this AniList entry is, and matches it.
struct LinkSeriesSheet: View {
    let entry: ShelfEntry
    var server: Bool
    @Query(sort: \Series.fileTitle) private var everySeries: [Series]
    @Environment(AppSettings.self) private var settings
    @Environment(MetadataService.self) private var metadata
    @Environment(\.dismiss) private var dismiss
    @State private var working: UUID?

    private var candidates: [Series] {
        everySeries.filter { $0.isRemote == server && !$0.volumes.isEmpty && $0.matchState != .matched }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(candidates) { s in
                        Button {
                            working = s.id
                            Task {
                                await MissingSeriesActions.link(s, to: entry, metadata: metadata)
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(urls: s.coverURLs, title: s.title(settings.titleLanguage), width: 40, cornerRadius: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.title(settings.titleLanguage)).font(.subheadline.weight(.semibold))
                                    Text(detail(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if working == s.id { ProgressView() }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(working != nil)
                    }
                } footer: {
                    Text("Only series that aren’t matched to AniList yet are listed. The one you pick is matched to “\(entry.title(settings.titleLanguage))”.")
                }
            }
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView("Nothing to Match", systemImage: "checkmark.circle",
                                           description: Text("Every series in this library is already matched to AniList."))
                }
            }
            .navigationTitle("Which Series Is It?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .trailingSheet()
    }

    private func detail(_ s: Series) -> String {
        let state: String
        switch s.matchState {
        case .needsReview: state = "Needs Review"
        case .keptUnmatched: state = "Kept without AniList"
        default: state = "Waiting for AniList"
        }
        return "\(state) · \(s.volumes.count) file\(s.volumes.count == 1 ? "" : "s")"
    }
}

// MARK: - Settings › AniList › Hidden from Library

struct HiddenFromLibraryView: View {
    @Environment(AniListShelf.self) private var shelf
    @Environment(AppSettings.self) private var settings

    private var ids: [Int] {
        shelf.hidden.sorted { a, b in
            (shelf.entry(a)?.title(settings.titleLanguage) ?? "~").localizedStandardCompare(shelf.entry(b)?.title(settings.titleLanguage) ?? "~") == .orderedAscending
        }
    }

    var body: some View {
        List {
            ForEach(ids, id: \.self) { id in
                let entry = shelf.entry(id)
                HStack(spacing: 12) {
                    CoverView(urls: entry?.media.coverURL.map { [$0] } ?? [], title: entry?.title(settings.titleLanguage) ?? "AniList", width: 40, cornerRadius: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry?.title(settings.titleLanguage) ?? "AniList entry \(id)").font(.subheadline.weight(.semibold))
                        Text(entry?.statusLabel ?? "No longer on your list").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show") { shelf.unhide(id) }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.glass)
                }
            }
        }
        .overlay {
            if ids.isEmpty {
                ContentUnavailableView("Nothing Hidden", systemImage: "eye",
                                       description: Text("Long-press a greyed series in the Library and choose Don’t Show in Library."))
            }
        }
        .navigationTitle("Hidden from Library")
        .navigationBarTitleDisplayMode(.inline)
    }
}
