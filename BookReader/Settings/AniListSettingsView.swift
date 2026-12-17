import AuthenticationServices
import SwiftData
import SwiftUI

struct AniListSettingsView: View {
    @Environment(AniListAccount.self) private var account
    @Environment(SyncService.self) private var sync
    @Environment(AppSettings.self) private var settings
    @Environment(AniListShelf.self) private var shelf
    @Environment(\.webAuthenticationSession) private var webAuth
    @Query(sort: \SyncEvent.date, order: .reverse) private var events: [SyncEvent]
    @State private var confirmDisconnect = false

    var body: some View {
        @Bindable var settings = settings
        @Bindable var sync = sync
        List {
            if account.isConnected {
                Section {
                    HStack(spacing: 14) {
                        avatar
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.viewer?.name ?? "AniList").font(.headline)
                            Text(statusLine).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await sync.syncNow() }
                        } label: {
                            if sync.isSyncing { ProgressView() } else { Text("Sync Now") }
                        }
                        .buttonStyle(.glass)
                    }
                    if let error = sync.lastError ?? account.lastError {
                        Text(error).font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                Section {
                    Toggle("Show Missing AniList Series", isOn: $settings.showMissingAniList)
                    NavigationLink {
                        HiddenFromLibraryView()
                    } label: {
                        LabeledContent("Hidden from Library", value: shelf.hidden.isEmpty ? "None" : "\(shelf.hidden.count)")
                    }
                } header: {
                    Text("Library")
                } footer: {
                    Text("Manga on your AniList list that aren’t in a library show there greyed, so you can see what’s missing.")
                }
                Section("What syncs") {
                    Toggle("Volumes Read", isOn: $settings.syncVolumes)
                    Toggle("Status", isOn: $settings.syncStatus)
                    Toggle("Score", isOn: $settings.syncScore)
                    Toggle("Keep Entries Private", isOn: $settings.privateEntries)
                    Toggle("Always Use the Furthest Progress", isOn: $settings.alwaysUseFurthest)
                }
                if !events.isEmpty {
                    Section("Recent activity") {
                        ForEach(events.prefix(15)) { e in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.seriesTitle).font(.subheadline.weight(.semibold))
                                    Text(e.detail).font(.caption).foregroundStyle(e.isConflict ? Theme.warning : .secondary)
                                }
                                Spacer()
                                if e.isConflict, let c = sync.conflicts.first(where: { $0.seriesID == e.seriesID }) {
                                    Button("Review") { reviewing = c }
                                        .font(.subheadline.weight(.semibold))
                                } else {
                                    Text(e.date.relativeShort).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("Disconnect Account", role: .destructive) { confirmDisconnect = true }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsIconRow(letter: "A", color: Color(red: 0.01, green: 0.66, blue: 0.98),
                                        title: "AniList", detail: "Sync volumes read, status and score")
                        Text("Connecting lets BookReader update your AniList list as you read, and settle differences when AniList is ahead.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    Button("Connect AniList Account") { Task { await signIn() } }
                        .fontWeight(.semibold)
                        .disabled(!account.isConfigured)
                    if !account.isConfigured {
                        Text("This build has no AniList client ID yet, so sign-in is turned off. Matching and covers still work.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = account.lastError {
                        Text(error).font(.caption).foregroundStyle(Theme.warning)
                    }
                }
            }
        }
        .navigationTitle("AniList")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Disconnect AniList?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { account.disconnect() }
        } message: {
            Text("Your AniList list stays as it is. Progress here stops syncing.")
        }
        .sheet(item: $reviewing) { conflict in
            ConflictSheet(conflict: conflict)
                .presentationDetents(conflictDetents)
                .trailingSheet()
        }
        .onChange(of: sync.conflicts) { _, list in
            if reviewing == nil, let first = list.first { reviewing = first }
        }
        .task {
            if account.isConnected && account.viewer == nil { await account.loadViewer() }
        }
    }

    @State private var reviewing: SyncConflict?
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// A full-height card beside the bar column on the Duo's open inner screen; half height first on iPhone.
    private var conflictDetents: Set<PresentationDetent> {
        if sizeClass == .regular { return [.large] }
        return [.medium, .large]
    }

    private var statusLine: String {
        if let d = sync.lastSync { return "Connected · synced \(d.relativeShort.lowercased())" }
        return "Connected"
    }

    private var avatar: some View {
        CachedImage(urls: account.viewer?.avatar?.medium.flatMap(URL.init(string:)).map { [$0] } ?? [], maxPixel: 120) {
            Text(String(account.viewer?.name.prefix(1) ?? "A").uppercased())
                .font(.title3.weight(.bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.01, green: 0.66, blue: 0.98))
        }
        .frame(width: 48, height: 48)
        .clipShape(Circle())
    }

    private func signIn() async {
        guard let url = account.authorizeURL else { return }
        do {
            let callback = try await webAuth.authenticate(using: url, callbackURLScheme: "bookreader")
            account.handleRedirect(callback)
            await sync.syncNow()
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                account.lastError = "AniList sign-in didn’t finish."
            }
        }
    }
}

/// "AniList and this iPhone disagree" with both choices spelled out.
struct ConflictSheet: View {
    let conflict: SyncConflict
    @Environment(SyncService.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var choice = true
    @State private var always = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Sync conflict", color: Theme.warning)
                        Text(conflict.title).font(.title3.weight(.bold))
                        Text("AniList and this iPhone disagree").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    option(true, title: "Use AniList", badge: "FURTHEST",
                           detail: "\(conflict.remoteVolumes) volumes read · marks them as read here",
                           progress: Double(conflict.remoteVolumes) / Double(max(conflict.total ?? conflict.remoteVolumes, 1)))
                        .accessibilityLabel("\(conflict.remoteVolumes) of \(conflict.total ?? conflict.remoteVolumes) volumes read")
                    option(false, title: "Keep This iPhone", badge: nil,
                           detail: "\(conflict.localDetail) · sets AniList back to \(conflict.localRead)",
                           progress: Double(conflict.localRead) / Double(max(conflict.total ?? conflict.remoteVolumes, 1)))
                        .accessibilityLabel("\(conflict.localRead) of \(conflict.total ?? conflict.remoteVolumes) volumes read")
                }
                Section {
                    Toggle(isOn: $always) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Always Use the Furthest Progress")
                            Text("Skip this question next time").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Always Use the Furthest Progress")
                }
            }
            .navigationTitle("Sync Conflict")
            .navigationBarTitleDisplayMode(.inline)
            // The choice is a text button in the sheet; only Close goes to the bar column on the Duo.
            .safeAreaInset(edge: .bottom) {
                ProminentButton(title: choice ? "Use AniList" : "Keep This iPhone") {
                    sync.resolve(conflict, useAniList: choice, always: always)
                    dismiss()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
            }
        }
    }

    private func option(_ value: Bool, title: String, badge: String?, detail: String, progress: Double) -> some View {
        Button {
            choice = value
        } label: {
            HStack(spacing: 12) {
                Image(systemName: choice == value ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(choice == value ? Theme.accent : Color.secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if let badge {
                            Text(badge).font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Theme.fill, in: Capsule()).foregroundStyle(.secondary)
                        }
                    }
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                    ProgressLine(value: progress, height: 4)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
