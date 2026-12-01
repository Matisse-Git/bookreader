import Foundation
import Observation
import SwiftData

/// AniList and this iPhone disagree about how far a series has been read.
struct SyncConflict: Identifiable, Equatable {
    let id = UUID()
    var seriesID: UUID
    var title: String
    var remoteVolumes: Int
    var localRead: Int
    var localDetail: String
    var total: Int?
}

/// Keeps volumes read, status and score in step with the AniList list.
@MainActor
@Observable
final class SyncService {
    var isSyncing = false
    var conflicts: [SyncConflict] = []
    var lastSync: Date? = UserDefaults.standard.object(forKey: "anilist.lastSync") as? Date {
        didSet { UserDefaults.standard.set(lastSync, forKey: "anilist.lastSync") }
    }
    var lastError: String?

    private let container: ModelContainer
    private let settings: AppSettings
    private let account: AniListAccount
    private var context: ModelContext { container.mainContext }
    /// Last values sent per AniList id, to describe changes ("Volumes read 4 → 5").
    private var lastPushed: [Int: Int] = [:]
    /// Series on the Home Server go there instead; the server keeps AniList up to date for them.
    @ObservationIgnored weak var homeServer: HomeServerService?

    init(container: ModelContainer, settings: AppSettings, account: AniListAccount) {
        self.container = container
        self.settings = settings
        self.account = account
    }

    /// Sends one series' progress after it changes.
    func push(_ series: Series) {
        if series.isRemote {
            homeServer?.changed(series)
            return
        }
        guard let token = account.token, let mediaID = series.anilistID else { return }
        let read = series.readCount
        let status = settings.syncStatus ? (series.readingStatus?.aniList) : nil
        let volumes = settings.syncVolumes ? read : nil
        let stars = settings.syncScore && series.score > 0 ? series.score : nil
        let title = series.title(settings.titleLanguage)
        let seriesID = series.id
        let before = lastPushed[mediaID]
        let isPrivate = settings.privateEntries
        Task {
            do {
                try await AniListClient.shared.save(mediaID: mediaID, status: status, volumes: volumes, stars: stars, isPrivate: isPrivate, token: token)
                lastPushed[mediaID] = read
                var detail: String
                if let before, before != read {
                    detail = "Volumes read \(before) → \(read)"
                } else if series.readingStatus == .completed {
                    detail = "Completed" + (stars.map { " · scored \($0) of 5" } ?? "")
                } else {
                    detail = "\(read) volume\(read == 1 ? "" : "s") read" + (status != nil ? " · \(series.readingStatus?.label ?? "")" : "")
                }
                log(title, detail, seriesID)
                lastError = nil
            } catch {
                lastError = (error as? LocalizedError)?.errorDescription
            }
        }
    }

    func syncIfNeeded() async {
        guard account.isConnected else { return }
        if let lastSync, Date().timeIntervalSince(lastSync) < 15 * 60 { return }
        await syncNow()
    }

    /// Pulls the AniList list, sends what's ahead here, and asks about what's ahead there.
    func syncNow() async {
        guard let token = account.token, !isSyncing else { return }
        if account.viewer == nil { await account.loadViewer() }
        guard let userID = account.viewer?.id else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let entries = try await AniListClient.shared.listEntries(userID: userID, token: token)
            let all = (try? context.fetch(FetchDescriptor<Series>())) ?? []
            for series in all where !series.isRemote {
                guard let id = series.anilistID else { continue }
                let local = series.readCount
                guard let remote = entries[id] else {
                    if local > 0 || series.readingStatus != nil { push(series) }
                    continue
                }
                lastPushed[id] = remote.progressVolumes ?? 0
                let remoteVolumes = remote.progressVolumes ?? 0
                if series.readingStatus == nil, let s = remote.status.flatMap(ReadingStatus.init(aniList:)) {
                    series.readingStatus = s
                }
                if series.score == 0, let score = remote.score, score > 0 { series.score = Int(score.rounded()) }
                if remoteVolumes > local && settings.syncVolumes {
                    if settings.alwaysUseFurthest {
                        applyRemote(remoteVolumes, to: series)
                    } else if !conflicts.contains(where: { $0.seriesID == series.id }) {
                        conflicts.append(conflict(for: series, remote: remoteVolumes))
                        log(series.title(settings.titleLanguage), "AniList is ahead: \(remoteVolumes) read there, \(local) here", series.id, conflict: true)
                    }
                } else if local > remoteVolumes {
                    push(series)
                }
            }
            try? context.save()
            lastSync = Date()
            lastError = nil
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription
        }
    }

    func conflict(for series: Series, remote: Int) -> SyncConflict {
        let local = series.readCount
        var detail = "\(local) read"
        if let v = series.continueVolume, v.currentPage > 0 {
            detail += ", \(v.label) at \(Int(v.progress * 100))%"
        }
        return SyncConflict(seriesID: series.id, title: series.title(settings.titleLanguage), remoteVolumes: remote,
                            localRead: local, localDetail: detail, total: series.totalVolumes)
    }

    /// Settles a conflict either way. "Always" stops asking.
    func resolve(_ conflict: SyncConflict, useAniList: Bool, always: Bool) {
        if always { settings.alwaysUseFurthest = true }
        conflicts.removeAll { $0.id == conflict.id }
        guard let series = ((try? context.fetch(FetchDescriptor<Series>())) ?? []).first(where: { $0.id == conflict.seriesID }) else { return }
        if useAniList {
            applyRemote(conflict.remoteVolumes, to: series)
            log(series.title(settings.titleLanguage), "Used AniList · \(conflict.remoteVolumes) read", series.id)
        } else {
            push(series)
        }
        try? context.save()
    }

    /// Marks the first `count` volumes as read.
    private func applyRemote(_ count: Int, to series: Series) {
        for (i, v) in series.readableVolumes.enumerated() {
            let shouldBeRead = v.number.map { Int($0) <= count } ?? (i < count)
            if shouldBeRead && !v.isFinished {
                v.isFinished = true
                v.finishedAt = Date()
                v.currentPage = max(0, v.pageCount - 1)
            }
        }
        LibraryActions.updateStatusAfterProgress(series)
    }

    private func log(_ title: String, _ detail: String, _ seriesID: UUID?, conflict: Bool = false) {
        context.insert(SyncEvent(seriesTitle: title, detail: detail, seriesID: seriesID, isConflict: conflict))
        try? context.save()
    }
}
