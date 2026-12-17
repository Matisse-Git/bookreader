import SwiftUI
import UIKit
import VisionKit

/// Page curl (or slide) through a volume with UIPageViewController.
///
/// Curl works like a printed book:
/// - Portrait: one leaf the size of the page (not the screen), hinged on the right for right-to-left
///   reading, so the black bars above and below never curl.
/// - Landscape: an open book, two leaves around a spine in the middle. Turning lifts one page and
///   folds it over the spine. A wide page is split into its two halves, which lie side by side.
///
/// Slide keeps one screen per position (a spread slides as one). None turns without animation.
///
/// On the iPhone Duo's open inner screen the spine (or the seam between two slid pages) sits on the fold.
struct PagedReader: UIViewControllerRepresentable {
    let model: ReaderModel
    let style: PageTurnStyle

    func makeUIViewController(context: Context) -> PagedReaderController {
        let c = PagedReaderController(model: model, style: style)
        model.pagedController = c
        return c
    }

    func updateUIViewController(_ controller: PagedReaderController, context: Context) {
        controller.view.backgroundColor = Theme.readerBackgroundUI(model.settings.readerBackground)
        // Reading the fold here makes SwiftUI call this again when it moves, so the spine follows it.
        controller.foldMoved(to: model.foldX)
    }
}

/// A part of the open book: a page, half of a wide page, an empty page, or (part of) the end card.
enum BookSlot: Equatable {
    enum Half { case left, right }
    case page(Int)
    case half(Int, Half)
    case blank
    case end(Half?)
}

/// Anything the page view controller pages through.
protocol BookLeaf: UIViewController {
    var position: Int { get }
    var order: Int { get }
}

final class PagedReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let model: ReaderModel
    let style: PageTurnStyle
    /// Fixed for the life of this controller; turning the iPhone builds a new one.
    let isSpread: Bool
    private var pageVC: UIPageViewController!

    /// Every leaf in the page view controller's own order, which runs backwards for right to left.
    private var leaves: [(position: Int, slot: BookSlot)] = []
    private var reversedOrder = false

    private var isBook: Bool { style == .curl }
    private var isInstant: Bool { style == .instant }

    /// With the spine on the right, UIKit still treats lifting the left edge as going back
    /// ("before"), so right-to-left reading reverses the order here too (checked on device).
    static let rightSpineTurnsForward = false

    init(model: ReaderModel, style: PageTurnStyle) {
        self.model = model
        self.style = style
        self.isSpread = model.showsSpreads
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.readerBackgroundUI(model.settings.readerBackground)
        let options: [UIPageViewController.OptionsKey: Any]
        if isBook {
            options = [.spineLocation: NSNumber(value: spine.rawValue)]
        } else {
            options = [.interPageSpacing: NSNumber(value: 12)]
        }
        pageVC = UIPageViewController(transitionStyle: isBook ? .pageCurl : .scroll, navigationOrientation: .horizontal, options: options)
        // None: no swiping through the page view (it would slide); swipes and taps jump straight there.
        if !isInstant { pageVC.dataSource = self }
        pageVC.delegate = self
        if isBook { pageVC.isDoubleSided = isSpread }
        addChild(pageVC)
        view.addSubview(pageVC.view)
        pageVC.didMove(toParent: self)

        // Our own taps: edges turn pages in reading direction, the middle shows the controls.
        for g in pageVC.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        if isInstant {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
                swipe.direction = direction
                // Lets a pannable or zoomed page's own drag see the swipe too; handleSwipe turns at its edge.
                swipe.delegate = self
                view.addGestureRecognizer(swipe)
            }
        }

        rebuildLeaves()
        pageVC.setViewControllers(controllers(for: model.positionIndex), direction: .forward, animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pageVC.view.frame = isBook ? bookFrame(in: view.bounds) : view.bounds
    }

    /// The leaf (or open book) is the size of the pages, centred, so only paper curls.
    /// An open book's spine sits on the fold.
    private func bookFrame(in bounds: CGRect) -> CGRect {
        let aspect = max(0.3, model.pageAspect) * (isSpread ? 2 : 1)
        guard bounds.width > 0, bounds.height > 0 else { return bounds }
        var size = CGSize(width: bounds.width, height: bounds.width / aspect)
        if size.height > bounds.height { size = CGSize(width: bounds.height * aspect, height: bounds.height) }
        var x = ((bounds.width - size.width) / 2).rounded()
        if isSpread, let spine = Self.spineX(model.foldX, in: bounds.width) {
            let half = min(size.width / 2, spine, bounds.width - spine)
            size = CGSize(width: half * 2, height: half * 2 / aspect)
            x = (spine - half).rounded()
        }
        let y = ((bounds.height - size.height) / 2).rounded()
        return CGRect(x: x, y: y, width: size.width.rounded(), height: size.height.rounded())
    }

    private var lastFoldX: CGFloat?

    /// Lays the open book (and the pages on screen) out again around the fold's new place.
    func foldMoved(to foldX: CGFloat?) {
        guard isViewLoaded, foldX != lastFoldX else { return }
        lastFoldX = foldX
        view.setNeedsLayout()
        for leaf in pageVC.viewControllers ?? [] { leaf.view.setNeedsLayout() }
    }

    /// The fold's x in a full-width view, if it is near the middle (where a spread can meet it).
    static func spineX(_ foldX: CGFloat?, in width: CGFloat) -> CGFloat? {
        guard let foldX, width > 0, foldX > width * 0.3, foldX < width * 0.7 else { return nil }
        return foldX
    }

    private var spine: UIPageViewController.SpineLocation {
        if isSpread { return .mid }
        return model.isRTL ? .max : .min
    }

    /// Lays every position out as leaves. A spread is always two leaves, so they stay paired
    /// left and right around the spine.
    private func rebuildLeaves() {
        var reading: [(Int, BookSlot)] = []
        for p in 0...model.positions.count {
            for slot in slots(at: p) { reading.append((p, slot)) }
        }
        if isBook {
            reversedOrder = model.isRTL && (isSpread || !Self.rightSpineTurnsForward)
        } else {
            reversedOrder = model.isRTL
        }
        leaves = reversedOrder ? reading.reversed() : reading
    }

    /// The leaves of one position, in reading order.
    private func slots(at position: Int) -> [BookSlot] {
        let firstHalf: BookSlot.Half = model.isRTL ? .right : .left
        let secondHalf: BookSlot.Half = model.isRTL ? .left : .right
        guard position < model.positions.count else {
            // An open book ends with the last page on one side and the end card on the other.
            return isBook && isSpread ? [.page(max(0, model.pageCount - 1)), .end(nil)] : [.end(nil)]
        }
        let pages = model.positions[position]
        guard isBook else { return [.page(pages[0])] } // slide: one screen per position, see makeLeaf
        guard isSpread else { return pages.map { .page($0) } }
        if pages.count >= 2 { return [.page(pages[0]), .page(pages[1])] }
        if model.isWide(pages[0]) { return [.half(pages[0], firstHalf), .half(pages[0], secondHalf)] }
        return [.page(pages[0]), .blank]
    }

    /// The view controllers to show for a position: one, or the two leaves of an open book.
    private func controllers(for position: Int) -> [UIViewController] {
        let indices = leaves.indices.filter { leaves[$0].position == position }.sorted()
        guard !indices.isEmpty else { return [] }
        if isBook && isSpread { return indices.prefix(2).map { makeLeaf($0) } }
        return [makeLeaf(indices[0])]
    }

    private func makeLeaf(_ order: Int) -> UIViewController {
        let (position, slot) = leaves[order]
        switch slot {
        case .end(let half):
            // Slide spreads show the last page beside the card; an open book has it on the other leaf.
            let lastPage: Int? = !isBook && isSpread ? max(0, model.pageCount - 1) : nil
            let leaf = EndCardLeaf(model: model, half: half, inBook: isBook, lastPage: lastPage, besideLastPage: isSpread)
            let host = PositionedHost(rootView: AnyView(leaf))
            host.position = position
            host.order = order
            host.view.backgroundColor = .black
            host.safeAreaRegions = []
            return host
        case .page where !isBook:
            // Slide shows a whole spread on one screen, in reading order from the left.
            let pages = model.positions[position]
            let pieces = (model.isRTL ? pages.reversed() : pages).map { PageImageController.Piece(page: $0, half: nil) }
            let leaf = PageImageController(position: position, order: order, pieces: pieces,
                                           alignment: pieces.count == 2 ? .seam : .center, model: model)
            // A wide page on a narrow screen fits the height and pans.
            leaf.allowsWidePan = !isSpread
            return leaf
        case .page(let page):
            return PageImageController(position: position, order: order, pieces: [.init(page: page, half: nil)],
                                       alignment: alignment(forLeafAt: order), model: model)
        case .half(let page, let half):
            return PageImageController(position: position, order: order, pieces: [.init(page: page, half: half)],
                                       alignment: alignment(forLeafAt: order), model: model)
        case .blank:
            return PageImageController(position: position, order: order, pieces: [], alignment: .center, model: model)
        }
    }

    /// In an open book each page leans toward the spine; the left leaf sits at an even index.
    private func alignment(forLeafAt order: Int) -> PageImageController.Alignment {
        guard isSpread else { return .center }
        return order.isMultiple(of: 2) ? .trailing : .leading
    }

    /// Shows the current position again after pages were regrouped or measured.
    func reload() {
        guard isViewLoaded, isSpread == model.showsSpreads else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildLeaves()
            self.view.setNeedsLayout()
            self.pageVC.setViewControllers(self.controllers(for: self.model.positionIndex), direction: .forward, animated: false)
        }
    }

    /// Page curl asks this when the iPhone turns. This controller is replaced for the new
    /// orientation, so it keeps its own spine and pages until then.
    func pageViewController(_ pvc: UIPageViewController, spineLocationFor orientation: UIInterfaceOrientation) -> UIPageViewController.SpineLocation {
        guard isBook else { return .min }
        pvc.setViewControllers(controllers(for: model.positionIndex), direction: .forward, animated: false)
        pvc.isDoubleSided = isSpread
        return spine
    }

    func go(to position: Int, animated requested: Bool) {
        guard position >= 0, position <= model.positions.count else { return }
        let animated = requested && !isInstant
        let readingForward = position > model.positionIndex
        let direction: UIPageViewController.NavigationDirection = (readingForward != reversedOrder) ? .forward : .reverse
        pageVC.setViewControllers(controllers(for: position), direction: direction, animated: animated) { [weak self] _ in
            self?.model.didShow(position: position)
        }
        if !animated { model.didShow(position: position) }
    }

    // MARK: Data source

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        guard let leaf = vc as? BookLeaf else { return nil }
        return neighbour(of: leaf, step: -1)
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        guard let leaf = vc as? BookLeaf else { return nil }
        return neighbour(of: leaf, step: 1)
    }

    private func neighbour(of leaf: BookLeaf, step: Int) -> UIViewController? {
        let target = leaf.order + step
        guard leaves.indices.contains(target) else { return nil }
        return makeLeaf(target)
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let leaf = pvc.viewControllers?.first as? BookLeaf else { return }
        model.didShow(position: leaf.position)
    }

    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        if model.controlsVisible { withAnimation(.easeOut(duration: 0.2)) { model.controlsVisible = false } }
    }

    // MARK: Taps

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let x = g.location(in: view).x / max(view.bounds.width, 1)
        if x < 0.28 {
            model.turn(forward: model.isRTL)
        } else if x > 0.72 {
            model.turn(forward: !model.isRTL)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { model.controlsVisible.toggle() }
        }
    }

    /// None: a swipe toward the spine of the book turns forward, like dragging the page.
    @objc private func handleSwipe(_ g: UISwipeGestureRecognizer) {
        let towardRight = g.direction == .right
        // A wide page or a zoomed one pans first; the swipe turns once it can't move further that way.
        guard !pageCanScroll(towardRight: towardRight) else { return }
        model.turn(forward: towardRight == model.isRTL)
    }

    /// Where the page on screen was scrolled to when the swipe started, before its own drag moved it.
    private var swipeStartX: CGFloat?

    private var currentPageScrollView: UIScrollView? {
        (pageVC.viewControllers?.first as? PageImageController)?.pageScrollView
    }

    /// The page on screen could still scroll the way the finger moved (toward the right shows its left part).
    private func pageCanScroll(towardRight: Bool) -> Bool {
        guard let sv = currentPageScrollView else { return false }
        let maxX = sv.contentSize.width - sv.bounds.width
        guard maxX > 1 else { return false }
        let x = swipeStartX ?? sv.contentOffset.x
        return towardRight ? x > 1 : x < maxX - 1
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // None: the swipe and the page's own pan both follow the finger.
        g is UISwipeGestureRecognizer && other.view is UIScrollView
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        // Wait for a page's double-tap zoom before treating a tap as a single tap.
        g is UITapGestureRecognizer && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g is UISwipeGestureRecognizer {
            // Swipes work everywhere, the end card too (back to the last page).
            swipeStartX = currentPageScrollView?.contentOffset.x
            return true
        }
        // Taps on the end card's buttons belong to the card.
        return !(touch.view is UIControl) && !(pageVC.viewControllers ?? []).contains { $0 is PositionedHost }
    }
}

final class PositionedHost: UIHostingController<AnyView>, BookLeaf {
    var position = 0
    var order = 0
}

/// The end card as a page of the book: it takes the next page's place. In a spread it fills the
/// next-page half and the last page stays on the other half, so the card never crosses the fold.
struct EndCardLeaf: View {
    let model: ReaderModel
    /// Only for a card split across both leaves of an open book (no longer used for spreads).
    let half: BookSlot.Half?
    let inBook: Bool
    /// Slide spreads: the last page, drawn beside the card.
    var lastPage: Int? = nil
    /// The last page is on screen beside the card.
    var besideLastPage = false

    var body: some View {
        if let half {
            GeometryReader { geo in
                EndCardView(model: model, inBook: inBook, besideLastPage: besideLastPage)
                    .frame(width: geo.size.width * 2, height: geo.size.height)
                    .offset(x: half == .right ? -geo.size.width : 0)
            }
            .clipped()
        } else if let lastPage {
            spread(lastPage: lastPage)
        } else {
            EndCardView(model: model, inBook: inBook, besideLastPage: besideLastPage)
        }
    }

    /// Right to left, the next page is on the left: card left, last page right. Left to right, the reverse.
    private func spread(lastPage: Int) -> some View {
        let page = EndLastPage(loader: model.loader, page: lastPage, maxPixel: model.pageMaxPixel,
                               alignment: model.isRTL ? .leading : .trailing,
                               background: Theme.readerBackground(model.settings.readerBackground))
        let card = EndCardView(model: model, inBook: true, besideLastPage: true)
        return GeometryReader { geo in
            let seam = PagedReaderController.spineX(model.foldX, in: geo.size.width) ?? geo.size.width / 2
            HStack(spacing: 0) {
                if model.isRTL {
                    card.frame(width: seam)
                    page.frame(width: geo.size.width - seam)
                } else {
                    page.frame(width: seam)
                    card.frame(width: geo.size.width - seam)
                }
            }
        }
    }
}

/// The page just read, beside the end card in a slid spread.
private struct EndLastPage: View {
    let loader: PageLoader?
    let page: Int
    let maxPixel: CGFloat
    let alignment: Alignment
    let background: Color
    @State private var image: UIImage?

    var body: some View {
        background
            .overlay(alignment: alignment) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: page) {
                image = await loader?.image(page, maxPixel: maxPixel)
            }
    }
}

/// One leaf of the reader: a zoomable page (or half of a wide one). Slide mode puts a whole
/// spread on one leaf.
final class PageImageController: UIViewController, UIScrollViewDelegate, BookLeaf {
    struct Piece: Equatable {
        var page: Int
        var half: BookSlot.Half?
    }
    /// `seam`: two pages meeting at the fold (or the middle), each on its own half.
    enum Alignment { case leading, center, trailing, seam }

    let position: Int
    let order: Int
    let pieces: [Piece]
    let alignment: Alignment
    private let model: ReaderModel
    private let scrollView = UIScrollView()
    private let content = UIView()
    private var imageViews: [UIImageView] = []
    private var interactions: [ImageAnalysisInteraction] = []
    private var analyzed = false
    private static let analyzer = ImageAnalyzer()
    /// A wide page alone on a narrow screen fits the height and pans from the reading edge.
    var allowsWidePan = false
    /// Double-tap switched a wide page to fit the width.
    private var fitsWidth = false
    private var panStartSet = false

    var pages: [Int] { pieces.map(\.page) }
    /// The None page turn checks it before a swipe turns the page.
    var pageScrollView: UIScrollView { scrollView }

    init(position: Int, order: Int, pieces: [Piece], alignment: Alignment, model: ReaderModel) {
        self.position = position
        self.order = order
        self.pieces = pieces
        self.alignment = alignment
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let bg = Theme.readerBackgroundUI(model.settings.readerBackground)
        view.backgroundColor = bg
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = bg
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        for _ in pieces {
            let iv = UIImageView()
            iv.contentMode = .scaleAspectFit
            iv.isUserInteractionEnabled = true
            content.addSubview(iv)
            imageViews.append(iv)
        }
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        loadImages()
    }

    private var maxPixel: CGFloat {
        guard let screen = view.window?.windowScene?.screen else { return model.pageMaxPixel }
        let pixels = max(screen.bounds.width, screen.bounds.height) * screen.scale
        if model.pageMaxPixel != pixels { model.pageMaxPixel = pixels }
        return pixels
    }

    private func loadImages() {
        guard let loader = model.loader else { return }
        for (k, piece) in pieces.enumerated() {
            if let img = loader.cached(piece.page, maxPixel: maxPixel) {
                imageViews[k].image = Self.crop(img, to: piece.half)
            }
        }
        layoutImages()
        Task { [weak self] in
            guard let self else { return }
            for (k, piece) in self.pieces.enumerated() where self.imageViews[k].image == nil {
                let img = await loader.image(piece.page, maxPixel: self.maxPixel)
                self.imageViews[k].image = img.map { Self.crop($0, to: piece.half) }
                self.layoutImages()
            }
        }
    }

    /// One half of a wide page, for the two leaves of an open book.
    private static func crop(_ image: UIImage, to half: BookSlot.Half?) -> UIImage {
        guard let half, let cg = image.cgImage else { return image }
        let w = cg.width / 2
        let rect = CGRect(x: half == .left ? 0 : cg.width - w, y: 0, width: w, height: cg.height)
        guard let part = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: part, scale: image.scale, orientation: image.imageOrientation)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scrollView.zoomScale == 1 { layoutImages() }
        reportPan()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        analyzeText()
        reportPan()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportPan()
    }

    /// Tells the reader which part of a wide page is on screen while it pans, for the map in the corner.
    private func reportPan() {
        guard allowsWidePan, pieces.count == 1, let image = imageViews.first?.image else { return }
        let page = pieces[0].page
        let bounds = scrollView.bounds.size
        let width = content.frame.width
        let isWide = image.size.width > image.size.height * 1.1
        var pan: ReaderModel.WidePan?
        if isWide, !fitsWidth, bounds.height > bounds.width, width > bounds.width + 1 {
            pan = ReaderModel.WidePan(start: max(0, scrollView.contentOffset.x) / width, length: bounds.width / width)
        }
        guard model.widePans[page] != pan else { return }
        // Not during layout: SwiftUI may be in the middle of an update.
        DispatchQueue.main.async { [model, pan] in
            if model.widePans[page] != pan { model.widePans[page] = pan }
        }
    }

    /// Fits the page (or the spread) in the leaf. In an open book a page leans toward the spine.
    private func layoutImages() {
        let bounds = scrollView.bounds.size
        content.frame = CGRect(origin: .zero, size: bounds)
        scrollView.contentSize = bounds
        guard bounds.width > 0, bounds.height > 0, !imageViews.isEmpty else { return }
        let aspects: [CGFloat] = imageViews.map { iv in
            guard let s = iv.image?.size, s.height > 0 else { return model.pageAspect }
            return s.width / s.height
        }
        if pansWide(aspects: aspects, in: bounds) {
            layoutWidePan(aspect: aspects[0], in: bounds)
            return
        }
        // Coming back from a panned wide page (double-tap to fit width), the old offset would keep
        // the page off screen, the right-to-left start most of all.
        if scrollView.zoomScale == 1 { scrollView.contentOffset = .zero }
        if alignment == .seam && aspects.count == 2 {
            layoutSeam(aspects: aspects, in: bounds)
            return
        }
        let total = aspects.reduce(0, +)
        let height = min(bounds.height, bounds.width / total)
        let width = height * total
        var x: CGFloat
        switch alignment {
        case .leading: x = 0
        case .center, .seam: x = (bounds.width - width) / 2
        case .trailing: x = bounds.width - width
        }
        let y = (bounds.height - height) / 2
        for (k, iv) in imageViews.enumerated() {
            let w = height * aspects[k]
            iv.frame = CGRect(x: x, y: y, width: w, height: height)
            x += w
        }
    }

    /// Two pages of a slid spread: the first ends and the second starts exactly at the fold, whatever
    /// their shapes, so the gutter lands on the crease.
    private func layoutSeam(aspects: [CGFloat], in bounds: CGSize) {
        let seam = PagedReaderController.spineX(model.foldX, in: bounds.width) ?? bounds.width / 2
        let left = max(seam, 1)
        let right = max(bounds.width - seam, 1)
        let height = min(bounds.height, left / max(aspects[0], 0.1), right / max(aspects[1], 0.1))
        let y = (bounds.height - height) / 2
        let w0 = height * aspects[0]
        let w1 = height * aspects[1]
        imageViews[0].frame = CGRect(x: seam - w0, y: y, width: w0, height: height)
        imageViews[1].frame = CGRect(x: seam, y: y, width: w1, height: height)
    }

    private func pansWide(aspects: [CGFloat], in bounds: CGSize) -> Bool {
        allowsWidePan && !fitsWidth && aspects.count == 1 && aspects[0] > 1.1 && bounds.height > bounds.width
    }

    /// Fit the height; the page starts at its reading edge (the right for right-to-left).
    private func layoutWidePan(aspect: CGFloat, in bounds: CGSize) {
        let width = (bounds.height * aspect).rounded()
        content.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.contentSize = content.frame.size
        imageViews[0].frame = content.bounds
        if !panStartSet {
            panStartSet = true
            scrollView.contentOffset = CGPoint(x: model.isRTL ? max(0, width - bounds.width) : 0, y: 0)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        let bounds = scrollView.bounds.size
        let isWidePage = allowsWidePan && imageViews.count == 1 && bounds.height > bounds.width
            && (imageViews[0].image.map { $0.size.width > $0.size.height * 1.1 } ?? false)
        if isWidePage && scrollView.zoomScale == 1 {
            // A wide page switches between fitting the height (and panning) and fitting the width.
            fitsWidth.toggle()
            panStartSet = false
            UIView.animate(withDuration: 0.25) { self.layoutImages() }
            reportPan()
            return
        }
        if scrollView.zoomScale > 1 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = g.location(in: content)
            let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    /// Live Text: long-press a speech bubble to select Japanese text, then Look Up or Translate.
    private func analyzeText() {
        guard model.settings.liveTextLookUp, !analyzed, ImageAnalyzer.isSupported else { return }
        analyzed = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self else { return }
            for iv in self.imageViews {
                guard let image = iv.image else { continue }
                var config = ImageAnalyzer.Configuration([.text])
                config.locales = ["ja-JP", "en-US"]
                guard let analysis = try? await Self.analyzer.analyze(image, configuration: config) else { continue }
                let interaction = ImageAnalysisInteraction()
                interaction.analysis = analysis
                interaction.preferredInteractionTypes = .textSelection
                iv.addInteraction(interaction)
                self.interactions.append(interaction)
            }
        }
    }
}
