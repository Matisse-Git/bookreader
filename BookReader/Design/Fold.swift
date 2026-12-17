import Observation
import SwiftUI

/// iPhone Duo support shared by every screen.
///
/// The system already moves the tab bar and toolbars into the trailing column on the Duo (outer screen,
/// and the inner screen in landscape), because the app uses TabView, NavigationStack and `.toolbar`.
/// What it can't know is where our own content should split. These helpers put two panes on either side
/// of the fold, keep things off the crease, and tell the reader when the device is half open.
enum Fold {
    /// Space kept clear on each side of the crease. The design's 24 pt keep-out band, split in two.
    static let gutter: CGFloat = 12

    /// Where the fold runs, as an x position in `proxy`'s own coordinates, when it runs top to bottom
    /// through the view. Uses the system's reserved region on the Duo (active when half open, inactive
    /// when flat); on a device without a hinge, the middle of the window stands in for it so an iPad
    /// in landscape gets the same two halves.
    static func x(in proxy: GeometryProxy, windowWidth: CGFloat) -> CGFloat? {
        let regions = proxy.reservedRegions(kind: .division, options: .includeInactive)
        if let fold = regions.first(where: { $0.frame.height > $0.frame.width }) {
            return fold.frame.midX
        }
        // The fold runs across: the inner screen in portrait keeps one column.
        if regions.contains(where: { $0.frame.width > $0.frame.height }) { return nil }
        guard windowWidth > 0 else { return nil }
        return windowWidth / 2 - proxy.frame(in: .global).minX
    }

    /// Where two panes meet, for `FoldSplit` and `FoldReader`, or nil for a single column.
    static func splitX(in proxy: GeometryProxy, windowSize: CGSize) -> CGFloat? {
        // Landscape is judged on the whole window, not this view: the view's height changes with the
        // large or inline title, which the split itself picks, so the layout could flip back and forth.
        let window = windowSize.width > 0 && windowSize.height > 0 ? windowSize : proxy.size
        guard window.width > window.height else { return nil }
        // Without a hinge, only a window with room for two panes splits at its middle (600 pt, as in
        // ReaderLayout.isWideWindow and OrientationLock.isWide). A regular iPhone left sideways, say on
        // the way back from the reader, keeps its single column and its scroll position.
        if proxy.reservedRegions(kind: .division, options: .includeInactive).isEmpty,
           min(window.width, window.height) < 600 {
            return nil
        }
        return x(in: proxy, windowWidth: windowSize.width)
    }

    /// Launch with -foldDebug to print what the split sees, for checking the layout on CI screenshots.
    static let showsDebug = ProcessInfo.processInfo.arguments.contains("-foldDebug")

    static func debugDescription(_ proxy: GeometryProxy, windowSize: CGSize) -> String {
        func r(_ rect: CGRect) -> String {
            "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
        }
        let regions = proxy.reservedRegions(kind: .division, options: .includeInactive)
            .map { "\(r($0.frame))\($0.isActive ? " on" : " off")" }
            .joined(separator: "; ")
        let fold = x(in: proxy, windowWidth: windowSize.width).map { "\(Int($0))" } ?? "nil"
        return "view \(r(proxy.frame(in: .global))) window \(Int(windowSize.width))x\(Int(windowSize.height)) fold \(fold) div [\(regions)]"
    }

    /// True when the fold runs across the view and the device is half open (tabletop): content belongs
    /// above the fold and controls below it.
    static func horizontalFold(in proxy: GeometryProxy) -> CGRect? {
        proxy.reservedRegions(kind: .division)
            .first(where: { $0.isActive && $0.frame.width > $0.frame.height })?
            .frame
    }
}

/// The Duo's hinge, for the few places that change with the pose rather than the size
/// (the reader's tabletop layout and an "unfold" hint on the outer screen).
@MainActor
@Observable
final class FoldState {
    /// The device folds (iPhone Duo). Stays false on every other iPhone and on iPad.
    var hasHinge = false
    /// Half open like a book or a laptop: the fold divides the inner screen.
    var isPartiallyOpen = false
    /// Closed: the app is on the outer screen.
    var isClosed = false

    func update(_ context: DeviceHingeContext) {
        hasHinge = context.hinge != nil
        isPartiallyOpen = context.hinge?.status == .partiallyOpen
        isClosed = context.hinge?.status == .closed
    }
}

private struct WindowSizeKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

extension EnvironmentValues {
    /// The whole window, safe areas included. Set once by the shell; used to find the middle of the
    /// screen on devices without a hinge.
    var windowSize: CGSize {
        get { self[WindowSizeKey.self] }
        set { self[WindowSizeKey.self] = newValue }
    }
}

/// Two panes that meet at the fold on the Duo's open inner screen (and in the middle of a landscape
/// iPad), and a single column everywhere else: the outer screen, the inner screen in portrait, iPhone.
///
/// The split follows the fold, not the middle of the content area. The bar column on the trailing edge
/// only narrows the trailing pane, so the leading pane is exactly the left half of the screen, as in the
/// design's 445 pt halves, and nothing sits in the band over the crease.
struct FoldSplit<Leading: View, Trailing: View, Single: View>: View {
    /// Below this width either pane would be too cramped, so the single column is used instead.
    var minimumPaneWidth: CGFloat = 300
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var single: () -> Single

    @Environment(\.windowSize) private var windowSize

    var body: some View {
        GeometryReader { proxy in
            if let split = split(proxy) {
                HStack(spacing: 0) {
                    leading()
                        .frame(width: split.leading)
                        .frame(maxHeight: .infinity, alignment: .top)
                    Color.clear
                        .frame(width: Fold.gutter * 2)
                        .accessibilityHidden(true)
                    trailing()
                        .frame(width: split.trailing)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            } else {
                single()
            }
        }
        .overlay(alignment: .bottomLeading) {
            if Fold.showsDebug {
                GeometryReader { proxy in
                    Text(Fold.debugDescription(proxy, windowSize: windowSize))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.yellow)
                        .padding(4)
                        .background(.black.opacity(0.8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .accessibilityIdentifier("fold.debug")
                }
            }
        }
    }

    private func split(_ proxy: GeometryProxy) -> (leading: CGFloat, trailing: CGFloat)? {
        let size = proxy.size
        guard let foldX = Fold.splitX(in: proxy, windowSize: windowSize) else { return nil }
        let leading = foldX - Fold.gutter
        let trailing = size.width - foldX - Fold.gutter
        guard leading >= minimumPaneWidth, trailing >= minimumPaneWidth else { return nil }
        return (leading, trailing)
    }
}

extension FoldSplit where Single == EmptyView {
    /// For screens that are always two panes when there's room and have no single-column form of their own.
    init(minimumPaneWidth: CGFloat = 300, @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(minimumPaneWidth: minimumPaneWidth, leading: leading, trailing: trailing, single: { EmptyView() })
    }
}

/// Tells a view whether it currently has two panes, without laying them out: for screens that only
/// need to tweak something (an even column count, a banner kept to one half) on the open inner screen.
struct FoldReader<Content: View>: View {
    var minimumPaneWidth: CGFloat = 300
    @ViewBuilder var content: (_ isSplit: Bool) -> Content

    @Environment(\.windowSize) private var windowSize

    var body: some View {
        GeometryReader { proxy in
            content(isSplit(proxy))
        }
    }

    private func isSplit(_ proxy: GeometryProxy) -> Bool {
        let size = proxy.size
        guard let foldX = Fold.splitX(in: proxy, windowSize: windowSize) else { return false }
        return foldX - Fold.gutter >= minimumPaneWidth && size.width - foldX - Fold.gutter >= minimumPaneWidth
    }
}

extension View {
    /// Sheets sit in the trailing position on the Duo's inner screen, so their Close and confirm buttons
    /// join the bar column; elsewhere the system's usual placement applies.
    func trailingSheet() -> some View {
        presentationPlacement(.trailing)
    }
}
