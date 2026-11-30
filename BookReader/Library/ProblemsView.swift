import SwiftData
import SwiftUI

/// Everything that needs attention: series waiting for AniList and volumes that can't be opened.
struct ProblemsView: View {
    @Query(sort: \Series.fileTitle) private var allSeries: [Series]
    @Environment(MetadataService.self) private var metadata
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router

    private var waiting: [Series] { allSeries.filter { $0.matchState == .pending } }
    private var broken: [Series] { allSeries.filter { s in s.volumes.contains { $0.problem != nil } } }

    var body: some View {
        List {
            if !waiting.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(metadata.isOffline ? "AniList can’t be reached" : "Waiting for a match", systemImage: "wifi.exclamationmark")
                            .font(.headline)
                            .foregroundStyle(Theme.warning)
                        Text("\(waiting.count) new series will be matched when you’re back online. Until then, covers come from each file’s first page.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await metadata.retryPending() } }
                            .fontWeight(.semibold)
                    }
                    .padding(.vertical, 4)
                    ForEach(waiting) { s in
                        Text(s.fileTitle)
                    }
                } header: {
                    Text("\(waiting.count) series waiting for a match")
                }
            }
            ForEach(broken) { s in
                Section(s.title(settings.titleLanguage)) {
                    ForEach(s.sortedVolumes.filter { $0.problem != nil }) { v in
                        HStack {
                            Text(v.label)
                            Spacer()
                            Text(problemText(v)).foregroundStyle(Theme.warning)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { router.show(s) }
                    }
                }
            }
            if waiting.isEmpty && broken.isEmpty {
                ContentUnavailableView("No Problems", systemImage: "checkmark.circle", description: Text("Every file opens and every series is matched or kept."))
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Problems")
    }

    private func problemText(_ v: Volume) -> String {
        switch v.problem {
        case .drm?: "DRM · can’t open"
        case .passwordNeeded?: "Password needed"
        case .missingFile?: "File missing"
        case .unreadablePages?: v.problemDetail ?? "Pages unreadable"
        case nil: ""
        }
    }
}
