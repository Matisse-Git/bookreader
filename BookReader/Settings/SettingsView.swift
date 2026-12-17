import SwiftData
import SwiftUI

/// Settings. On iPhone and the Duo's outer screen it's one list with pages pushed from it. On the Duo's open
/// inner screen (and a landscape iPad) the pages are listed in the leading half and the chosen one shows in
/// the trailing half, as in a split view; pages further down (Downloads, OPDS Catalogues) are still pushed.
struct SettingsView: View {
    @Environment(ImportManager.self) private var importer
    @State private var pickingFolder = false
    @State private var page: SettingsPage = .homeServer

    var body: some View {
        FoldSplit(minimumPaneWidth: 320) {
            SettingsPageList(selection: $page)
                // Each half draws its own heading, so the bar's title doesn't name the wrong half.
                // Only the title goes; the bar column itself stays, as in Reading Now and Stats.
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
        } trailing: {
            SettingsPageDetail(page: page, pickingFolder: $pickingFolder)
        } single: {
            SettingsList(pickingFolder: $pickingFolder)
        }
        .navigationTitle("Settings")
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { importer.setWatchedFolder(url) }
        }
    }
}

/// The pages listed in the leading half on the open inner screen.
private enum SettingsPage: String, CaseIterable, Identifiable {
    case homeServer, aniList, library, reader, storage, privacy, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .homeServer: "Home Server"
        case .aniList: "AniList"
        case .library: "Library"
        case .reader: "Reader"
        case .storage: "Storage"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .homeServer: "server.rack"
        case .aniList: "person.crop.circle"
        case .library: "folder"
        case .reader: "book"
        case .storage: "internaldrive"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .homeServer: Color(red: 0.35, green: 0.34, blue: 0.84)
        case .aniList: Color(red: 0.01, green: 0.66, blue: 0.98)
        case .library: .orange
        case .reader: Theme.accent
        case .storage: .gray
        case .privacy: .blue
        case .about: .gray
        }
    }
}

// MARK: - One list (iPhone, outer screen, inner portrait)

private struct SettingsList: View {
    @Binding var pickingFolder: Bool

    var body: some View {
        List {
            Section {
                NavigationLink {
                    HomeServerSettingsView()
                } label: {
                    HomeServerSettingsRow()
                }
            }
            LibrarySettingsSection(pickingFolder: $pickingFolder)
            MetadataSettingsSection(showsAniList: true)
            ReaderDefaultsSection()
            Section {
                NavigationLink("Storage") { StorageView() }
                NavigationLink("Privacy") { PrivacyView() }
            }
            AboutSettingsSection()
        }
    }
}

private struct HomeServerSettingsRow: View {
    @Environment(HomeServerService.self) private var home

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(home.isPaired ? home.serverName : "Home Server")
                Text(home.settingsDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension HomeServerService {
    fileprivate var settingsDetail: String {
        guard isPaired else { return "Stream your collection from a PC" }
        switch connection {
        case .online(let ts): return ts ? "Connected through Tailscale" : "Connected"
        case .connecting: return "Connecting…"
        case .offline: return "Can’t be reached"
        case .none: return "Not connected"
        }
    }
}

private struct LibrarySettingsSection: View {
    @Binding var pickingFolder: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section("Library") {
            Picker("Title Language", selection: $settings.titleLanguage) {
                ForEach(TitleLanguage.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Romaji Subtitle", isOn: $settings.showRomajiSubtitle)
            Button {
                pickingFolder = true
            } label: {
                LabeledContent("Watched Folder", value: settings.watchedFolderName ?? "None")
            }
            .foregroundStyle(.primary)
            .contextMenu {
                if settings.watchedFolderBookmark != nil {
                    Button("Stop Watching", role: .destructive) {
                        settings.watchedFolderBookmark = nil
                        settings.watchedFolderName = nil
                    }
                }
            }
            VStack(alignment: .leading) {
                LabeledContent("Auto-match Above", value: "\(Int(settings.autoMatchThreshold * 100))%")
                Slider(value: $settings.autoMatchThreshold, in: 0.6...0.98, step: 0.01)
            }
        }
    }
}

private struct MetadataSettingsSection: View {
    /// The AniList row; left out on the open inner screen, where AniList has a page of its own.
    var showsAniList: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(MetadataService.self) private var metadata
    @Environment(AniListAccount.self) private var account
    @Environment(HomeServerService.self) private var home

    var body: some View {
        @Bindable var settings = settings
        Section {
            if showsAniList {
                NavigationLink {
                    AniListSettingsView()
                } label: {
                    SettingsIconRow(letter: "A", color: Color(red: 0.01, green: 0.66, blue: 0.98),
                                    title: account.isConnected ? (account.viewer?.name ?? "AniList Account") : "Connect AniList Account",
                                    detail: account.isConnected ? "Syncing reading progress" : "Sync volumes read, status and score")
                }
            }
            Toggle(isOn: $settings.mangaDexCovers) {
                SettingsIconRow(letter: "M", color: Color(red: 1, green: 0.4, blue: 0.25),
                                title: "Volume Covers from MangaDex", detail: "Covers and volumes out so far")
            }
            .accessibilityLabel("Volume covers from MangaDex")
            refreshButton
        } header: {
            Text("Metadata")
        } footer: {
            Text(footer)
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await metadata.refreshAll() }
        } label: {
            HStack {
                Text("Refresh All Metadata")
                Spacer()
                if metadata.isRefreshing { ProgressView() } else {
                    Text(settings.metadataUpdatedAt.map { "Updated \($0.relativeShort.lowercased())" } ?? "").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var footer: String {
        if home.isPaired {
            return "Only series titles are sent to AniList and MangaDex. Your Home Server matches its own series and keeps your AniList list up to date."
        }
        return "Only series titles are sent to AniList and MangaDex. Your files never leave this \(home.deviceKind)."
    }
}

private struct ReaderDefaultsSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section("Reader defaults") {
            Picker("Reading Direction", selection: $settings.readingDirection) {
                ForEach(ReadingDirection.allCases) { Text($0.label).tag($0) }
            }
            Picker("Page Turn", selection: $settings.pageTurn) {
                ForEach(PageTurnStyle.allCases) { Text($0.label).tag($0) }
            }
            HStack {
                Text("Background")
                Spacer()
                BackgroundSwatches(selection: $settings.readerBackground)
            }
            Toggle("Keep Screen Awake", isOn: $settings.keepScreenAwake)
            Toggle("Look Up Text on Pages", isOn: $settings.liveTextLookUp)
        }
    }
}

private struct AboutSettingsSection: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        Section {
            LabeledContent("Version", value: version)
        } footer: {
            Text("Metadata from AniList and MangaDex.")
        }
    }
}

// MARK: - Two halves (the Duo's open inner screen, landscape iPad)

/// The leading half: every page, the chosen one highlighted.
private struct SettingsPageList: View {
    @Binding var selection: SettingsPage

    var body: some View {
        List {
            Section {
                SettingsHeading(title: "Settings")
            }
            Section {
                row(.homeServer)
            }
            Section {
                row(.aniList)
                row(.library)
                row(.reader)
            }
            Section {
                row(.storage)
                row(.privacy)
                row(.about)
            }
        }
        .background(Theme.groupedBackground)
    }

    private func row(_ page: SettingsPage) -> some View {
        SettingsPageRow(page: page, isSelected: selection == page) {
            selection = page
        }
        .listRowBackground(selection == page ? Theme.accent : Theme.card)
    }
}

private struct SettingsHeading: View {
    var title: String

    var body: some View {
        PaneTitle(title)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4))
    }
}

private struct SettingsPageRow: View {
    let page: SettingsPage
    var isSelected: Bool
    var action: () -> Void
    @Environment(HomeServerService.self) private var home
    @Environment(AniListAccount.self) private var account

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon
                Text(page.title)
                    .fontWeight(isSelected ? Font.Weight.semibold : Font.Weight.regular)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var icon: some View {
        Image(systemName: page.symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(page.color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var value: String? {
        switch page {
        case .homeServer:
            return home.isPaired ? home.serverName : "Not set up"
        case .aniList:
            guard account.isConnected else { return "Not connected" }
            return account.viewer?.name ?? "Connected"
        case .about:
            return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        default:
            return nil
        }
    }
}

/// The trailing half: the chosen page under its own heading.
private struct SettingsPageDetail: View {
    let page: SettingsPage
    @Binding var pickingFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(page.title)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 2)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.groupedBackground)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .homeServer: HomeServerSettingsView()
        case .aniList: AniListSettingsView()
        case .library: LibrarySettingsPage(pickingFolder: $pickingFolder)
        case .reader: ReaderSettingsPage()
        case .storage: StorageView()
        case .privacy: PrivacyView()
        case .about: AboutSettingsPage()
        }
    }
}

private struct LibrarySettingsPage: View {
    @Binding var pickingFolder: Bool

    var body: some View {
        List {
            LibrarySettingsSection(pickingFolder: $pickingFolder)
            MetadataSettingsSection(showsAniList: false)
        }
    }
}

private struct ReaderSettingsPage: View {
    var body: some View {
        List {
            ReaderDefaultsSection()
        }
    }
}

private struct AboutSettingsPage: View {
    var body: some View {
        List {
            AboutSettingsSection()
        }
    }
}

struct SettingsIconRow: View {
    var letter: String
    var color: Color
    var title: String
    var detail: String

    var body: some View {
        HStack(spacing: 12) {
            Text(letter)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Black, Charcoal, Paper, Sepia.
struct BackgroundSwatches: View {
    @Binding var selection: ReaderBackground

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ReaderBackground.allCases) { bg in
                Button {
                    selection = bg
                } label: {
                    Circle()
                        .fill(Theme.readerBackground(bg))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                        .overlay(Circle().strokeBorder(Theme.accent, lineWidth: selection == bg ? 2.5 : 0).padding(-4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(bg.label)
                .accessibilityAddTraits(selection == bg ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reader background")
    }
}

// MARK: - Storage

struct StorageView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ImportManager.self) private var importer
    @Environment(HomeServerService.self) private var home
    @Query private var everySeries: [Series]
    @State private var volumesSize: Int64 = 0
    @State private var streamSize: Int64 = 0
    @State private var offlineSize: Int64 = 0

    private var allSeries: [Series] { everySeries.filter { !$0.isRemote } }
    @State private var coversSize: Int64 = 0
    @State private var cacheSize: Int64 = 0
    @State private var freeSpace: Int64 = 0
    @State private var sizes: [UUID: Int64] = [:]

    private var total: Int64 { volumesSize + coversSize + cacheSize + streamSize + offlineSize }

    var body: some View {
        @Bindable var settings = settings
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(bytes(total)).font(.largeTitle.weight(.bold))
                    Text("on this iPhone · \(bytes(freeSpace)) free").font(.subheadline).foregroundStyle(.secondary)
                    GeometryReader { geo in
                        let t = max(Double(total), 1)
                        HStack(spacing: 2) {
                            Rectangle().fill(Theme.accent).frame(width: geo.size.width * Double(volumesSize) / t)
                            Rectangle().fill(Color.orange).frame(width: geo.size.width * Double(coversSize) / t)
                            Rectangle().fill(Color.gray).frame(width: max(2, geo.size.width * Double(cacheSize) / t))
                            if streamSize + offlineSize > 0 {
                                Rectangle().fill(Color.teal).frame(width: geo.size.width * Double(streamSize + offlineSize) / t)
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 10)
                    .accessibilityLabel("Storage: \(bytes(volumesSize)) volumes, \(bytes(coversSize)) covers, \(bytes(cacheSize)) cache")
                    VStack(alignment: .leading, spacing: 4) {
                        if home.isPaired {
                            legend(.teal, "From \(home.serverName) · \(bytes(streamSize + offlineSize))")
                        }
                        legend(Theme.accent, "Volumes · \(bytes(volumesSize))")
                        legend(.orange, "Covers & thumbnails · \(bytes(coversSize))")
                        legend(.gray, "Cache · \(bytes(cacheSize))")
                    }
                }
                .padding(.vertical, 6)
                Button("Clear Cache") {
                    try? FileManager.default.removeItem(at: AppPaths.remoteImages)
                    URLCache.shared.removeAllCachedResponses()
                    Task { await ImageStore.shared.clearMemory(); measure() }
                }
            }
            if home.isPaired {
                Section {
                    Picker("Keep Streamed Pages", selection: $settings.streamCacheMB) {
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1024)
                        Text("2 GB").tag(2048)
                        Text("5 GB").tag(5120)
                    }
                    LabeledContent("Streamed Pages", value: bytes(streamSize))
                    NavigationLink {
                        DownloadsView()
                    } label: {
                        LabeledContent("Downloaded for Offline", value: bytes(offlineSize))
                    }
                    Button("Clear Streamed Pages") {
                        PageStore.removeAll()
                        measure()
                    }
                } header: {
                    Text(home.serverName)
                } footer: {
                    Text("Pages you’ve read are kept so they open instantly and work offline for a while. The oldest go first when the limit is reached.")
                }
                .onChange(of: settings.streamCacheMB) { _, mb in
                    PageStore.trim(limit: Int64(mb) << 20)
                    measure()
                }
            }
            Section {
                Toggle(isOn: $settings.removeFinishedAfter30Days) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove Finished Volumes")
                        Text("After 30 days. Progress and the series stay.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Remove Finished Volumes")
            } header: {
                Text("Automatic")
            }
            Section("By series") {
                ForEach(allSeries.filter { (sizes[$0.id] ?? 0) > 0 }.sorted { (sizes[$0.id] ?? 0) > (sizes[$1.id] ?? 0) }) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title(settings.titleLanguage)).font(.subheadline.weight(.semibold))
                            Text("\(s.volumes.count) volume\(s.volumes.count == 1 ? "" : "s") · \(s.isFinishedReading ? "all read" : "reading")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(bytes(sizes[s.id] ?? 0)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        Menu {
                            Button("Remove Finished Volumes", role: .destructive) {
                                importer.removeFiles(of: s, onlyFinished: true)
                                measure()
                            }
                            Button("Remove All Volumes", role: .destructive) {
                                importer.removeFiles(of: s, onlyFinished: false)
                                measure()
                            }
                        } label: {
                            Text("Remove").font(.subheadline.weight(.semibold))
                        }
                    }
                }
            }
        }
        .navigationTitle("Storage")
        .task { measure() }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func measure() {
        var bySeries: [UUID: Int64] = [:]
        var volumes: Int64 = 0
        for s in allSeries {
            let size = s.volumes.reduce(Int64(0)) { $0 + $1.fileSize }
            bySeries[s.id] = size
            volumes += size
        }
        sizes = bySeries
        volumesSize = volumes
        coversSize = AppPaths.thumbnails.allocatedSize
        cacheSize = AppPaths.remoteImages.allocatedSize
        streamSize = PageStore.cacheSize
        offlineSize = PageStore.offlineSize
        let values = try? AppPaths.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeSpace = values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

// MARK: - Privacy

struct PrivacyView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppLock.self) private var lock

    var body: some View {
        @Bindable var settings = settings
        List {
            Section {
                Picker("18+ Series", selection: $settings.adultMode) {
                    ForEach(AdultContentMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Toggle("Require Face ID to Open", isOn: $settings.adultRequiresFaceID)
                Toggle("Hide from Spotlight", isOn: $settings.hideAdultFromSpotlight)
            } header: {
                Text("18+ series")
            } footer: {
                Text("AniList marks some series as 18+. Mark any other series from its long-press menu.")
            }
            Section("Whole app") {
                Toggle("Require Face ID to Open the App", isOn: Binding(
                    get: { settings.appRequiresFaceID },
                    set: { newValue in
                        Task {
                            if await lock.authenticate(newValue ? "Turn on Face ID for BookReader" : "Turn off Face ID for BookReader") {
                                settings.appRequiresFaceID = newValue
                            }
                        }
                    }
                ))
            }
        }
        .navigationTitle("Privacy")
    }
}
