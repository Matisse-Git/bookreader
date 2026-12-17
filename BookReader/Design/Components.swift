import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum ImportTypes {
    static let cbz = UTType(importedAs: "io.github.matisse-git.bookreader.cbz", conformingTo: .zip)
    static let all: [UTType] = [cbz, .zip, .pdf, .epub, .folder]
}

/// A book cover at 2:3, with a placeholder made from the title while it loads.
struct CoverView: View {
    var urls: [URL]
    var title: String
    var width: CGFloat? = nil
    var greyed = false
    var blurred = false
    var cornerRadius: CGFloat = 6

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .frame(width: width)
            .overlay {
                CachedImage(urls: urls, maxPixel: (width ?? 160) * 3) {
                    ZStack {
                        LinearGradient(colors: [Theme.placeholderColor(for: title), Theme.placeholderColor(for: title).opacity(0.7)],
                                       startPoint: .top, endPoint: .bottom)
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(8)
                    }
                }
                .saturation(greyed ? 0 : 1)
                .opacity(greyed ? 0.45 : 1)
                .blur(radius: blurred ? 14 : 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(greyed ? 0 : 0.18), radius: 6, y: 3)
    }
}

extension Series {
    /// AniList cover, then the first volume's own cover or first page.
    var coverURLs: [URL] {
        var urls: [URL] = []
        if let s = coverURL, let u = URL(string: s) { urls.append(u) }
        if let first = readableVolumes.first ?? sortedVolumes.first {
            urls += first.coverURLs
        }
        return urls
    }
}

extension Volume {
    var coverURLs: [URL] {
        var urls: [URL] = []
        if let s = coverURL, let u = URL(string: s) { urls.append(u) }
        if let r = remoteID {
            // The first page, sized down on the PC.
            if let u = RemoteCovers.url(for: r, version: remoteVersion) { urls.append(u) }
        } else {
            urls.append(thumbnailURL)
        }
        return urls
    }
}

/// The thin progress line under covers and in cards.
struct ProgressLine: View {
    var value: Double
    var height: CGFloat = 3
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                Capsule().fill(tint).frame(width: max(height, geo.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("\(Int(value * 100)) percent read")
    }
}

/// The accent check shown on finished volumes and series.
struct DoneBadge: View {
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.accent, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .accessibilityLabel("Finished")
    }
}

struct NewBadge: View {
    var body: some View {
        Text("NEW")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Theme.accent, in: Capsule())
    }
}

/// Small grey uppercase heading used above cards ("CONTINUE", "UP NEXT").
struct Eyebrow: View {
    var text: String
    var color: Color = .secondary

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .kerning(0.4)
            .foregroundStyle(color)
    }
}

/// Section title with an optional trailing button ("Collections   See All").
struct SectionTitle<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            trailing()
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String) {
        self.title = title
        self.trailing = { EmptyView() }
    }
}

/// The big title at the top of a pane on the Duo's open inner screen, where the screen's title sits in the
/// content (the bars are in the column) rather than in a navigation bar.
struct PaneTitle: View {
    var title: String
    var font: Font = .largeTitle

    init(_ title: String, font: Font = .largeTitle) {
        self.title = title
        self.font = font
    }

    var body: some View {
        Text(title)
            .font(font.weight(.heavy))
            .kerning(-0.5)
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Filter chip: filled when selected.
struct Chip: View {
    var title: String
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isOn ? .semibold : .medium))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Big prominent capsule button (Resume, Import from Files…).
struct ProminentButton: View {
    var title: String
    var systemImage: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                if let systemImage { Image(systemName: systemImage) }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(height: 46)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.accent)
    }
}

/// Banner after a few files arrive from another app: no import sheet for a handful of files.
struct AddedBanner: View {
    var banner: ImportManager.Banner
    @Environment(ImportManager.self) private var importer
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow(text: "Added to library")
                    Text(banner.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(banner.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("Open") {
                    openVolume()
                    importer.banner = nil
                }
                .buttonStyle(.glass)
            }
            if banner.needsReview > 0 {
                Divider()
                HStack {
                    Text("\(banner.needsReview) more file\(banner.needsReview == 1 ? " needs" : "s need") a match")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Review") {
                        router.tab = .review
                        importer.banner = nil
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture { importer.banner = nil }
        .task(id: banner.id) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if importer.banner?.id == banner.id { importer.banner = nil }
        }
    }

    private func openVolume() {
        guard let id = banner.volumeID else { return }
        let volumes = (try? context.fetch(FetchDescriptor<Volume>(predicate: #Predicate { $0.id == id }))) ?? []
        if let v = volumes.first { router.open(v) }
    }
}

extension Date {
    /// "2 hours ago", "Yesterday", "Nov 24".
    var relativeShort: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) {
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .full
            return f.localizedString(for: self, relativeTo: Date())
        }
        if cal.isDateInYesterday(self) { return "Yesterday" }
        return formatted(.dateTime.month(.abbreviated).day())
    }
}

/// "3 h 12 m", "24 m".
func durationText(_ seconds: Double) -> String {
    let minutes = Int(seconds / 60)
    if minutes >= 60 { return String(format: "%d h %02d m", minutes / 60, minutes % 60) }
    return "\(minutes) m"
}
