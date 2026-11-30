import CoreSpotlight
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Puts series and in-progress volumes into Spotlight. Tapping one opens it in the app.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    static let activityType = "io.github.matisse-git.bookreader.continue"

    private var pending: Task<Void, Never>?

    func reindex(container: ModelContainer, settings: AppSettings) {
        guard !AppEnvironment.isDemo else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            let all = (try? container.mainContext.fetch(FetchDescriptor<Series>())) ?? []
            var items: [CSSearchableItem] = []
            for s in all {
                if settings.hideAdultFromSpotlight && s.isAdultContent { continue }
                if settings.adultMode == .hide && s.isAdultContent { continue }
                let attrs = CSSearchableItemAttributeSet(contentType: .content)
                attrs.title = s.title(settings.titleLanguage)
                attrs.alternateNames = [s.englishTitle, s.romajiTitle, s.nativeTitle, s.fileTitle].compactMap { $0 }
                attrs.contentDescription = "Manga · \(s.progressText)"
                attrs.thumbnailURL = s.readableVolumes.first?.thumbnailURL
                attrs.keywords = s.genres + (s.authors.map { [$0] } ?? [])
                items.append(CSSearchableItem(uniqueIdentifier: "series:\(s.id.uuidString)", domainIdentifier: "series", attributeSet: attrs))
                if let v = s.continueVolume, v.currentPage > 0 {
                    let va = CSSearchableItemAttributeSet(contentType: .content)
                    va.title = "\(s.title(settings.titleLanguage)), \(v.label)"
                    va.contentDescription = "Continue · \(v.pageText)"
                    va.thumbnailURL = v.thumbnailURL
                    items.append(CSSearchableItem(uniqueIdentifier: "volume:\(v.id.uuidString)", domainIdentifier: "volume", attributeSet: va))
                }
            }
            let index = CSSearchableIndex.default()
            try? await index.deleteAllSearchableItems()
            try? await index.indexSearchableItems(items)
        }
    }

    static func handle(_ activity: NSUserActivity, container: ModelContainer, router: AppRouter) {
        guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return }
        let context = container.mainContext
        if parts[0] == "volume" {
            let volumes = (try? context.fetch(FetchDescriptor<Volume>(predicate: #Predicate { $0.id == id }))) ?? []
            if let v = volumes.first { router.open(v) }
        } else {
            let series = (try? context.fetch(FetchDescriptor<Series>(predicate: #Predicate { $0.id == id }))) ?? []
            if let s = series.first {
                router.tab = .library
                router.libraryPath = NavigationPath()
                router.libraryPath.append(s.id)
            }
        }
    }
}
