import SwiftUI

/// Pages, chapters and bookmarks. The grid runs right to left for manga.
struct PageGridSheet: View {
    @Bindable var model: ReaderModel
    @Environment(\.dismiss) private var dismiss

    enum Tab: Hashable { case pages, chapters, bookmarks }
    @State private var tab: Tab = .pages

    private struct PageGroup: Identifiable {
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 76), spacing: 10)] }

    private var pagesGrid: some View {
        LazyVGrid(columns: columns, spacing: 14, pinnedViews: [.sectionHeaders]) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.pages, id: \.self) { page in
                        thumb(page).id(page)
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
                    model.jump(toPage: group.id)
                    dismiss()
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
                    ForEach(model.volume.bookmarks, id: \.self) { page in thumb(page) }
                }
                .padding(.horizontal, 16)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
            }
        }
    }

    private func thumb(_ page: Int) -> some View {
        let isCurrent = page == model.currentPage
        let marked = model.volume.bookmarks.contains(page)
        return Button {
            model.jump(toPage: page)
            dismiss()
        } label: {
            VStack(spacing: 4) {
                PageThumb(loader: model.loader, page: page)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.readerAccent, lineWidth: isCurrent ? 2.5 : 0))
                    .overlay(alignment: .topTrailing) {
                        if marked {
                            Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Theme.readerAccent).padding(4)
                        }
                    }
                Text("\(page + 1)").font(.caption2.weight(isCurrent ? .bold : .regular)).monospacedDigit()
                    .foregroundStyle(isCurrent ? Theme.readerAccent : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(page + 1)\(marked ? ", bookmarked" : "")\(isCurrent ? ", current page" : "")")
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

/// "Aa": direction, page turn, background, and reading mode.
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
                    Toggle("Long Strip (Webtoon)", isOn: Binding(
                        get: { model.series?.isStrip ?? false },
                        set: { value in
                            guard let series = model.series else { return }
                            series.isStrip = value
                            try? model.context.save()
                            model.home?.changed(series)
                        }
                    ))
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
}
