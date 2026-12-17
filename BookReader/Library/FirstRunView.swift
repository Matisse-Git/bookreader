import SwiftUI

/// Empty library: how to add manga.
///
/// One column on iPhone and the Duo's outer screen (with an "Unfold to drag files in" row on the Duo).
/// On the open inner screen in landscape: the promise and Import on the leading side, the other ways in
/// with a drop zone on the trailing side.
struct FirstRunView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ImportManager.self) private var importer
    @Environment(AppSettings.self) private var settings
    @Environment(FoldState.self) private var fold
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pickingFolder = false

    /// The Duo folded: dragging files in needs the inner screen.
    private var showsUnfoldRow: Bool { fold.hasHinge && (fold.isClosed || sizeClass == .compact) }
    /// Room for Split View with Files in one column (inner screen in portrait, iPad in portrait).
    private var showsDropZoneInColumn: Bool { !showsUnfoldRow && (fold.hasHinge || sizeClass == .regular) }

    var body: some View {
        FoldReader { isSplit in
            if isSplit {
                splitLayout
            } else {
                singleColumn
            }
        }
        .background(Theme.groupedBackground)
        .importsDroppedFiles(importer)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { importer.setWatchedFolder(url) }
        }
    }

    // MARK: - One column

    private var singleColumn: some View {
        ScrollView {
            VStack(spacing: 22) {
                hero
                    .padding(.top, 28)
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Other ways to add").padding(.leading, 16)
                    if showsDropZoneInColumn {
                        FileDropZone()
                    }
                    waysCard(includeUnfold: showsUnfoldRow)
                }
                privacyNote
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
    }

    // MARK: - Two panes at the fold

    private var splitLayout: some View {
        FoldSplit {
            GeometryReader { proxy in
                ScrollView {
                    hero
                        .padding(.leading, 30)
                        .padding(.trailing, 22)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        } trailing: {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow(text: "Other ways to add").padding(.leading, 4)
                    FileDropZone()
                    waysCard(includeUnfold: false)
                    privacyNote
                        .padding(.top, 4)
                }
                .padding(.trailing, 12)
                .padding(.top, 24)
                .padding(.bottom, 24)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    // MARK: - Pieces

    /// Illustration, "Start your shelf", the copy, Import from Files… and the formats.
    private var hero: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(Theme.accent)
                    .padding(.bottom, 6)
                    .accessibilityHidden(true)
                Text("Start your shelf").font(.title.weight(.bold))
                Text("Add manga from Files. Titles and details come from AniList, volume covers from MangaDex.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 8) {
                ProminentButton(title: "Import from Files…", systemImage: "folder") {
                    router.importToServer = false
                    router.showImporter = true
                }
                Text("CBZ · ZIP · PDF · EPUB (fixed layout) · image folders")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func waysCard(includeUnfold: Bool) -> some View {
        VStack(spacing: 0) {
            WayRow(icon: "server.rack", color: Theme.accent, title: "Stream from Your PC",
                   detail: "Pair with BookReader Server to read your whole collection without copying it") {
                router.showConnectServer = true
            }
            Divider().padding(.leading, 58)
            WayRow(icon: "icloud", color: .blue, title: settings.watchedFolderName.map { "Watching \($0)" } ?? "Watch a Folder",
                   detail: "New files in iCloud Drive or another folder appear on their own") {
                pickingFolder = true
            }
            Divider().padding(.leading, 58)
            WayRow(icon: "square.and.arrow.up", color: .green, title: "Share from any app",
                   detail: "Choose “Open in…” from Safari, Mail or Files", action: nil)
            Divider().padding(.leading, 58)
            WayRow(icon: "cable.connector", color: .gray, title: "Copy from your computer",
                   detail: "Files › On My iPhone › BookReader, or the Apple Devices app on Windows", action: nil)
            if includeUnfold {
                Divider().padding(.leading, 58)
                WayRow(icon: "rectangle.split.2x1", color: .indigo, title: "Unfold to drag files in",
                       detail: "Split View with Files on the inner screen", action: nil)
            }
        }
        .cardBackground()
    }

    private var privacyNote: some View {
        Text("Files stay on your device. Only a series title is sent to AniList and MangaDex.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
    }
}

private struct WayRow: View {
    var icon: String
    var color: Color
    var title: String
    var detail: String
    var action: (() -> Void)?

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if action != nil {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(action != nil)
    }
}
