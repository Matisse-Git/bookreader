import Foundation
import Observation
import SwiftData

enum MatchOutcome: Equatable {
    case matched(title: String)
    case review(candidates: Int)
    case offline
    case noResults
}

/// Looks series up on AniList and MangaDex and applies what it finds.
@MainActor
@Observable
final class MetadataService {
    /// True after a lookup failed because AniList couldn't be reached.
    var isOffline = false
    var isRefreshing = false
    var lastError: String?
    /// Matches for Home Server series are kept on the server.
    @ObservationIgnored weak var homeServer: HomeServerService?

    private let container: ModelContainer
    private let settings: AppSettings
    private var context: ModelContext { container.mainContext }

    init(container: ModelContainer, settings: AppSettings) {
        self.container = container
        self.settings = settings
    }

    /// Searches AniList for a series and either applies the best match or sends it to Needs Review.
    @discardableResult
    func match(_ series: Series) async -> MatchOutcome {
        if AppEnvironment.isDemo || series.isRemote { return .noResults }
        let results: [AniListMedia]
        do {
            results = try await AniListClient.shared.search(series.fileTitle)
            isOffline = false
        } catch AniListError.offline {
            isOffline = true
            series.matchState = .pending
            try? context.save()
            return .offline
        } catch {
            series.matchState = .pending
            return .offline
        }
        let ranked = TitleMatcher.rank(results, for: series.fileTitle)
        guard let best = ranked.first else {
            series.matchState = .needsReview
            series.candidates = []
            try? context.save()
            return .noResults
        }
        let confidence = best.confidence ?? 0
        if confidence >= settings.autoMatchThreshold {
            await apply(best, to: series, confidence: confidence)
            return .matched(title: series.title(settings.titleLanguage))
        }
        series.matchState = .needsReview
        series.matchConfidence = confidence
        series.candidates = Array(ranked.prefix(5))
        try? context.save()
        return .review(candidates: min(ranked.count, 5))
    }

    /// Search used by Change Match and Needs Review, ranked against the file names.
    func search(_ text: String, for series: Series?, formats: [String]? = nil) async throws -> [AniListMedia] {
        if let id = AniListClient.mediaID(fromLink: text), text.contains("anilist.co") || Int(text) != nil {
            var media = try await AniListClient.shared.media(id: id)
            media.confidence = series.map { TitleMatcher.confidence(fileTitle: $0.fileTitle, media: media) }
            return [media]
        }
        let results = try await AniListClient.shared.search(text, formats: formats)
        return TitleMatcher.rank(results, for: series?.fileTitle ?? text)
    }

    /// Copies titles, cover and details onto the series. Progress, volume numbers and status stay.
    func apply(_ media: AniListMedia, to series: Series, confidence: Double?) async {
        if series.isRemote {
            // The server keeps the match; it comes back with the next sync.
            if series.anilistID != media.id {
                series.mangaDexID = nil
                series.volumeCovers = [:]
            }
            do {
                try await homeServer?.setMatch(series, anilistID: media.id)
            } catch {
                lastError = error.localizedDescription
                return
            }
            if settings.mangaDexCovers { await fetchMangaDex(for: series) }
            return
        }
        // Another series in the library may already be this AniList entry: merge into it.
        let sid = series.serverID
        if let existing = try? context.fetch(FetchDescriptor<Series>()).first(where: { $0.anilistID == media.id && $0.id != series.id && $0.serverID == sid }) {
            for v in series.volumes { v.series = existing }
            context.delete(series)
            try? context.save()
            return
        }
        if series.anilistID != media.id {
            series.mangaDexID = nil
            series.volumeCovers = [:]
            for v in series.volumes { v.coverURL = nil }
        }
        series.anilistID = media.id
        series.englishTitle = media.title.english
        series.romajiTitle = media.title.romaji
        series.nativeTitle = media.title.native
        series.synonyms = media.synonyms ?? []
        series.format = media.format
        series.publishingStatus = media.status
        series.totalVolumes = media.volumes
        series.authors = media.authors.isEmpty ? nil : media.authors.joined(separator: ", ")
        series.genres = media.genres ?? []
        series.averageScore = media.averageScore
        series.summary = media.plainDescription
        series.startYear = media.startDate?.year
        series.isAdult = media.isAdult ?? false
        series.coverURL = media.coverURL?.absoluteString
        series.matchState = .matched
        series.matchConfidence = confidence ?? series.matchConfidence
        series.candidatesData = nil
        series.metadataUpdatedAt = Date()
        try? context.save()
        if settings.mangaDexCovers {
            await fetchMangaDex(for: series)
        }
    }

    func keepUnmatched(_ series: Series) {
        if series.isRemote {
            Task { try? await homeServer?.setMatch(series, anilistID: nil) }
        }
        series.matchState = .keptUnmatched
        series.candidatesData = nil
        try? context.save()
    }

    /// Volume covers, and the volumes out so far for a series still releasing.
    func fetchMangaDex(for series: Series) async {
        guard let anilistID = series.anilistID else { return }
        do {
            if series.mangaDexID == nil {
                let titles = [series.romajiTitle, series.englishTitle].compactMap { $0 }
                series.mangaDexID = try await MangaDexClient.shared.findManga(anilistID: anilistID, titles: titles)
            }
            guard let id = series.mangaDexID else { return }
            let covers = try await MangaDexClient.shared.volumeCovers(mangaID: id)
            series.volumeCovers = covers
            for v in series.volumes {
                if let n = v.number { v.coverURL = covers[Volume.format(n)] }
            }
            if series.publishingStatus != "FINISHED" || series.totalVolumes == nil,
               let out = MangaDexClient.volumesOut(covers) {
                series.totalVolumes = max(out, series.totalVolumes ?? 0)
            }
            try? context.save()
        } catch {
            // Covers are a nice-to-have; first pages stand in for them.
        }
    }

    /// Re-fetches details for every matched series, and retries the ones waiting for a match.
    func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let all = (try? context.fetch(FetchDescriptor<Series>())) ?? []
        for series in all {
            if series.isRemote {
                if series.anilistID != nil && settings.mangaDexCovers { await fetchMangaDex(for: series) }
                continue
            }
            if let id = series.anilistID {
                if let media = try? await AniListClient.shared.media(id: id) {
                    await apply(media, to: series, confidence: series.matchConfidence)
                }
            } else if series.matchState == .pending {
                await match(series)
            }
        }
        settings.metadataUpdatedAt = Date()
    }

    func retryPending() async {
        let pending = ((try? context.fetch(FetchDescriptor<Series>())) ?? []).filter { $0.matchState == .pending && !$0.isRemote }
        for series in pending {
            if case .offline = await match(series) { break }
        }
    }
}
