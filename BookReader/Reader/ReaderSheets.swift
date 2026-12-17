import SwiftUI

/// Pages, chapters and bookmarks. The grid runs right to left for manga.
///
/// On the open inner screen of the iPhone Duo (and a landscape iPad) it fills the screen as two panes
/// that meet at the fold: chapters on the left, the pages as spreads on the right. Elsewhere it's one
/// column with Pages, Chapters and Bookmarks.
struct PageGridSheet: View {
    @Bindable var model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Tab: Hashable { case pages, chapters, bookmarks }
    @State private var tab: Tab = .pages

    struct PageGroup: Identifiable {
        var title: String
        var pages: [Int]
        var id: Int { pages.first ?? 0 }
    }

    private var groups: [PageGroup] {
        let count = model.pageCount
        if model.chapters.isEmpty {
            return stride(from: 0, to: count, by: 40).map { start in
                let end = min(count, start + 40)
                return PageGroup(title: "Pages \(start + 1)–\(end)", pages: Array(start..<end))
            }
        }
        return model.chapters.enumerated().map { i, ch in
            let end = i + 1 < model.chapters.count ? model.chapters[i + 1].startPage : count
            return PageGroup(title: ch.title, pages: Array(ch.startPage..<max(ch.startPage, end)))
        }
    }

    var body: some View {
        NavigationStack {
            FoldSplit {
                PageGridChapters(model: model, groups: groups) { page in
                    open(page)
                }
            } trailing: {
                PageGridSpreads(model: model, groups: groups, showsBookmarks: splitShowsBookmarks) { page in
                    open(page)
                }
            } single: {
                singleColumn
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func open(_ page: Int) {
        model.jump(toPage: page)
        dismiss()
    }

    /// In two panes Chapters has its own pane, so the switch is Pages | Bookmarks.
    private var splitShowsBookmarks: Binding<Bool> {
        Binding(get: { tab == .bookmarks }, set: { tab = $0 ? .bookmarks : .pages })
    }

    // MARK: One column (iPhone, the Duo's outer screen, the inner screen in portrait)

    private var singleColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                switch tab {
                case .pages: pagesGrid
                case .chapters: chaptersList
                case .bookmarks: bookmarksGrid
                }
            }
            .onAppear {
                if tab == .pages { proxy.scrollTo(model.currentPage, anchor: .center) }
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("Show", selection: $tab) {
                Text("Pages").tag(Tab.pages)
                Text("Chapters").tag(Tab.chapters)
                Text("Bookmarks · \(model.volume.bookmarks.count)").tag(Tab.bookmarks)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .navigationTitle("\(model.title) · \(model.volume.label)")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Narrow screens get four even columns, so every row is the same; wider sheets fit as many as there's room for.
    private var columns: [GridItem] {
        if sizeClass == .compact {
            return Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
        }
        return [GridItem(.adaptive(minimum: 76), spacing: 10)]
    }

    private var pagesGrid: some View {
        LazyVGrid(columns: columns, spacing: 14, pinnedViews: [.sectionHeaders]) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.pages, id: \.self) { page in
                        PageGridThumb(model: model, pages: [page]) { open(page) }
                            .id(page)
                    }
                } header: {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: model.isRTL ? .trailing : .leading)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                        .background(.bar)
                }
            }
        }
        .padding(.horizontal, 16)
        .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
    }

    private var chaptersList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if groups.isEmpty { Text("No chapters").foregroundStyle(.secondary).padding() }
            ForEach(groups) { group in
                Button {
                    open(group.id)
                } label: {
                    HStack {
                        Text(group.title).foregroundStyle(.primary)
                        Spacer()
                        Text("p. \(group.id + 1)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                Divider().padding(.leading, 20)
            }
        }
    }

    private var bookmarksGrid: some View {
        Group {
            if model.volume.bookmarks.isEmpty {
                ContentUnavailableView("No Bookmarks", systemImage: "bookmark", description: Text("Tap the bookmark in the reader to mark a page."))
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.volume.bookmarks, id: \.self) { page in
                        PageGridThumb(model: model, pages: [page]) { open(page) }
                    }
                }
                .padding(.horizontal, 16)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
            }
        }
    }
}

/// The left pane on the open inner screen: every chapter, with what's read and where you are.
private struct PageGridChapters: View {
    let model: ReaderModel
    let groups: [PageGridSheet.PageGroup]
    let open: (Int) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.title) · \(model.volume.label)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: 42, alignment: .leading)
                Text("Chapters")
                    .font(.system(size: 26, weight: .heavy))
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
                if groups.isEmpty {
                    Text("No chapters").foregroundStyle(.secondary).padding(.vertical, 12)
                }
                ForEach(groups) { group in
                    row(group)
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 24)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private func row(_ group: PageGridSheet.PageGroup) -> some View {
        let current = model.currentPage
        let isCurrent = group.pages.contains(current)
        let isRead = (group.pages.last ?? 0) < current || model.volume.isFinished
        return Button {
            open(group.id)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if isCurrent {
                        Circle().fill(Theme.readerAccent).frame(width: 9, height: 9)
                    } else if isRead {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.title)
                        .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Theme.readerAccent : .primary)
                        .lineLimit(1)
                    Text(status(isCurrent: isCurrent, isRead: isRead, current: current))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text("p. \(group.id + 1)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .frame(height: 54)
            .background(isCurrent ? Theme.readerAccent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func status(isCurrent: Bool, isRead: Bool, current: Int) -> String {
        if isCurrent { return "Reading · p. \(current + 1)" }
        return isRead ? "Read" : "Unread"
    }
}

/// The right pane on the open inner screen: spreads (or bookmarks), three to a row, right to left.
private struct PageGridSpreads: View {
    let model: ReaderModel
    let groups: [PageGridSheet.PageGroup]
    @Binding var showsBookmarks: Bool
    let open: (Int) -> Void

    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 14), count: 3) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    picker
                    if showsBookmarks {
                        bookmarks
                    } else {
                        spreads
                    }
                }
                .padding(.leading, 24)
                .padding(.trailing, 16)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                proxy.scrollTo(spreadID(containing: model.currentPage), anchor: .center)
            }
        }
    }

    private var picker: some View {
        Picker("Show", selection: $showsBookmarks) {
            Text("Pages").tag(false)
            Text("Bookmarks · \(model.volume.bookmarks.count)").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 240)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .trailing)
    }

    /// Pages paired as the open book pairs them, whatever the reader shows right now.
    private var allSpreads: [[Int]] { model.pairing(spreads: true) }

    private func spreadID(containing page: Int) -> Int {
        allSpreads.first { $0.contains(page) }?.first ?? page
    }

    private var spreads: some View {
        let pairs = allSpreads
        return LazyVGrid(columns: columns, spacing: 14, pinnedViews: [.sectionHeaders]) {
            ForEach(groups) { group in
                Section {
                    ForEach(pairs.filter { group.pages.contains($0.first ?? -1) }, id: \.self) { pages in
                        PageGridThumb(model: model, pages: pages) { open(pages.first ?? 0) }
                            .id(pages.first ?? 0)
                    }
                } header: {
                    header(group)
                }
            }
        }
        .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
    }

    private func header(_ group: PageGridSheet.PageGroup) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Pages \((group.pages.first ?? 0) + 1)–\((group.pages.last ?? 0) + 1)")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(group.title)
                .font(.system(size: 17, weight: .bold))
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background(Color(red: 0.067, green: 0.067, blue: 0.075))
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private var bookmarks: some View {
        if model.volume.bookmarks.isEmpty {
            ContentUnavailableView("No Bookmarks", systemImage: "bookmark", description: Text("Tap the bookmark in the reader to mark a page."))
                .padding(.top, 40)
        } else {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(model.volume.bookmarks, id: \.self) { page in
                    PageGridThumb(model: model, pages: [page]) { open(page) }
                }
            }
            .padding(.top, 14)
            .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
        }
    }
}

/// A page, or a spread of two, with its number. The current one is ringed in the accent.
private struct PageGridThumb: View {
    let model: ReaderModel
    let pages: [Int]
    let action: () -> Void

    var body: some View {
        let current = model.currentPage
        let isCurrent = pages.contains(current)
        let marked = pages.contains { model.volume.bookmarks.contains($0) }
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 1) {
                    ForEach(pages, id: \.self) { page in
                        PageThumb(loader: model.loader, page: page)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.readerAccent, lineWidth: isCurrent ? 2.5 : 0))
                .overlay(alignment: .topTrailing) {
                    if marked {
                        Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Theme.readerAccent).padding(4)
                    }
                }
                Text(label)
                    .font(.caption2.weight(isCurrent ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? Theme.readerAccent : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(pages.count > 1 ? "Pages" : "Page") \(label)\(marked ? ", bookmarked" : "")\(isCurrent ? ", current page" : "")")
    }

    private var label: String {
        guard let first = pages.min(), let last = pages.max(), first != last else { return "\((pages.first ?? 0) + 1)" }
        return "\(first + 1)–\(last + 1)"
    }
}

struct PageThumb: View {
    let loader: PageLoader?
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        Color.white.opacity(0.08)
            .aspectRatio(0.7, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: page) {
                image = await loader?.image(page, maxPixel: 260)
            }
    }
}

/// How pages run: right to left, left to right, or top to bottom as a long strip.
private enum ReadingMode: Hashable {
    case rightToLeft, leftToRight, vertical
}

/// "Aa" in the bar column on the open inner screen: a popover with the design's compact controls.
/// Layout, Shift Pairing and Long Strip are remembered for the series.
struct ReaderSettingsPanel: View {
    let model: ReaderModel
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 14) {
            section("Reading Mode") {
                Picker("Reading Mode", selection: readingMode(settings)) {
                    Text("Right → Left").tag(ReadingMode.rightToLeft)
                    Text("Left → Right").tag(ReadingMode.leftToRight)
                    Text("Vertical").tag(ReadingMode.vertical)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            section("Layout") {
                Picker("Layout", selection: layout) {
                    ForEach(PageLayout.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(model.isStrip)
            }
            section("Page Turn") {
                Picker("Page Turn", selection: $settings.pageTurn) {
                    ForEach(PageTurnStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(model.isStrip)
            }
            section("Background") {
                BackgroundChoices(selection: $settings.readerBackground)
            }
            Divider()
            Toggle(isOn: shiftsPairing) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shift Pairing by One Page").font(.system(size: 14))
                    Text("Fixes spreads split across the fold").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            .disabled(model.isStrip)
            Label("Remembered for \(model.title)", systemImage: "checkmark")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(width: 312)
        .preferredColorScheme(.dark)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
            content()
        }
    }

    private func readingMode(_ settings: AppSettings) -> Binding<ReadingMode> {
        Binding(get: {
            if model.isStrip { return .vertical }
            return settings.readingDirection == .rightToLeft ? .rightToLeft : .leftToRight
        }, set: { mode in
            switch mode {
            case .vertical:
                model.setStrip(true)
            case .rightToLeft:
                settings.readingDirection = .rightToLeft
                model.setStrip(false)
            case .leftToRight:
                settings.readingDirection = .leftToRight
                model.setStrip(false)
            }
        })
    }

    private var layout: Binding<PageLayout> {
        Binding(get: { model.pageLayout }, set: { model.setPageLayout($0) })
    }

    private var shiftsPairing: Binding<Bool> {
        Binding(get: { model.shiftsPairing }, set: { model.setShiftsPairing($0) })
    }
}

/// The four reader backgrounds as named swatches.
private struct BackgroundChoices: View {
    @Binding var selection: ReaderBackground

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ReaderBackground.allCases) { bg in
                Button {
                    selection = bg
                } label: {
                    VStack(spacing: 5) {
                        Circle()
                            .fill(Theme.readerBackground(bg))
                            .frame(width: 34, height: 34)
                            .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                            .overlay(Circle().strokeBorder(Theme.readerAccent, lineWidth: selection == bg ? 2 : 0).padding(-4))
                        Text(bg.label)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(bg.label)
                .accessibilityAddTraits(selection == bg ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Background")
    }
}

/// "Aa" as a sheet (iPhone, the Duo's outer screen, the inner screen in portrait): direction, page turn,
/// layout, background, and reading mode.
struct ReaderSettingsSheet: View {
    @Bindable var model: ReaderModel
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                Section {
                    Picker("Reading Direction", selection: $settings.readingDirection) {
                        ForEach(ReadingDirection.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Page Turn", selection: $settings.pageTurn) {
                        ForEach(PageTurnStyle.allCases) { Text($0.label).tag($0) }
                    }
                    HStack {
                        Text("Background")
                        Spacer()
                        BackgroundSwatches(selection: $settings.readerBackground)
                    }
                }
                Section {
                    Picker("Layout", selection: layout) {
                        ForEach(PageLayout.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Shift Pairing by One Page", isOn: shiftsPairing)
                } footer: {
                    Text("Auto shows two pages side by side when the screen is wider than tall. Shift the pairing if spreads are split across the middle. Remembered for \(model.title).")
                }
                .disabled(model.isStrip)
                Section {
                    Toggle("Long Strip (Webtoon)", isOn: longStrip)
                } footer: {
                    Text("Long strips scroll top to bottom at full width. BookReader turns this on by itself for very tall pages.")
                }
                Section {
                    Toggle("Keep Screen Awake", isOn: $settings.keepScreenAwake)
                    Toggle("Look Up Text on Pages", isOn: $settings.liveTextLookUp)
                } footer: {
                    Text("Long-press a speech bubble to select its text, then choose Look Up or Translate. Text is read on this iPhone.")
                }
            }
            .navigationTitle("Reading Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private var layout: Binding<PageLayout> {
        Binding(get: { model.pageLayout }, set: { model.setPageLayout($0) })
    }

    private var shiftsPairing: Binding<Bool> {
        Binding(get: { model.shiftsPairing }, set: { model.setShiftsPairing($0) })
    }

    private var longStrip: Binding<Bool> {
        Binding(get: { model.isStrip }, set: { model.setStrip($0) })
    }
}
