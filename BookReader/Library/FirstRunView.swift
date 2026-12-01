import SwiftUI

/// Empty library: how to add manga.
struct FirstRunView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ImportManager.self) private var importer
    @Environment(AppSettings.self) private var settings
    @State private var pickingFolder = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(Theme.accent)
                        .padding(.bottom, 6)
                    Text("Start your shelf").font(.title.weight(.bold))
                    Text("Add manga from Files. Titles and details come from AniList, volume covers from MangaDex.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 28)

                VStack(spacing: 8) {
                    ProminentButton(title: "Import from Files…", systemImage: "folder") { router.showImporter = true }
                    Text("CBZ · ZIP · PDF · EPUB (fixed layout) · image folders")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Other ways to add").padding(.leading, 16)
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
                    }
                    .cardBackground()
                }

                Text("Files stay on your device. Only a series title is sent to AniList and MangaDex.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(Theme.groupedBackground)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { importer.setWatchedFolder(url) }
        }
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
