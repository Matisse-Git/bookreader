import SwiftData
import SwiftUI
import UIKit

/// Changes to progress and status that several screens make.
@MainActor
enum LibraryActions {
    static func markRead(_ series: Series, read: Bool, context: ModelContext, sync: SyncService) {
        for v in series.readableVolumes {
            v.isFinished = read
            v.finishedAt = read ? (v.finishedAt ?? Date()) : nil
            v.currentPage = read ? max(0, v.pageCount - 1) : 0
        }
        if read {
            series.readingStatus = .completed
        } else if series.readingStatus == .completed {
            series.readingStatus = nil
        }
        try? context.save()
        sync.push(series)
    }

    static func markRead(_ volume: Volume, read: Bool, context: ModelContext, sync: SyncService) {
        volume.isFinished = read
        volume.finishedAt = read ? Date() : nil
        volume.currentPage = read ? max(0, volume.pageCount - 1) : 0
        if let series = volume.series {
            updateStatusAfterProgress(series)
            try? context.save()
            sync.push(series)
        }
    }

    /// Reading starts a series; finishing every volume of a finished series completes it.
    static func updateStatusAfterProgress(_ series: Series) {
        if series.isFinishedReading, series.publishingStatus == "FINISHED" || series.missingNumbers.isEmpty {
            series.readingStatus = .completed
        } else if series.readingStatus == nil || series.readingStatus == .planning || series.readingStatus == .completed {
            if series.readableVolumes.contains(where: { $0.currentPage > 0 || $0.isFinished }) {
                series.readingStatus = .reading
            }
        }
    }

    static func setStatus(_ status: ReadingStatus?, for series: Series, context: ModelContext, sync: SyncService) {
        series.readingStatus = status
        try? context.save()
        sync.push(series)
    }

    /// Opens the Files app at the app's folder.
    static func showInFiles(_ url: URL? = nil) {
        let target = (url?.deletingLastPathComponent() ?? AppPaths.documents).path
        if let open = URL(string: "shareddocuments://" + (target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target)) {
            UIApplication.shared.open(open)
        }
    }
}

/// The long-press menu for a series, also used as the series screen's More menu.
struct SeriesMenuItems: View {
    let series: Series
    var onRemove: () -> Void
    @Environment(AppRouter.self) private var router
    @Environment(SyncService.self) private var sync
    @Environment(HomeServerService.self) private var home
    @Environment(\.modelContext) private var context

    var body: some View {
        // A Home Server series leads with its download, as the server library's long-press menu does.
        if series.isRemote {
            downloadItems
            Divider()
        }
        if let v = series.continueVolume {
            Button {
                router.open(v)
            } label: {
                Text(v.currentPage > 0 ? "Continue Reading" : "Start Reading")
                Text(v.currentPage > 0 ? "\(v.label), p. \(v.currentPage + 1)" : v.label)
                Image(systemName: "book")
            }
        }
        Button {
            LibraryActions.markRead(series, read: !series.isFinishedReading, context: context, sync: sync)
        } label: {
            Label(series.isFinishedReading ? "Mark Series as Unread" : "Mark Series as Read", systemImage: "checkmark.circle")
        }
        Divider()
        Button("Change Match…", systemImage: "arrow.triangle.2.circlepath") { router.changeMatchSeries = series }
        Button("Edit Series…", systemImage: "square.and.pencil") { router.editSeries = series }
        Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") { router.collectSeries = series }
        Picker(selection: Binding(
            get: { series.readingStatus },
            set: { LibraryActions.setStatus($0, for: series, context: context, sync: sync) }
        )) {
            Text("None").tag(ReadingStatus?.none)
            ForEach(ReadingStatus.allCases) { s in
                Text(s.label).tag(ReadingStatus?.some(s))
            }
        } label: {
            Label("Status", systemImage: "flag")
            Text(series.readingStatus?.label ?? "None")
        }
        .pickerStyle(.menu)
        Button {
            series.markedAdult.toggle()
            try? context.save()
        } label: {
            Label(series.markedAdult ? "Unmark as 18+" : "Mark as 18+", systemImage: "eye.slash")
        }
        .disabled(series.isAdult)
        if series.isRemote {
            Divider()
            Button {
                let s = series
                Task { try? await home.hide(s) }
            } label: {
                Text("Hide from Library")
                Text("Undo it on the status page")
                Image(systemName: "eye.slash")
            }
            .disabled(!home.isOnline)
            Button(role: .destructive, action: onRemove) {
                Label("Delete from PC…", systemImage: "trash")
            }
            .disabled(!home.isOnline)
        } else {
            Button("Show in Files", systemImage: "folder") {
                LibraryActions.showInFiles(series.sortedVolumes.first?.fileURL)
            }
            Divider()
            Button(role: .destructive, action: onRemove) {
                Label("Remove from Library", systemImage: "trash")
            }
        }
    }
}

extension SeriesMenuItems {
    private var notDownloaded: [Volume] { series.readableVolumes.filter { !$0.isDownloaded } }

    /// Download for Offline ("4 volumes · 1.1 GB") and Remove Download.
    @ViewBuilder
    fileprivate var downloadItems: some View {
        if !notDownloaded.isEmpty {
            Button {
                home.download(series)
            } label: {
                Text("Download for Offline")
                Text(downloadDetail)
                Image(systemName: "arrow.down.circle")
            }
            .disabled(!home.isOnline)
        }
        if series.readableVolumes.contains(where: { $0.isDownloaded }) {
            Button("Remove Download", systemImage: "xmark.circle") { home.removeDownloads(series) }
        }
    }

    private var downloadDetail: String {
        let volumes = notDownloaded
        var text = "\(volumes.count) volume\(volumes.count == 1 ? "" : "s")"
        let bytes = volumes.reduce(Int64(0)) { $0 + $1.fileSize }
        if bytes > 0 { text += " · " + bytes.formatted(.byteCount(style: .file)) }
        return text
    }
}

/// Asks before removing a series and its files.
struct RemoveSeriesDialog: ViewModifier {
    @Binding var series: Series?
    var onRemoved: () -> Void = {}
    @Environment(ImportManager.self) private var importer
    @Environment(AppSettings.self) private var settings
    @Environment(HomeServerService.self) private var home
    @State private var failure: String?

    private var isRemote: Bool { series?.isRemote ?? false }

    func body(content: Content) -> some View {
        content.confirmationDialog(
            isRemote ? "Delete \(series?.title(settings.titleLanguage) ?? "this series") from your PC?"
                : "Remove \(series?.title(settings.titleLanguage) ?? "this series")?",
            isPresented: Binding(get: { series != nil }, set: { if !$0 { series = nil } }),
            titleVisibility: .visible
        ) {
            if isRemote {
                Button("Delete from PC", role: .destructive) {
                    if let s = series {
                        Task {
                            do {
                                try await home.deleteFromPC(s)
                                onRemoved()
                            } catch {
                                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                            }
                        }
                    }
                    series = nil
                }
            } else {
                Button("Remove from Library", role: .destructive) {
                    if let s = series {
                        importer.remove(s)
                        onRemoved()
                    }
                    series = nil
                }
            }
        } message: {
            Text(isRemote
                 ? "Its folder is moved to the Recycle Bin on \(home.serverName), and it disappears from every device. To keep the files, choose Hide from Library instead."
                 : "Its files are deleted from this iPhone. Progress is lost.")
        }
        .alert("Couldn’t Delete", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}

extension View {
    func removeSeriesDialog(_ series: Binding<Series?>, onRemoved: @escaping () -> Void = {}) -> some View {
        modifier(RemoveSeriesDialog(series: series, onRemoved: onRemoved))
    }
}
