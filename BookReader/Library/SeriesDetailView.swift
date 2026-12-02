import SwiftData
import SwiftUI

/// A series: details from AniList, its volumes (with missing ones greyed), and problems.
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

    private var items: [Item] {
        var list: [Item] = []
        if filter != .missing { list += series.sortedVolumes.map { Item.owned($0) } }
        if filter != .owned { list += series.missingNumbers.map { Item.missing($0) } }
        return list.sorted { $0.sortKey < $1.sortKey }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let summary = series.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(showFullSummary ? nil : 3)
                        .onTapGesture { withAnimation { showFullSummary.toggle() } }
                }
                stats
                volumesSection
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(alignment: .top) { backdrop }
        .background(Theme.groupedBackground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    LibraryActions.markRead(series, read: !series.isFinishedReading, context: context, sync: sync)
                } label: {
                    Label(series.isFinishedReading ? "Mark Series as Unread" : "Mark Series as Read",
                          systemImage: series.isFinishedReading ? "checkmark.circle.fill" : "checkmark.circle")
                }
                Menu {
                    SeriesMenuItems(series: series) { removing = series }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .removeSeriesDialog($removing) { dismiss() }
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
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(urls: series.coverURLs, title: title, width: 118, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.title2.weight(.bold)).lineLimit(3)
                    if let subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(detailLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if series.matchState != .matched {
                        Button {
                            router.changeMatchSeries = series
                        } label: {
                            Label(series.matchState == .pending ? "Waiting for AniList" : "Find on AniList", systemImage: "magnifyingglass")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.top, 2)
                    }
                }
            }
            if let v = series.continueVolume {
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
        .padding(.top, 8)
    }

    private func continueTitle(_ v: Volume) -> String {
        v.currentPage > 0 ? "Continue · \(v.label), p. \(v.currentPage + 1)" : "Start \(v.label)"
    }

    private var detailLine: String {
        var parts: [String] = []
        if let a = series.authors { parts.append(a) }
        if !series.genres.isEmpty { parts.append(series.genres.prefix(2).joined(separator: ", ")) }
        if let s = series.averageScore { parts.append("AniList \(s)%") }
        if parts.isEmpty { parts.append("\(series.volumes.count) file\(series.volumes.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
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

    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Volumes").font(.title3.weight(.bold))
                Spacer()
            }
            if !series.missingNumbers.isEmpty {
                Picker("Show", selection: $filter) {
                    Text("All \(series.sortedVolumes.count + series.missingNumbers.count)").tag(Filter.all)
                    Text("Owned \(series.sortedVolumes.count)").tag(Filter.owned)
                    Text("Missing \(series.missingNumbers.count)").tag(Filter.missing)
                }
                .pickerStyle(.segmented)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 14, alignment: .top)], spacing: 18) {
                ForEach(items) { item in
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
