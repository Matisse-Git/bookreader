import SwiftUI

/// The half of the iPhone Duo's inner screen that lies flat when it's half folded on a table:
/// where you are, nearby pages, the scrubber, big Next and Previous buttons, and the reader's tools.
/// The page itself stands on the other half.
struct TabletopControls: View {
    @Bindable var model: ReaderModel
    @State private var scrubValue: Double?

    var body: some View {
        VStack(spacing: 0) {
            header
            filmstrip
                .padding(.top, 18)
            scrubberRow
                .padding(.top, 18)
            turnButtons
                .padding(.top, 20)
            Text(hint)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 8)
            Spacer(minLength: 12)
            tools
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(red: 0.067, green: 0.067, blue: 0.075).ignoresSafeArea(edges: .bottom)
        }
        .foregroundStyle(.white)
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.title) · \(model.volume.label)")
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                if let chapter = model.chapterTitle {
                    Text(chapter)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            Text(whereLabel)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// "112 / 192 · 28 min left"
    private var whereLabel: String {
        let page = "\(shownPage + 1) / \(model.pageCount)"
        guard let minutes = model.minutesLeft else { return page }
        return "\(page) · \(minutes) min left"
    }

    /// Nine nearby pages laid out like the book: right to left, earlier pages sit on the right.
    private var filmstrip: some View {
        HStack(spacing: 8) {
            ForEach(nearbyPages, id: \.self) { page in
                filmstripThumb(page)
            }
        }
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nearby pages")
    }

    private var nearbyPages: [Int] {
        guard model.pageCount > 0 else { return [] }
        let count = min(9, model.pageCount)
        let start = min(max(0, model.currentPage - 4), model.pageCount - count)
        return Array(start..<(start + count))
    }

    private func filmstripThumb(_ page: Int) -> some View {
        let isCurrent = page == model.currentPage
        return Button {
            model.jump(toPage: page)
        } label: {
            VStack(spacing: 6) {
                PageThumb(loader: model.loader, page: page)
                    .frame(width: 48, height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.readerAccent, lineWidth: isCurrent ? 2.5 : 0))
                Text("\(page + 1)")
                    .font(.system(size: 11, weight: isCurrent ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? Theme.readerAccent : .secondary)
            }
            .opacity(isCurrent ? 1 : 0.75)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(page + 1)\(isCurrent ? ", current page" : "")")
    }

    private var scrubberRow: some View {
        HStack(spacing: 14) {
            Text(model.isRTL ? "\(model.pageCount)" : "1")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
            Scrubber(value: Binding(
                get: { scrubValue ?? progress },
                set: { scrubValue = $0 }
            ), rightToLeft: model.isRTL, onEnd: {
                if let v = scrubValue { model.jump(toPage: page(for: v)) }
                scrubValue = nil
            }, ticks: chapterTicks)
            .accessibilityLabel("Page")
            .accessibilityValue("\(model.currentPage + 1) of \(model.pageCount)")
            Text(model.isRTL ? "1" : "\(model.pageCount)")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .fixedSize()
        }
    }

    /// The phone is on a table, so taps are easier than swipes. Next sits on the side the book turns to.
    private var turnButtons: some View {
        HStack(spacing: 12) {
            if model.isRTL {
                nextButton
                previousButton
            } else {
                previousButton
                nextButton
            }
        }
    }

    private var nextButton: some View {
        Button {
            model.turn(forward: true)
        } label: {
            HStack(spacing: 8) {
                if model.isRTL { Image(systemName: "chevron.left") }
                Text("Next")
                if !model.isRTL { Image(systemName: "chevron.right") }
            }
            .font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Next page")
    }

    private var previousButton: some View {
        Button {
            model.turn(forward: false)
        } label: {
            HStack(spacing: 8) {
                if !model.isRTL { Image(systemName: "chevron.left") }
                Text("Previous")
                if model.isRTL { Image(systemName: "chevron.right") }
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Previous page")
    }

    private var hint: String {
        model.isRTL ? "Right-to-left · Next is on the left, like the book" : "Left-to-right · Next is on the right, like the book"
    }

    /// The bars stay horizontal when half folded, so the tools are one glass capsule here.
    private var tools: some View {
        HStack(spacing: 4) {
            toolButton("Close", systemImage: "xmark") {
                model.router.readingVolume = nil
            }
            Rectangle()
                .fill(.white.opacity(0.16))
                .frame(width: 1, height: 22)
                .accessibilityHidden(true)
            toolButton(model.isBookmarked ? "Remove Bookmark" : "Add Bookmark",
                       systemImage: model.isBookmarked ? "bookmark.fill" : "bookmark",
                       tint: model.isBookmarked ? Theme.readerAccent : .white) {
                model.toggleBookmark()
            }
            toolButton("Pages and Chapters", systemImage: "square.grid.2x2") {
                model.showGrid = true
            }
            toolButton("Reading Settings", systemImage: "textformat.size") {
                model.showSettings = true
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glassEffect(.regular, in: Capsule())
    }

    private func toolButton(_ title: String, systemImage: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 52, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Values

    private var shownPage: Int {
        scrubValue.map { page(for: $0) } ?? model.currentPage
    }

    private var progress: Double {
        guard model.pageCount > 1 else { return 0 }
        return Double(model.currentPage) / Double(model.pageCount - 1)
    }

    private func page(for value: Double) -> Int {
        Int((value * Double(max(model.pageCount - 1, 0))).rounded())
    }

    private var chapterTicks: [Double] {
        guard model.pageCount > 1 else { return [] }
        return model.chapters.dropFirst().map { Double($0.startPage) / Double(model.pageCount - 1) }
    }
}
