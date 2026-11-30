import AppIntents
import SwiftData

@MainActor
enum IntentData {
    static func container() -> ModelContainer? {
        if let env = ContinueReadingIntent.environment { return env.container }
        return try? ModelContainer(for: Schema(AppSchema.models))
    }

    static func lastVolume(_ context: ModelContext) -> Volume? {
        ((try? context.fetch(FetchDescriptor<Volume>())) ?? [])
            .filter { $0.lastReadAt != nil && !$0.isFinished && $0.problem == nil }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }
}

/// "Continue Reading": opens the last volume at its page.
struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Opens the volume you read last, at the page you stopped.")
    static let openAppWhenRun = true

    @MainActor static var environment: AppEnvironment?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let env = Self.environment else {
            return .result(dialog: "Open BookReader once, then try again.")
        }
        guard let v = IntentData.lastVolume(env.container.mainContext) else {
            return .result(dialog: "You’re not reading anything yet.")
        }
        env.router.open(v)
        let title = v.series?.title(env.settings.titleLanguage) ?? v.fileName
        return .result(dialog: "Opening \(title), \(v.label), page \(v.currentPage + 1).")
    }
}

/// "What's Up Next": reads out the next volume of each series in progress.
struct WhatsUpNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What’s Up Next"
    static let description = IntentDescription("Tells you the next volume of each series you’re reading.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let container = IntentData.container() else { return .result(dialog: "Your library isn’t available right now.") }
        let series = ((try? container.mainContext.fetch(FetchDescriptor<Series>())) ?? [])
            .filter { $0.readingStatus == .reading }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        let language = ContinueReadingIntent.environment?.settings.titleLanguage ?? .english
        let next = series.prefix(3).compactMap { s -> String? in
            guard let v = s.readableVolumes.first(where: { !$0.isFinished }) else { return nil }
            return "\(s.title(language)) \(v.label)"
        }
        if next.isEmpty { return .result(dialog: "Nothing’s up next. Add a series to Reading.") }
        return .result(dialog: "Next up: \(next.joined(separator: ", ")).")
    }
}

struct BookReaderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueReadingIntent(),
                    phrases: ["Continue reading in \(.applicationName)", "Resume my manga in \(.applicationName)"],
                    shortTitle: "Continue Reading", systemImageName: "book")
        AppShortcut(intent: WhatsUpNextIntent(),
                    phrases: ["What’s up next in \(.applicationName)"],
                    shortTitle: "What’s Up Next", systemImageName: "books.vertical")
    }
}
