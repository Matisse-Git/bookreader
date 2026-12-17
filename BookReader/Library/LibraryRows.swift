import SwiftUI

/// A row of the Continue list in the leading pane on the open inner screen: cover, title,
/// "Vol. 5 · p. 112 of 192", progress, and a play button. Tapping it opens the reader.
struct ContinueListRow: View {
    let series: Series
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.dynamicTypeSize) private var typeSize

    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let volume = series.continueVolume
        Button {
            if let volume { router.open(volume) }
        } label: {
            HStack(spacing: 13) {
                CoverView(urls: volume?.coverURLs ?? series.coverURLs, title: series.title(settings.titleLanguage),
                          width: large ? 64 : 50, cornerRadius: 4)
                details(volume)
                if !large {
                    resumeMark
                }
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardBackground(cornerRadius: 18)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the reader")
        .accessibilityIdentifier("continue.\(series.fileTitle)")
    }

    private func details(_ volume: Volume?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(series.title(settings.titleLanguage))
                .font(.subheadline.weight(.semibold))
                .lineLimit(large ? 3 : 1)
            if let volume {
                Text(whereText(volume))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(large ? 3 : 1)
                HStack(spacing: 8) {
                    ProgressLine(value: volume.progress, height: 4)
                    if !large {
                        Text("\(Int(volume.progress * 100))%")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func whereText(_ volume: Volume) -> String {
        var text = "\(volume.label) · \(volume.pageText)"
        if let device = volume.progressDevice {
            text += " · from \(device)"
        } else if volume.isRemote && volume.isDownloaded {
            text += " · downloaded"
        }
        return text
    }

    /// A play disc for this device's books; a Resume capsule for the Home Server's.
    @ViewBuilder
    private var resumeMark: some View {
        if series.isRemote {
            Label("Resume", systemImage: "play.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Theme.accent.opacity(0.1), in: Capsule())
        } else {
            Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 34, height: 34)
                .background(Theme.accent.opacity(0.1), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

/// "2 files need a match": goes to Needs Review.
struct NeedsMatchLink: View {
    var count: Int
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button {
            router.tab = .review
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle")
                    .font(.body.weight(.medium))
                Text("\(count) file\(count == 1 ? " needs" : "s need") a match")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Watching iCloud Drive › Manga", at the foot of the leading pane.
struct WatchingFolderFooter: View {
    var name: String

    var body: some View {
        Label("Watching \(name)", systemImage: "icloud")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// A series as a list row, for accessibility text sizes where the cover grid becomes a list.
struct LibraryListRow: View {
    let series: Series
    @Environment(AppSettings.self) private var settings
    @Environment(AppLock.self) private var lock

    private var hidden: Bool { series.isAdultContent && settings.adultMode == .blur && !lock.adultUnlocked }

    var body: some View {
        NavigationLink(value: series.id) {
            HStack(spacing: 14) {
                CoverView(urls: series.coverURLs, title: series.title(settings.titleLanguage), width: 56, blurred: hidden, cornerRadius: 3)
                    .overlay(alignment: .topTrailing) {
                        if series.isFinishedReading {
                            DoneBadge().offset(x: 6, y: -6)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(hidden ? "Hidden title" : series.title(settings.titleLanguage))
                        .font(.headline)
                    Text(hidden ? "Face ID to show" : series.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !series.isFinishedReading && series.progress > 0 {
                        ProgressLine(value: series.progress, height: 5)
                            .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded {
            if hidden && settings.adultRequiresFaceID { Task { await lock.unlockAdult() } }
        })
        .accessibilityElement(children: .combine)
    }
}

/// An AniList series that isn't in this library, as a list row (greyed cover).
struct MissingListRow: View {
    let entry: ShelfEntry
    var server: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(AppLock.self) private var lock

    private var blurred: Bool { entry.isAdult && settings.adultMode == .blur && !lock.adultUnlocked }

    var body: some View {
        NavigationLink(value: MissingSeriesRoute(mediaID: entry.id, server: server)) {
            HStack(spacing: 14) {
                CoverView(urls: entry.media.coverURL.map { [$0] } ?? [], title: entry.title(settings.titleLanguage),
                          width: 56, greyed: true, blurred: blurred, cornerRadius: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(blurred ? "Hidden title" : entry.title(settings.titleLanguage))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text(blurred ? "Face ID to show" : entry.listLabel)
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded {
            if blurred && settings.adultRequiresFaceID { Task { await lock.unlockAdult() } }
        })
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title(settings.titleLanguage)), not in library, \(entry.listLabel)")
    }
}

extension Series {
    /// At least one volume is saved on this device (a Home Server series read without the server).
    var hasDownloads: Bool { readableVolumes.contains { $0.isDownloaded } }

    /// An unread volume arrived in the last three days: on the Home Server, or added to a series
    /// that was already in this library (not the first import of the series itself).
    var hasNewVolume: Bool {
        guard !isFinishedReading else { return false }
        let since = Date().addingTimeInterval(-3 * 24 * 3600)
        return readableVolumes.contains { v in
            v.isUnread && v.addedAt > since && (isRemote || v.addedAt.timeIntervalSince(addedAt) > 60)
        }
    }
}
