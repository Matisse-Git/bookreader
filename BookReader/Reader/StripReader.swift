import SwiftUI

/// Long strips (webtoons) scroll top to bottom. There are no spreads and no page curl.
///
/// - iPhone and the Duo's inner screen in portrait: the strip runs full width, with a progress capsule
///   along the bottom under the top bar.
/// - The Duo's outer screen: the bars stand in the column on the trailing edge, so progress turns
///   vertical under them and the title sits in a chip at the top.
/// - The open inner screen in landscape (and a landscape iPad): the strip runs down the left half and
///   carries on at the top of the right half, like a spread, so no panel sits on the fold.
struct StripReader: View {
    @Bindable var model: ReaderModel
    let layout: ReaderLayout
    /// The edge the bar column is on, or nil when the bars run along the top.
    let verticalEdge: HorizontalEdge?

    var body: some View {
        ZStack {
            if let columns = columnLayout {
                StripColumns(model: model, columns: columns)
            } else {
                StripScroll(model: model)
            }
            if model.controlsVisible {
                chrome
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder private var chrome: some View {
        if columnLayout != nil {
            StripSplitChips(model: model)
        } else if let edge = verticalEdge {
            StripColumnChrome(model: model, edge: edge)
        } else {
            StripProgressBar(model: model)
        }
    }

    /// Two columns of the same width on either side of the fold, so the right one can carry on
    /// exactly where the left one ends.
    private var columnLayout: StripColumnLayout? {
        guard layout.isSplit, let foldX = layout.foldXInWindow else { return nil }
        let windowWidth = layout.insets.leading + layout.size.width + layout.insets.trailing
        let width = min(foldX - Fold.gutter, windowWidth - foldX - Fold.gutter)
        guard width >= 200 else { return nil }
        return StripColumnLayout(foldX: foldX, columnWidth: width.rounded(.down))
    }
}

struct StripColumnLayout: Equatable {
    /// The fold, in window coordinates.
    var foldX: CGFloat
    var columnWidth: CGFloat
}

// MARK: - One column

/// The strip at full width.
private struct StripScroll: View {
    @Bindable var model: ReaderModel
    @State private var visible: Int?
    @State private var atBottom = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                StripPages(model: model)
            }
            .scrollPosition(id: $visible, anchor: .top)
            // The end card sits at the bottom and never reaches the top anchor, so reaching the bottom
            // is what marks the end (and keeps Close on screen), as in the two columns.
            .onScrollGeometryChange(for: Bool.self) { geo in
                let offset = geo.contentOffset.y + geo.contentInsets.top
                let viewport = geo.containerSize.height
                return geo.contentSize.height > viewport && offset >= geo.contentSize.height - viewport - 2
            } action: { _, bottom in
                atBottom = bottom
                if bottom {
                    model.didShow(position: model.positions.count)
                } else if let v = visible {
                    model.didShow(position: model.position(ofPage: min(v, max(0, model.pageCount - 1))))
                }
            }
            .onTapGesture {
                model.toggleStripControls()
            }
            .onAppear {
                proxy.scrollTo(model.currentPage, anchor: .top)
            }
            .onChange(of: visible) { _, v in
                guard let v, !atBottom else { return }
                if v >= model.pageCount {
                    model.didShow(position: model.positions.count)
                } else {
                    model.didShow(position: model.position(ofPage: v))
                }
            }
            .onChange(of: model.stripJump) { _, target in
                if let target { proxy.scrollTo(target, anchor: .top); model.stripJump = nil }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Two columns (open inner screen in landscape)

private struct StripScrollMetrics: Equatable {
    var offset: CGFloat
    var viewport: CGFloat
    var content: CGFloat
}

/// The left column is the one you scroll. The right column shows what comes next: the same strip,
/// one screen further down, and it follows the left one. At the bottom of the left column the right
/// one shows the end card.
private struct StripColumns: View {
    @Bindable var model: ReaderModel
    let columns: StripColumnLayout
    @State private var visible: Int?
    @State private var follower = ScrollPosition(y: 0)
    @State private var atBottom = false

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                leading
                    .frame(width: columns.columnWidth)
                Color.black
                    .frame(width: Fold.gutter * 2)
                    .accessibilityHidden(true)
                trailing(endHeight: geo.size.height)
                    .frame(width: columns.columnWidth)
            }
            .padding(.leading, leadingMargin)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .ignoresSafeArea()
    }

    /// Room left of the left column when the fold isn't exactly in the middle.
    private var leadingMargin: CGFloat {
        max(0, columns.foldX - Fold.gutter - columns.columnWidth)
    }

    private var leading: some View {
        ScrollViewReader { proxy in
            ScrollView {
                StripPages(model: model, includesEnd: false)
            }
            .scrollIndicators(.hidden)
            .scrollPosition(id: $visible, anchor: .top)
            .onScrollGeometryChange(for: StripScrollMetrics.self) { geo in
                StripScrollMetrics(offset: geo.contentOffset.y + geo.contentInsets.top,
                                   viewport: geo.containerSize.height,
                                   content: geo.contentSize.height)
            } action: { _, metrics in
                follow(metrics)
            }
            .onTapGesture {
                model.toggleStripControls()
            }
            .onAppear {
                proxy.scrollTo(model.currentPage, anchor: .top)
            }
            .onChange(of: visible) { _, v in
                guard let v, !atBottom else { return }
                model.didShow(position: model.position(ofPage: min(v, max(0, model.pageCount - 1))))
            }
            .onChange(of: model.stripJump) { _, target in
                if let target { proxy.scrollTo(target, anchor: .top); model.stripJump = nil }
            }
        }
    }

    private func trailing(endHeight: CGFloat) -> some View {
        ScrollView {
            StripPages(model: model, endMinHeight: max(700, endHeight))
        }
        .scrollIndicators(.hidden)
        .scrollPosition($follower)
        .scrollDisabled(true)
        .onTapGesture {
            model.toggleStripControls()
        }
    }

    /// The right column stays one screen ahead of the left one.
    private func follow(_ metrics: StripScrollMetrics) {
        follower.scrollTo(y: metrics.offset + metrics.viewport)
        let bottom = metrics.content > metrics.viewport && metrics.offset >= metrics.content - metrics.viewport - 2
        guard bottom != atBottom else { return }
        atBottom = bottom
        if bottom {
            model.didShow(position: model.positions.count)
        } else if let v = visible {
            model.didShow(position: model.position(ofPage: min(v, max(0, model.pageCount - 1))))
        }
    }
}

// MARK: - Pages

private struct StripPages: View {
    let model: ReaderModel
    var includesEnd = true
    var endMinHeight: CGFloat = 700

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(0..<model.pageCount, id: \.self) { i in
                StripPage(loader: model.loader, page: i)
                    .id(i)
            }
            if includesEnd {
                EndCardView(model: model)
                    .frame(minHeight: endMinHeight)
                    .id(model.pageCount)
            }
        }
        .scrollTargetLayout()
    }
}

private struct StripPage: View {
    let loader: PageLoader?
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Color.white.opacity(0.04).overlay(ProgressView().tint(.white))
                }
            }
            .frame(width: geo.size.width)
        }
        .aspectRatio(aspect, contentMode: .fit)
        .task(id: page) {
            image = await loader?.image(page, maxPixel: 2400)
        }
    }

    private var aspect: CGFloat {
        guard let s = image?.size, s.height > 0 else { return 0.35 }
        return s.width / s.height
    }
}

// MARK: - Controls

/// iPhone and the inner screen in portrait: "38%  ——o———  Ep. 13 next" along the bottom.
private struct StripProgressBar: View {
    @Bindable var model: ReaderModel
    @State private var scrubValue: Double?

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            bar
        }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            Text("\(model.stripPercent(scrubValue))%")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .fixedSize()
            StripScrubber(value: value, axis: .horizontal) {
                commit()
            }
            .frame(height: 24)
            .stripProgressAccessibility(model)
            Text(model.nextEpisodeLabel)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .foregroundStyle(.white)
    }

    private var value: Binding<Double> {
        Binding(get: { scrubValue ?? model.stripProgress }, set: { scrubValue = $0 })
    }

    private func commit() {
        if let v = scrubValue { model.jump(toPage: model.stripPage(for: v)) }
        scrubValue = nil
    }
}

/// The Duo's outer screen: the title in a chip at the top, and progress standing upright in the bar
/// column, under Close, Episodes, Reading Settings and Bookmark.
private struct StripColumnChrome: View {
    @Bindable var model: ReaderModel
    let edge: HorizontalEdge
    @State private var scrubValue: Double?

    var body: some View {
        ZStack {
            titleChip
                .padding(.leading, 14)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            progress
                .padding(columnEdge, 10)
                .padding(.bottom, 110)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: progressAlignment)
                .ignoresSafeArea()
        }
        .foregroundStyle(.white)
    }

    private var titleChip: some View {
        Text("\(model.title) · \(model.episodeLabel)")
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .glassEffect(.regular, in: Capsule())
    }

    /// A 240 pt track centred in the 44 pt column, with the percentage under it.
    private var progress: some View {
        VStack(spacing: 10) {
            StripScrubber(value: value, axis: .vertical) {
                commit()
            }
            .frame(width: 24, height: 240)
            .stripProgressAccessibility(model)
            Text("\(model.stripPercent(scrubValue))%")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 44)
    }

    private var columnEdge: Edge.Set { edge == .leading ? .leading : .trailing }

    private var progressAlignment: Alignment { edge == .leading ? .bottomLeading : .bottomTrailing }

    private var value: Binding<Double> {
        Binding(get: { scrubValue ?? model.stripProgress }, set: { scrubValue = $0 })
    }

    private func commit() {
        if let v = scrubValue { model.jump(toPage: model.stripPage(for: v)) }
        scrubValue = nil
    }
}

/// The open inner screen in landscape: where the strip goes next, and how far along you are.
private struct StripSplitChips: View {
    let model: ReaderModel

    var body: some View {
        HStack(alignment: .bottom) {
            chip {
                Image(systemName: "arrow.right")
                Text("Continues on the right")
            }
            Spacer(minLength: 12)
            chip {
                Text("\(model.episodeLabel) · \(model.stripPercent(nil))%")
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 7) {
            content()
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Progress through the strip, top to bottom (or left to right), with a thumb to drag.
private struct StripScrubber: View {
    @Binding var value: Double
    let axis: Axis
    var onEnd: () -> Void

    var body: some View {
        GeometryReader { geo in
            if axis == .vertical {
                vertical(geo.size)
            } else {
                horizontal(geo.size)
            }
        }
    }

    private func horizontal(_ size: CGSize) -> some View {
        let length = size.width
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.22)).frame(height: 4)
            Capsule().fill(Theme.readerAccent).frame(width: max(4, value * length), height: 4)
            thumb.position(x: thumbOffset(length), y: size.height / 2)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(drag(length: length, vertical: false))
    }

    private func vertical(_ size: CGSize) -> some View {
        let length = size.height
        return ZStack(alignment: .top) {
            Capsule().fill(.white.opacity(0.22)).frame(width: 4)
            Capsule().fill(Theme.readerAccent).frame(width: 4, height: max(4, value * length))
            thumb.position(x: size.width / 2, y: thumbOffset(length))
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .contentShape(Rectangle())
        .gesture(drag(length: length, vertical: true))
    }

    private var thumb: some View {
        Circle()
            .fill(.white)
            .frame(width: 20, height: 20)
            .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
    }

    private func thumbOffset(_ length: CGFloat) -> CGFloat {
        min(max(value * length, 10), max(length - 10, 10))
    }

    private func drag(length: CGFloat, vertical: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let along = vertical ? g.location.y : g.location.x
                value = min(max(along / max(length, 1), 0), 1)
            }
            .onEnded { _ in onEnd() }
    }
}

// MARK: - Helpers

private extension ReaderModel {
    /// How far through the strip the top of the screen is, 0...1.
    var stripProgress: Double {
        guard pageCount > 1 else { return 0 }
        return Double(currentPage) / Double(pageCount - 1)
    }

    func stripPercent(_ scrubbing: Double?) -> Int {
        Int(((scrubbing ?? stripProgress) * 100).rounded())
    }

    func stripPage(for value: Double) -> Int {
        Int((value * Double(max(pageCount - 1, 0))).rounded())
    }

    /// "Ep. 12": strips are read as episodes.
    var episodeLabel: String {
        volume.label.replacingOccurrences(of: "Vol.", with: "Ep.")
    }

    var nextEpisodeLabel: String {
        if let next = nextVolume { return "\(next.label.replacingOccurrences(of: "Vol.", with: "Ep.")) next" }
        return "Last episode"
    }

    func toggleStripControls() {
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() }
    }
}

private extension View {
    /// VoiceOver reads the strip's progress and can step a page at a time.
    @MainActor
    func stripProgressAccessibility(_ model: ReaderModel) -> some View {
        accessibilityElement()
            .accessibilityLabel("Episode progress")
            .accessibilityValue("\(model.stripPercent(nil)) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    model.jump(toPage: min(model.currentPage + 1, max(0, model.pageCount - 1)))
                case .decrement:
                    model.jump(toPage: max(model.currentPage - 1, 0))
                @unknown default:
                    break
                }
            }
    }
}
