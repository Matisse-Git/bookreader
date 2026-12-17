import SwiftData
import SwiftUI

/// Full-screen reader. Always dark; the page fits the width in portrait, and turning the
/// iPhone sideways shows two-page spreads.
///
/// The controls are a real toolbar inside the cover's own NavigationStack, so on the iPhone Duo the
/// system moves Close, Bookmark, Pages and Reading Settings into the bar column on the trailing edge
/// (outer screen, and the inner screen in landscape). Everywhere else they stay a top bar with the page
/// tools along the bottom, as on iPhone.
struct ReaderView: View {
    let volume: Volume
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(SyncService.self) private var sync
    @Environment(AniListAccount.self) private var account
    @Environment(HomeServerService.self) private var home
    @Environment(FoldState.self) private var fold
    @Environment(\.windowSize) private var windowSize
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ReaderModel?

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let layout = ReaderLayout(proxy: geo, windowSize: windowSize, halfOpen: fold.isPartiallyOpen)
                ZStack {
                    Theme.readerBackground(settings.readerBackground).ignoresSafeArea()
                    if let model {
                        ReaderContent(model: model, layout: layout)
                    } else {
                        ProgressView()
                            .tint(.white)
                            .toolbarVisibility(.hidden, for: .navigationBar)
                    }
                }
                .overlay(alignment: .top) {
                    jumpBanner(layout)
                }
                .animation(.snappy, value: home.jump)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if model == nil {
                let m = ReaderModel(volume: volume, settings: settings, router: router, sync: sync, account: account, context: context, home: home)
                model = m
                await m.load()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
            OrientationLock.allowLandscape(true)
        }
        .onDisappear {
            // Pages and Chapters as a full-screen cover hides the reader too; it only closes when the
            // router lets go of this volume (Close, or the next volume), so keep the session going till then.
            if router.readingVolume?.id == volume.id { return }
            UIApplication.shared.isIdleTimerDisabled = false
            OrientationLock.allowLandscape(false)
            model?.endSession()
            model?.close()
            if home.jump?.volumeID == volume.id { home.jump = nil }
            if let s = volume.series { sync.push(s) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model?.endSession() }
        }
    }

    @ViewBuilder private func jumpBanner(_ layout: ReaderLayout) -> some View {
        if let jump = home.jump, jump.volumeID == volume.id, let model, model.loader != nil {
            GoThereBanner(jump: jump) {
                model.jump(toPage: jump.page)
                home.jump = nil
            } dismiss: {
                home.jump = nil
            }
            .frame(maxWidth: GoThereBanner.width)
            .frame(maxWidth: .infinity, alignment: layout.isSplit ? .leading : .center)
            .padding(.leading, bannerLeading(layout))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// On the open inner screen the banner is centred on the fold, so its buttons sit on the right half.
    private func bannerLeading(_ layout: ReaderLayout) -> CGFloat {
        guard layout.isSplit, let foldX = layout.foldX else { return 0 }
        return max(0, foldX - GoThereBanner.width / 2 - 16)
    }
}

/// Where the reader sits on the screen, worked out from the GeometryReader around it.
struct ReaderLayout: Equatable {
    /// The content area (inside the safe area and the bar column).
    var size: CGSize = .zero
    /// Where the content area starts in the window.
    var origin: CGPoint = .zero
    /// Room the status bar, the bars and the bar column take around the content area.
    var insets = EdgeInsets()
    /// The fold's x in the content area, when it runs top to bottom (the middle of the window
    /// on devices without a hinge).
    var foldX: CGFloat?
    /// Half open with the fold running across (tabletop): the fold's frame in the content area.
    var tabletopFold: CGRect?
    /// The window has room for two panes: the Duo's inner screen, or an iPad.
    var isWideWindow = false

    init() {}

    init(proxy: GeometryProxy, windowSize: CGSize, halfOpen: Bool) {
        size = proxy.size
        let frame = proxy.frame(in: .global)
        origin = frame.origin
        if windowSize.width > 0, windowSize.height > 0 {
            insets = EdgeInsets(top: max(0, frame.minY),
                                leading: max(0, frame.minX),
                                bottom: max(0, windowSize.height - frame.maxY),
                                trailing: max(0, windowSize.width - frame.maxX))
        }
        foldX = Fold.x(in: proxy, windowWidth: windowSize.width)
        isWideWindow = min(windowSize.width, windowSize.height) >= 600
        if halfOpen && size.height > size.width {
            if let rect = Fold.horizontalFold(in: proxy) {
                tabletopFold = rect
            } else if windowSize.height > 0 {
                let y = windowSize.height / 2 - frame.minY
                tabletopFold = CGRect(x: 0, y: y - Fold.gutter, width: size.width, height: Fold.gutter * 2)
            }
        }
    }

    /// Wider than tall, and not half folded: spreads with the Auto layout.
    var isLandscape: Bool { tabletopFold == nil && size.width > size.height }

    /// Two halves meet at the fold: the Duo's inner screen open in landscape, or a landscape iPad.
    var isSplit: Bool {
        guard isLandscape, isWideWindow, let foldX else { return false }
        return foldX - Fold.gutter >= 300 && size.width - foldX - Fold.gutter >= 300
    }

    /// The fold in window coordinates, which the full-screen page view uses.
    var foldXInWindow: CGFloat? { foldX.map { $0 + origin.x } }
}

private struct ReaderContent: View {
    @Bindable var model: ReaderModel
    let layout: ReaderLayout
    @Environment(AppSettings.self) private var settings
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Half folded on a table: the page above the fold, every control below it.
    private var isTabletop: Bool { layout.tabletopFold != nil && !model.isStrip && model.loader != nil }
    /// The bars are in the column on the trailing edge (Duo outer screen, inner screen in landscape).
    private var usesColumn: Bool { verticalEdge != nil && !isTabletop }
    /// The end of the volume keeps Close on screen.
    private var barsVisible: Bool {
        guard !isTabletop, model.loadError == nil, model.loader != nil else { return false }
        return model.controlsVisible || model.atEnd
    }
    /// The open inner screen shows Reading Settings as a popover beside the column, as the design does.
    private var settingsAsPopover: Bool { usesColumn && sizeClass == .regular }

    var body: some View {
        stage
            .overlay(alignment: .bottomTrailing) { settingsAnchor }
            .toolbar {
                ReaderToolbar(model: model, usesColumn: usesColumn, isStrip: model.isStrip,
                              atEnd: model.atEnd, isBookmarked: model.isBookmarked)
            }
            .toolbarVisibility(barsVisible ? .visible : .hidden, for: .navigationBar)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .statusBarHidden(!(barsVisible || isTabletop))
            .persistentSystemOverlays(barsVisible || isTabletop ? .automatic : .hidden)
            .sheet(isPresented: gridAsSheet) {
                PageGridSheet(model: model)
            }
            .fullScreenCover(isPresented: gridFullScreen) {
                PageGridSheet(model: model)
            }
            .sheet(isPresented: settingsAsSheet) {
                ReaderSettingsSheet(model: model)
                    .trailingSheet()
            }
            .onChange(of: layout, initial: true) { _, new in
                apply(new)
            }
            .onChange(of: usesColumn, initial: true) { _, column in
                model.usesColumn = column
            }
    }

    @ViewBuilder private var stage: some View {
        if let error = model.loadError {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(error).multilineTextAlignment(.center)
                Button("Close") { model.router.readingVolume = nil }
                    .buttonStyle(.glass)
            }
            .foregroundStyle(.white)
            .padding(40)
        } else if model.loader == nil {
            ProgressView().tint(.white)
        } else if isTabletop, let fold = layout.tabletopFold {
            tabletop(fold: fold)
        } else {
            reading
        }
    }

    private var reading: some View {
        ZStack {
            pages
            if showsDim {
                // As in the design: the page dims a little under the controls in the column.
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if showsWideHints {
                WidePageHints(model: model, layout: layout, pans: settings.pageTurn != .curl)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if !model.isStrip {
                ReaderControls(model: model, layout: layout, usesColumn: usesColumn)
                    .opacity(model.controlsVisible && !model.atEnd ? 1 : 0)
                    .allowsHitTesting(model.controlsVisible && !model.atEnd)
            }
        }
    }

    private var showsDim: Bool {
        usesColumn && model.controlsVisible && !model.atEnd && !model.isStrip
    }

    /// Wide pages say how they're shown while the controls are away.
    private var showsWideHints: Bool {
        !model.isStrip && !model.controlsVisible && !model.atEnd
    }

    @ViewBuilder private var pages: some View {
        if model.isStrip {
            StripReader(model: model, layout: layout, verticalEdge: usesColumn ? verticalEdge : nil)
        } else {
            PagedReader(model: model, style: settings.pageTurn)
                // A new controller for each layout: the page curl's spine can't move once it's built.
                .id(pagedID)
                .ignoresSafeArea()
        }
    }

    private var pagedID: String {
        "\(settings.pageTurn.rawValue)-\(settings.readingDirection.rawValue)-\(model.showsSpreads)"
    }

    /// Tabletop: the standing half shows only the page; the half lying flat holds the controls.
    private func tabletop(fold: CGRect) -> some View {
        VStack(spacing: 0) {
            PagedReader(model: model, style: settings.pageTurn)
                .id("tabletop-\(pagedID)")
                .frame(height: max(0, fold.minY))
                .clipped()
            Color.black
                .frame(height: fold.height)
                .accessibilityHidden(true)
            TabletopControls(model: model)
                .frame(maxHeight: .infinity)
        }
    }

    /// The popover points at the bottom of the bar column, where the design puts the aA button.
    @ViewBuilder private var settingsAnchor: some View {
        if settingsAsPopover {
            Color.clear
                .frame(width: 1, height: 44)
                .padding(.bottom, 14)
                .allowsHitTesting(false)
                .popover(isPresented: settingsAsPopoverBinding, arrowEdge: .trailing) {
                    ReaderSettingsPanel(model: model)
                        .presentationCompactAdaptation(.popover)
                }
        }
    }

    private func apply(_ layout: ReaderLayout) {
        model.setLandscape(layout.isLandscape)
        model.foldX = layout.foldXInWindow
        model.chromeInsets = layout.insets
    }

    // Pages and chapters cover the whole open inner screen (two panes split at the fold); elsewhere it's a sheet.
    private var gridAsSheet: Binding<Bool> {
        Binding(get: { model.showGrid && !layout.isSplit }, set: { if !$0 { model.showGrid = false } })
    }

    private var gridFullScreen: Binding<Bool> {
        Binding(get: { model.showGrid && layout.isSplit }, set: { if !$0 { model.showGrid = false } })
    }

    private var settingsAsSheet: Binding<Bool> {
        Binding(get: { model.showSettings && !settingsAsPopover }, set: { if !$0 { model.showSettings = false } })
    }

    private var settingsAsPopoverBinding: Binding<Bool> {
        Binding(get: { model.showSettings && settingsAsPopover }, set: { if !$0 { model.showSettings = false } })
    }
}

/// Close, Bookmark, and (in the column, or for long strips) Pages and Reading Settings. Every item has a
/// title and a symbol, so the system can stand them up in the column on the Duo.
private struct ReaderToolbar: ToolbarContent {
    let model: ReaderModel
    let usesColumn: Bool
    // Passed in, so the reader's own body (which observes the model) rebuilds the items when they change.
    let isStrip: Bool
    let atEnd: Bool
    let isBookmarked: Bool

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") {
                model.router.readingVolume = nil
            }
            // The column's icons are white, as in the design; the iPhone keeps the accent Close.
            .tint(usesColumn ? .white : nil)
        }
        if !usesColumn && !atEnd {
            // A custom title view would keep a horizontal bar, so in the column the title is drawn on the page.
            // The end card has its own heading.
            ToolbarItem(placement: .principal) {
                ReaderTitle(model: model)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        if !atEnd {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                Button(isBookmarked ? "Remove Bookmark" : "Add Bookmark",
                       systemImage: isBookmarked ? "bookmark.fill" : "bookmark") {
                    model.toggleBookmark()
                }
                .tint(isBookmarked ? Theme.readerAccent : nil)
            }
            .visibilityPriority(.high)
            if usesColumn && !isStrip {
                // The system stacks the vertical column from the top, so the page tools follow Close and
                // Bookmark there; the spacer only keeps them apart where the system honours it.
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            if usesColumn || isStrip {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(isStrip ? "Episodes" : "Pages and Chapters",
                           systemImage: isStrip ? "list.bullet" : "square.grid.2x2") {
                        model.showGrid = true
                    }
                    .tint(usesColumn ? .white : nil)
                    Button("Reading Settings", systemImage: "textformat.size") {
                        model.showSettings = true
                    }
                    .tint(usesColumn ? .white : nil)
                }
            }
        }
    }
}

/// "Tidebreaker · Vol. 5" over the chapter, in a glass capsule.
struct ReaderTitle: View {
    let model: ReaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(model.title) · \(model.volume.label)")
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
            if let chapter = model.chapterTitle {
                Text(chapter)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

/// The page tools drawn on the page: the scrubber, and on iPhone the Pages and Reading Settings buttons
/// beside it. In the column the title moves onto the page too.
struct ReaderControls: View {
    @Bindable var model: ReaderModel
    let layout: ReaderLayout
    let usesColumn: Bool
    @Environment(FoldState.self) private var fold
    @State private var scrubValue: Double?

    var body: some View {
        VStack(spacing: 0) {
            if usesColumn {
                ReaderTitle(model: model)
                    .frame(maxWidth: titleWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .padding(.top, 14)
            }
            Spacer(minLength: 0)
            bottom
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.15), value: scrubValue != nil)
    }

    /// On the open inner screen the title stays on the left page.
    private var titleWidth: CGFloat {
        guard layout.isSplit, let foldX = layout.foldX else { return .infinity }
        return max(160, foldX - Fold.gutter - 16)
    }

    @ViewBuilder private var bottom: some View {
        if usesColumn && layout.isSplit {
            halfScrubber
        } else if usesColumn {
            VStack(spacing: 0) {
                preview
                scrubberCard
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        } else {
            VStack(spacing: 0) {
                preview
                phoneRow
            }
        }
    }

    /// Inner screen: the scrubber stays on the left half and ends before the crease.
    private var halfScrubber: some View {
        let foldX = layout.foldX ?? layout.size.width / 2
        let width = max(220, foldX - Fold.gutter - 2 - 16)
        return VStack(spacing: 0) {
            preview
            compactScrubber
        }
        .frame(width: width)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16)
        .padding(.bottom, 14)
    }

    @ViewBuilder private var preview: some View {
        if let v = scrubValue, let loader = model.loader {
            ScrubPreview(loader: loader, pages: previewPages(for: page(for: v)), rightToLeft: model.isRTL)
                .transition(.opacity)
        }
    }

    /// Page counts at the ends, as in the design: the last page on the side the book ends.
    private var compactScrubber: some View {
        HStack(spacing: 16) {
            Text(model.isRTL ? "\(model.pageCount)" : "1")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
            scrubber
            Text(model.isRTL ? "1" : "\(model.pageCount)")
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 22)
        .frame(height: 58)
        .glassEffect(.regular, in: Capsule())
    }

    private var scrubberCard: some View {
        VStack(spacing: 10) {
            HStack {
                Label(spreadLabel, systemImage: "book.pages")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\((scrubValue.map { page(for: $0) } ?? model.currentPage) + 1) / \(model.pageCount)")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            scrubber
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 13)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    /// iPhone (and the Duo's inner screen in portrait): Pages, the scrubber card, Reading Settings.
    private var phoneRow: some View {
        HStack(spacing: 10) {
            Button {
                model.showGrid = true
            } label: {
                Label("Pages and Chapters", systemImage: "square.grid.2x2")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 50, height: 50)
            }
            .glassEffect(.regular.interactive(), in: Circle())

            scrubberCard

            Button {
                model.showSettings = true
            } label: {
                Label("Reading Settings", systemImage: "textformat.size")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 50, height: 50)
            }
            .glassEffect(.regular.interactive(), in: Circle())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var scrubber: some View {
        Scrubber(value: Binding(
            get: { scrubValue ?? progress },
            set: { scrubValue = $0 }
        ), rightToLeft: model.isRTL, onEnd: {
            if let v = scrubValue { model.jump(toPage: page(for: v)) }
            scrubValue = nil
        }, ticks: chapterTicks)
        .accessibilityLabel("Page")
        .accessibilityValue("\(model.currentPage + 1) of \(model.pageCount)")
    }

    private var spreadLabel: String {
        if model.showsSpreads { return "Spreads" }
        if model.pageLayout == .single { return "Single pages" }
        if fold.isClosed { return "Unfold for spreads" }
        return "Turn sideways for spreads"
    }

    private var progress: Double {
        guard model.pageCount > 1 else { return 0 }
        return Double(model.currentPage) / Double(model.pageCount - 1)
    }

    private func page(for value: Double) -> Int {
        Int((value * Double(max(model.pageCount - 1, 0))).rounded())
    }

    /// The whole spread under the thumb when spreads are on.
    private func previewPages(for page: Int) -> [Int] {
        guard model.showsSpreads, let pages = model.positions[safe: model.position(ofPage: page)], !pages.isEmpty else {
            return [page]
        }
        return pages
    }

    private var chapterTicks: [Double] {
        guard model.pageCount > 1 else { return [] }
        return model.chapters.dropFirst().map { Double($0.startPage) / Double(model.pageCount - 1) }
    }
}

/// A slider that fills from the right when reading right to left.
struct Scrubber: View {
    @Binding var value: Double
    var rightToLeft: Bool
    var onEnd: () -> Void
    var ticks: [Double] = []

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = (rightToLeft ? 1 - value : value) * w
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: 6)
                Capsule().fill(Theme.readerAccent)
                    .frame(width: max(6, value * w), height: 6)
                    .frame(maxWidth: .infinity, alignment: rightToLeft ? .trailing : .leading)
                ForEach(ticks, id: \.self) { t in
                    Capsule().fill(.white.opacity(0.45)).frame(width: 2, height: 14)
                        .position(x: (rightToLeft ? 1 - t : t) * w, y: geo.size.height / 2)
                }
                Circle().fill(.white).frame(width: 24, height: 24).shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                    .position(x: min(max(x, 12), w - 12), y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let raw = min(max(g.location.x / max(w, 1), 0), 1)
                    value = rightToLeft ? 1 - raw : raw
                }
                .onEnded { _ in onEnd() })
        }
        .frame(height: 24)
    }
}

/// The page (or the spread) under the scrubber's thumb.
private struct ScrubPreview: View {
    let loader: PageLoader
    let pages: [Int]
    let rightToLeft: Bool

    var body: some View {
        let isSpread = pages.count > 1
        VStack(spacing: 4) {
            HStack(spacing: 1) {
                ForEach(shownPages, id: \.self) { page in
                    ScrubThumb(loader: loader, page: page)
                        .frame(width: isSpread ? 60 : 70, height: isSpread ? 84 : 100)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(label).font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .padding(5)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, 8)
    }

    /// Laid out like the book: right to left, the first page is on the right.
    private var shownPages: [Int] { rightToLeft ? pages.reversed() : pages }

    private var label: String {
        guard let first = pages.min(), let last = pages.max(), first != last else { return "\((pages.first ?? 0) + 1)" }
        return "\(first + 1)–\(last + 1)"
    }
}

private struct ScrubThumb: View {
    let loader: PageLoader
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(.white.opacity(0.1))
            }
        }
        .task(id: page) {
            image = await loader.image(page, maxPixel: 240)
        }
    }
}

/// A wide page on a narrow screen fits the height and pans, so a small map shows which part is on
/// screen. On the open inner screen it spans both halves. A short hint says so when it comes up.
private struct WidePageHints: View {
    let model: ReaderModel
    let layout: ReaderLayout
    /// Slide and None pan a wide page; the page curl fits it in the leaf instead.
    let pans: Bool

    var body: some View {
        if let pan = currentPan, let loader = model.loader {
            HStack(alignment: .bottom, spacing: 10) {
                WidePanMap(loader: loader, page: model.currentPage, aspect: aspect, pan: pan)
                TransientChip(text: "Drag to pan · double-tap to fit width", key: model.currentPage)
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        } else if spansBothHalves {
            TransientChip(text: "Wide page · shown across both halves", systemImage: "rectangle.split.2x1", key: model.positionIndex)
                .padding(.leading, 16)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private var currentPan: ReaderModel.WidePan? {
        guard pans, !model.showsSpreads, let pan = model.widePans[model.currentPage], pan.length < 0.98 else { return nil }
        return pan
    }

    private var aspect: CGFloat {
        model.aspect(ofPage: model.currentPage) ?? 1.4
    }

    private var spansBothHalves: Bool {
        guard layout.isSplit, model.showsSpreads, let pages = model.positions[safe: model.positionIndex] else { return false }
        return pages.count == 1 && model.isWide(pages[0])
    }
}

/// The whole wide page, with the part on screen outlined.
private struct WidePanMap: View {
    let loader: PageLoader
    let page: Int
    let aspect: CGFloat
    let pan: ReaderModel.WidePan
    @State private var image: UIImage?

    private let width: CGFloat = 116

    var body: some View {
        let height = (width / max(aspect, 0.5)).rounded()
        let x = min(max(0, pan.start * width), width)
        let shown = min(width - x, max(8, pan.length * width))
        return ZStack(alignment: .topLeading) {
            thumbnail
                .frame(width: width, height: height)
            Rectangle()
                .fill(.black.opacity(0.35))
                .frame(width: x, height: height)
            Rectangle()
                .fill(.black.opacity(0.35))
                .frame(width: max(0, width - x - shown), height: height)
                .offset(x: x + shown)
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(Theme.readerAccent, lineWidth: 2)
                .frame(width: shown, height: height)
                .offset(x: x)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .padding(6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
        .task(id: page) {
            image = await loader.image(page, maxPixel: 320)
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Color.white.opacity(0.1)
        }
    }
}

/// A status chip that shows for a few seconds each time `key` changes.
private struct TransientChip: View {
    let text: String
    var systemImage: String?
    let key: Int
    @State private var shown = false

    var body: some View {
        HStack(spacing: 7) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .glassEffect(.regular, in: Capsule())
        .foregroundStyle(.white)
        .opacity(shown ? 1 : 0)
        .task(id: key) {
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { shown = false }
        }
    }
}

/// "You’re on p. 112 on iPad · Go There": progress moved on another device while this one is open.
private struct GoThereBanner: View {
    /// Fixed width, so on the open inner screen it never stretches across both halves.
    static let width: CGFloat = 420

    let jump: JumpPrompt
    let go: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: jump.device.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone")
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("You’re on p. \(jump.page + 1) on \(jump.device)")
                    .font(.subheadline.weight(.semibold))
                Text(jump.date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Go There", action: go)
                .buttonStyle(.glassProminent)
            Button(action: dismiss) {
                Label("Stay Here", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .foregroundStyle(.white)
        .task {
            try? await Task.sleep(for: .seconds(12))
            dismiss()
        }
    }
}
