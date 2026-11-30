import SwiftUI
import UIKit
import VisionKit

/// Page curl (or slide) through a volume with UIPageViewController.
///
/// Right to left: going forward reveals the page "before" in UIKit's terms, so the leaf lifts
/// from the left edge and turns toward the spine on the right, like a printed manga.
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
    }
}

final class PagedReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let model: ReaderModel
    let style: PageTurnStyle
    private var pageVC: UIPageViewController!

    init(model: ReaderModel, style: PageTurnStyle) {
        self.model = model
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.readerBackgroundUI(model.settings.readerBackground)
        pageVC = UIPageViewController(
            transitionStyle: style == .curl ? .pageCurl : .scroll,
            navigationOrientation: .horizontal,
            options: style == .curl ? [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)]
                                    : [.interPageSpacing: NSNumber(value: 12)]
        )
        pageVC.dataSource = self
        pageVC.delegate = self
        pageVC.isDoubleSided = false
        addChild(pageVC)
        pageVC.view.frame = view.bounds
        pageVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pageVC.view)
        pageVC.didMove(toParent: self)

        // Our own taps: edges turn pages in reading direction, the middle shows the controls.
        for g in pageVC.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)

        pageVC.setViewControllers([makePage(model.positionIndex)], direction: .forward, animated: false)
    }

    /// Shows the current position again, after pages were regrouped (portrait ↔ spreads).
    /// Deferred, because a page-curl controller puts back its own pages while it rotates.
    func reload() {
        guard isViewLoaded else { return }
        DispatchQueue.main.async { [weak self] in self?.showCurrentIfStale() }
    }

    /// Replaces the visible screen when it doesn't hold the pages of the current position.
    private func showCurrentIfStale() {
        let index = model.positionIndex
        let expected: [Int]? = model.positions[safe: index].map { model.isRTL ? $0.reversed() : $0 }
        let shown = pageVC.viewControllers?.first
        let stale: Bool
        if let page = shown as? PageImageController {
            stale = page.pages != expected
        } else if let host = shown as? PositionedHost {
            stale = host.position != index
        } else {
            stale = true
        }
        if stale {
            pageVC.setViewControllers([makePage(index)], direction: .forward, animated: false)
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.showCurrentIfStale() }
    }

    /// Page curl asks this on rotation. One controller per screen (a spread is one controller),
    /// so the spine stays at the edge and the current screen is set again for the new grouping.
    func pageViewController(_ pvc: UIPageViewController, spineLocationFor orientation: UIInterfaceOrientation) -> UIPageViewController.SpineLocation {
        pvc.setViewControllers([makePage(model.positionIndex)], direction: .forward, animated: false)
        pvc.isDoubleSided = false
        return .min
    }

    func go(to position: Int, animated: Bool) {
        guard position >= 0, position <= model.positions.count else { return }
        let forward = position > model.positionIndex
        let direction: UIPageViewController.NavigationDirection = (forward != model.isRTL) ? .forward : .reverse
        pageVC.setViewControllers([makePage(position)], direction: direction, animated: animated) { [weak self] _ in
            self?.model.didShow(position: position)
        }
        if !animated { model.didShow(position: position) }
    }

    func makePage(_ position: Int) -> UIViewController {
        if position >= model.positions.count {
            let host = PositionedHost(rootView: AnyView(EndCardView(model: model)))
            host.position = position
            host.view.backgroundColor = .black
            return host
        }
        let pages = model.positions[position]
        return PageImageController(position: position, pages: model.isRTL ? pages.reversed() : pages, model: model)
    }

    private func position(of vc: UIViewController) -> Int? {
        (vc as? PageImageController)?.position ?? (vc as? PositionedHost)?.position
    }

    // MARK: Data source

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        guard let p = position(of: vc) else { return nil }
        return neighbour(p, forward: model.isRTL)
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        guard let p = position(of: vc) else { return nil }
        return neighbour(p, forward: !model.isRTL)
    }

    private func neighbour(_ p: Int, forward: Bool) -> UIViewController? {
        let target = p + (forward ? 1 : -1)
        guard target >= 0, target <= model.positions.count else { return nil }
        return makePage(target)
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let vc = pvc.viewControllers?.first, let p = position(of: vc) else { return }
        model.didShow(position: p)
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

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        // Wait for a page's double-tap zoom before treating a tap as a single tap.
        (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Taps on the end card's buttons belong to the card.
        !(touch.view is UIControl) && !(pageVC.viewControllers?.first is PositionedHost)
    }
}

final class PositionedHost: UIHostingController<AnyView> {
    var position = 0
}

/// One screen of the reader: a zoomable page, or two side by side in a spread.
final class PageImageController: UIViewController, UIScrollViewDelegate {
    let position: Int
    let pages: [Int]
    private let model: ReaderModel
    private let scrollView = UIScrollView()
    private let content = UIView()
    private var imageViews: [UIImageView] = []
    private var interactions: [ImageAnalysisInteraction] = []
    private var analyzed = false
    private static let analyzer = ImageAnalyzer()

    init(position: Int, pages: [Int], model: ReaderModel) {
        self.position = position
        self.pages = pages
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
        for _ in pages {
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
        for (k, page) in pages.enumerated() {
            if let img = loader.cached(page, maxPixel: maxPixel) {
                imageViews[k].image = img
            }
        }
        layoutImages()
        Task { [weak self] in
            guard let self else { return }
            for (k, page) in self.pages.enumerated() where self.imageViews[k].image == nil {
                let img = await loader.image(page, maxPixel: self.maxPixel)
                self.imageViews[k].image = img
                self.layoutImages()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scrollView.zoomScale == 1 { layoutImages() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        analyzeText()
    }

    /// Lays the page (or the spread) out to fit the screen, centred.
    private func layoutImages() {
        let bounds = scrollView.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let aspects: [CGFloat] = imageViews.map { iv in
            guard let s = iv.image?.size, s.height > 0 else { return 0.7 }
            return s.width / s.height
        }
        let total = aspects.reduce(0, +)
        let height = min(bounds.height, bounds.width / total)
        let width = height * total
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        var x = (bounds.width - width) / 2
        let y = (bounds.height - height) / 2
        for (k, iv) in imageViews.enumerated() {
            let w = height * aspects[k]
            iv.frame = CGRect(x: x, y: y, width: w, height: height)
            x += w
        }
        scrollView.contentSize = bounds
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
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
