import SwiftData
import SwiftUI

/// iPad (and later the iPhone Duo's inner screen): the screens fill the page and a slim navigation
/// column runs down the trailing edge, so nothing sits over the top of a cover wall.
struct ColumnShell: View {
    @Environment(AppRouter.self) private var router
    @Query(filter: #Predicate<Series> { $0.matchStateRaw == "needsReview" }) private var reviewSeries: [Series]

    var body: some View {
        @Bindable var router = router
        HStack(spacing: 0) {
            ZStack {
                // Each tab keeps its own stack, like the tab bar does on iPhone.
                stack(.library) {
                    NavigationStack(path: $router.libraryPath) { LibraryView().seriesDestinations() }
                }
                stack(.readingNow) {
                    NavigationStack(path: $router.readingNowPath) { ReadingNowView().seriesDestinations() }
                }
                stack(.review) {
                    NavigationStack { NeedsReviewView() }
                }
                stack(.search) {
                    NavigationStack(path: $router.searchPath) { SearchView().seriesDestinations() }
                }
                stack(.settings) {
                    NavigationStack { SettingsView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            NavColumn(reviewCount: reviewSeries.count)
        }
        .appSheets()
    }

    /// Keeps every tab alive (scroll position, pushed screens) and shows only the chosen one.
    private func stack<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .opacity(router.tab == tab ? 1 : 0)
            .allowsHitTesting(router.tab == tab)
            .accessibilityHidden(router.tab != tab)
    }
}

private struct NavColumn: View {
    var reviewCount: Int
    @Environment(AppRouter.self) private var router

    private struct Item: Identifiable {
        var tab: AppTab
        var title: String
        var icon: String
        var id: AppTab { tab }
    }

    private let items: [Item] = [
        Item(tab: .library, title: "Library", icon: "books.vertical"),
        Item(tab: .readingNow, title: "Reading Now", icon: "book"),
        Item(tab: .review, title: "Needs Review", icon: "questionmark.circle"),
        Item(tab: .settings, title: "Settings", icon: "gearshape"),
    ]

    var body: some View {
        VStack(spacing: 6) {
            button(Item(tab: .search, title: "Search", icon: "magnifyingglass"))
            Divider().frame(width: 36).padding(.vertical, 6)
            ForEach(items) { button($0) }
            Spacer()
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .frame(width: 80)
        .frame(maxHeight: .infinity)
        .background(Theme.groupedBackground)
        .overlay(alignment: .leading) {
            Rectangle().fill(.primary.opacity(0.08)).frame(width: 0.5)
        }
    }

    private func button(_ item: Item) -> some View {
        let selected = router.tab == item.tab
        return Button {
            if router.tab == item.tab {
                // Tapping the current tab goes back to its first screen, like the tab bar.
                switch item.tab {
                case .library: router.libraryPath = NavigationPath()
                case .readingNow: router.readingNowPath = NavigationPath()
                case .search: router.searchPath = NavigationPath()
                default: break
                }
            }
            router.tab = item.tab
        } label: {
            VStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.system(size: 20, weight: .medium))
                    .symbolVariant(selected && item.tab != .search ? .fill : .none)
                    .frame(width: 50, height: 40)
                    .background {
                        if selected {
                            Capsule().fill(Theme.accent.opacity(0.16))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if item.tab == .review && reviewCount > 0 {
                            Text("\(reviewCount)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Color.red, in: Capsule())
                                .offset(x: 4, y: -2)
                        }
                    }
                Text(item.title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(selected ? Theme.accent : .secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
