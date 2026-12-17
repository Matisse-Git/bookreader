import SwiftData
import SwiftUI
import UIKit

// MARK: - Change match

struct ChangeMatchSheet: View {
    let series: Series
    @Environment(MetadataService.self) private var metadata
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    enum FormatFilter: String, CaseIterable, Identifiable {
        case all, manga, novel, oneShot
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: "All"
            case .manga: "Manga"
            case .novel: "Novel"
            case .oneShot: "One-shot"
            }
        }
        var formats: [String]? {
            switch self {
            case .all: nil
            case .manga: ["MANGA"]
            case .novel: ["NOVEL"]
            case .oneShot: ["ONE_SHOT"]
            }
        }
    }

    @State private var query = ""
    @State private var format: FormatFilter = .all
    @State private var results: [AniListMedia] = []
    @State private var selected: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var applying = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Change match")
                        Text(series.title(settings.titleLanguage)).font(.title3.weight(.bold))
                        Text(fileSummary).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
                }
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(FormatFilter.allCases) { f in
                                Chip(title: f.label, isOn: format == f) { format = f }
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                Section("AniList results") {
                    if loading {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if let error {
                        Text(error).foregroundStyle(.secondary)
                    } else if results.isEmpty {
                        Text("No results. Try another spelling, or paste an AniList link.").foregroundStyle(.secondary)
                    }
                    ForEach(results) { media in
                        Button {
                            selected = media.id
                        } label: {
                            MediaRow(media: media, isCurrent: media.id == series.anilistID, isSelected: selected == media.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    Button("Paste an AniList Link Instead") { pasteLink() }
                        .fontWeight(.semibold)
                } footer: {
                    Text("Progress, volume numbers and status stay as they are. Only the title, cover art and details change.")
                }
            }
            .listStyle(.insetGrouped)
            .disabled(applying)
            .overlay {
                if applying { applyingIndicator }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search AniList or paste a link")
            .onSubmit(of: .search) { Task { await search() } }
            .task(id: format) { await search() }
            .navigationTitle("Change Match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                // Always a title and a symbol, so it stays in the bar column on the Duo while matching;
                // progress shows over the list instead.
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await apply() }
                    } label: {
                        Label("Use this match", systemImage: "checkmark")
                    }
                    .disabled(selected == nil || selected == series.anilistID || applying)
                }
            }
        }
        .onAppear {
            if query.isEmpty { query = series.anilistID == nil ? series.fileTitle : series.title(.romaji) }
        }
    }

    private var applyingIndicator: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Matching…").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func pasteLink() {
        let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard text.contains("anilist.co") else {
            error = "Copy a link from anilist.co first, then paste it here."
            results = []
            return
        }
        query = text
        Task { await search() }
    }

    private var fileSummary: String {
        let n = series.volumes.count
        var s = "\(n) file\(n == 1 ? "" : "s")"
        if series.matchState == .matched, series.format == "NOVEL" { s += " · matched to the light novel" }
        else if series.matchState != .matched { s += " · not matched yet" }
        return s
    }

    private func search() async {
        let text = query.isEmpty ? series.fileTitle : query
        loading = true
        error = nil
        do {
            results = try await metadata.search(text, for: series, formats: format.formats)
            if selected == nil { selected = series.anilistID ?? results.first?.id }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "AniList can’t be reached"
        }
        loading = false
    }

    private func apply() async {
        guard let id = selected, let media = results.first(where: { $0.id == id }) else { return }
        applying = true
        await metadata.apply(media, to: series, confidence: media.confidence)
        applying = false
        dismiss()
    }
}

/// An AniList result: cover, titles, "Manga · 2019 · Finished", confidence.
struct MediaRow: View {
    let media: AniListMedia
    var isCurrent = false
    var isSelected = false

    var body: some View {
        HStack(spacing: 12) {
            CoverView(urls: media.coverURL.map { [$0] } ?? [], title: media.displayTitle, width: 44, cornerRadius: 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(media.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if isCurrent {
                        Text("CURRENT").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Theme.fill, in: Capsule())
                    }
                }
                Text([media.title.romaji == media.displayTitle ? nil : media.title.romaji, media.formatLabel, media.startDate?.year.map(String.init)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text([media.statusLabel, media.authors.first].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let c = media.confidence {
                Text("\(Int((c * 100).rounded()))%")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(c >= 0.85 ? Theme.success : (c >= 0.6 ? Theme.warning : .secondary))
            }
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary.opacity(0.5))
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Edit series

struct EditSeriesSheet: View {
    let series: Series
    @Environment(AppSettings.self) private var settings
    @Environment(HomeServerService.self) private var home
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Series.fileTitle) private var allSeries: [Series]

    @State private var numbers: [UUID: Double?] = [:]
    @State private var kinds: [UUID: VolumeKind] = [:]
    @State private var selectedForMove: Set<UUID> = []
    @State private var merging = false
    @State private var moving = false
    @State private var newSeriesName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Edit series")
                        Text(series.title(settings.titleLanguage)).font(.title3.weight(.bold))
                        Text("\(series.volumes.count) files").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(series.sortedVolumes) { v in
                        VolumeEditRow(
                            volume: v,
                            number: Binding(get: { numbers[v.id] ?? v.number }, set: { numbers[v.id] = $0 }),
                            kind: Binding(get: { kinds[v.id] ?? v.kind }, set: { kinds[v.id] = $0 }),
                            selected: Binding(get: { selectedForMove.contains(v.id) },
                                              set: { if $0 { selectedForMove.insert(v.id) } else { selectedForMove.remove(v.id) } })
                        )
                    }
                } header: {
                    Text("Volumes")
                } footer: {
                    Text("Read from the file names. Tap − or + to change a number, or the menu to mark chapters, specials and duplicates.")
                }
                Section {
                    Button("Merge with Another Series…") { merging = true }
                    if !series.isRemote {
                        Button("Move \(selectedForMove.isEmpty ? "Files" : "\(selectedForMove.count) Files") to a New Series…") {
                            newSeriesName = ""
                            moving = true
                        }
                        .disabled(selectedForMove.isEmpty)
                    }
                } header: {
                    Text("Series")
                } footer: {
                    if series.isRemote {
                        Text("Changes are kept on \(home.serverName) for every device. Files on the PC aren’t renamed or moved.")
                    }
                }
            }
            .navigationTitle("Edit Series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: { Label("Save", systemImage: "checkmark") }
                }
            }
            .sheet(isPresented: $merging) {
                MergePicker(series: series, candidates: allSeries.filter { $0.id != series.id && $0.serverID == series.serverID }) { target in
                    save()
                    if series.isRemote {
                        let source = series
                        Task { try? await home.merge(source, into: target) }
                        merging = false
                        dismiss()
                        return
                    }
                    for v in series.volumes { v.series = target }
                    context.delete(series)
                    try? context.save()
                    merging = false
                    dismiss()
                }
                .trailingSheet()
            }
            .alert("New Series", isPresented: $moving) {
                TextField("Series name", text: $newSeriesName)
                Button("Cancel", role: .cancel) {}
                Button("Move") { moveSelected() }
            } message: {
                Text("The selected files become a series of their own and are matched on AniList.")
            }
        }
    }

    private func save() {
        for v in series.volumes {
            if v.isRemote, let n = numbers[v.id], n != v.number {
                Task { try? await home.setNumber(v, n) }
            }
            if let n = numbers[v.id] { v.number = n }
            if let k = kinds[v.id] { v.kind = k }
            if let n = v.number { v.coverURL = series.volumeCovers[Volume.format(n)] }
        }
        try? context.save()
        dismiss()
    }

    private func moveSelected() {
        let name = newSeriesName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let target = Series(fileTitle: name)
        context.insert(target)
        for v in series.volumes where selectedForMove.contains(v.id) { v.series = target }
        try? context.save()
        selectedForMove = []
    }
}

private struct VolumeEditRow: View {
    let volume: Volume
    @Binding var number: Double?
    @Binding var kind: VolumeKind
    @Binding var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button {
                selected.toggle()
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.fileName).font(.subheadline).lineLimit(1).truncationMode(.middle)
                Menu {
                    Picker("Kind", selection: $kind) {
                        Text("Volume").tag(VolumeKind.volume)
                        Text("Chapters, not a volume").tag(VolumeKind.chapters)
                        Text("Special").tag(VolumeKind.special)
                        Text("Duplicate").tag(VolumeKind.duplicate)
                    }
                } label: {
                    Text(kindText).font(.caption).foregroundStyle(kind == .duplicate ? Theme.warning : .secondary)
                }
            }
            Spacer()
            if kind == .volume || kind == .special || kind == .duplicate {
                HStack(spacing: 0) {
                    Button { step(-1) } label: { Image(systemName: "minus").frame(width: 30, height: 30) }
                        .accessibilityLabel("Lower")
                    Text(number.map { "Vol. \(Volume.format($0))" } ?? "—")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .frame(minWidth: 62)
                    Button { step(1) } label: { Image(systemName: "plus").frame(width: 30, height: 30) }
                        .accessibilityLabel("Raise")
                }
                .buttonStyle(.borderless)
                .background(Theme.fill, in: Capsule())
            } else if let r = volume.chapterRange {
                Text("Ch. \(r)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var kindText: String {
        switch kind {
        case .volume: "Volume"
        case .chapters: "Chapters, not a volume"
        case .special: "Special"
        case .duplicate: "Duplicate · same pages"
        }
    }

    private func step(_ d: Double) {
        number = max(0, (number ?? 0) + d)
    }
}

private struct MergePicker: View {
    let series: Series
    let candidates: [Series]
    var onPick: (Series) -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(candidates) { s in
                Button {
                    onPick(s)
                } label: {
                    HStack(spacing: 12) {
                        CoverView(urls: s.coverURLs, title: s.title(settings.titleLanguage), width: 36, cornerRadius: 4)
                        VStack(alignment: .leading) {
                            Text(s.title(settings.titleLanguage)).font(.subheadline.weight(.semibold))
                            Text(s.progressText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Merge Into…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
            }
        }
    }
}

// MARK: - Collections and status

struct CollectionSheet: View {
    let series: Series
    @Environment(AppSettings.self) private var settings
    @Environment(SyncService.self) private var sync
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LibraryCollection.createdAt) private var collections: [LibraryCollection]
    @State private var status: ReadingStatus?
    @State private var member: Set<UUID> = []
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Add to collection")
                        Text(series.title(settings.titleLanguage)).font(.title3.weight(.bold))
                        Text("\(series.readableVolumes.count) volumes").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Status") {
                    ForEach(ReadingStatus.allCases) { s in
                        Button {
                            status = (status == s ? nil : s)
                        } label: {
                            HStack {
                                Text(s.label).foregroundStyle(.primary)
                                Spacer()
                                if status == s { Image(systemName: "checkmark").foregroundStyle(Theme.accent).fontWeight(.semibold) }
                            }
                        }
                    }
                }
                Section {
                    ForEach(collections) { c in
                        Button {
                            if member.contains(c.id) { member.remove(c.id) } else { member.insert(c.id) }
                        } label: {
                            HStack {
                                Text(c.name).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: member.contains(c.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(member.contains(c.id) ? Theme.accent : Color.secondary.opacity(0.5))
                            }
                        }
                    }
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        Label("New Collection…", systemImage: "plus")
                    }
                } header: {
                    Text("Collections")
                } footer: {
                    Text("Statuses use AniList’s names, so they map one to one once you connect an account.")
                }
            }
            .navigationTitle("Collection & Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
            .alert("New Collection", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    let c = LibraryCollection(name: name)
                    context.insert(c)
                    try? context.save()
                    member.insert(c.id)
                }
            }
        }
        .onAppear {
            status = series.readingStatus
            member = Set(series.collections.map(\.id))
        }
    }

    private func save() {
        for c in collections {
            let isIn = c.series.contains { $0.id == series.id }
            if member.contains(c.id) && !isIn { c.series.append(series) }
            if !member.contains(c.id) && isIn { c.series.removeAll { $0.id == series.id } }
        }
        if status != series.readingStatus {
            LibraryActions.setStatus(status, for: series, context: context, sync: sync)
        }
        try? context.save()
        dismiss()
    }
}

// MARK: - Import progress

struct ImportSheet: View {
    @Environment(ImportManager.self) private var importer
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Importing").font(.title2.weight(.bold))
                            Spacer()
                            Text("\(importer.doneCount) of \(importer.jobs.count)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(importer.doneCount), total: Double(max(importer.jobs.count, 1)))
                            .tint(Theme.accent)
                        Text(importer.isWorking ? importer.phase : "Done").font(.caption).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(importer.jobs) { job in
                        JobRow(job: job)
                    }
                } footer: {
                    Text("Closing the sheet keeps importing in the background. New volumes show up in your library as they finish.")
                }
            }
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            // Review is a button in the sheet, as labelled buttons stay out of the bar column on the Duo.
            .safeAreaInset(edge: .bottom) {
                if importer.reviewCount > 0 { reviewButton }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close and keep importing", systemImage: "xmark") }
                }
            }
        }
        .onDisappear { importer.clearFinishedJobs() }
    }

    private var reviewButton: some View {
        let n = importer.reviewCount
        return ProminentButton(title: "Review \(n) File\(n == 1 ? "" : "s")") {
            router.tab = .review
            dismiss()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }
}

private struct JobRow: View {
    let job: ImportManager.Job

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.fileName).font(.subheadline).lineLimit(1).truncationMode(.middle)
                Text(job.detail.isEmpty ? job.state.label : job.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(job.state.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
    }

    @ViewBuilder private var icon: some View {
        switch job.state {
        case .matched: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .review: Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.warning)
        case .skipped, .failed: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        case .queued: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        default: ProgressView().controlSize(.small)
        }
    }

    private var color: Color {
        switch job.state {
        case .matched: Theme.success
        case .review: Theme.warning
        default: .secondary
        }
    }
}
