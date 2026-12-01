import SwiftData
import SwiftUI

/// Full-screen reader. Always dark; the page fits the width in portrait, and turning the
/// iPhone sideways shows two-page spreads.
struct ReaderView: View {
    let volume: Volume
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(SyncService.self) private var sync
    @Environment(AniListAccount.self) private var account
    @Environment(HomeServerService.self) private var home
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var model: ReaderModel?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.readerBackground(settings.readerBackground).ignoresSafeArea()
                if let model {
                    ReaderContent(model: model)
                        .onChange(of: geo.size, initial: true) { _, size in
                            model.setLandscape(size.width > size.height)
                        }
                } else {
                    ProgressView().tint(.white)
                }
            }
            .overlay(alignment: .top) {
                if let jump = home.jump, jump.volumeID == volume.id, let model, model.loader != nil {
                    GoThereBanner(jump: jump) {
                        model.jump(toPage: jump.page)
                        home.jump = nil
                    } dismiss: {
                        home.jump = nil
                    }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: home.jump)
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
}

private struct ReaderContent: View {
    @Bindable var model: ReaderModel
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            if let error = model.loadError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(error).multilineTextAlignment(.center)
                    Button("Close") { model.router.readingVolume = nil }
                        .buttonStyle(.glass)
                }
                .foregroundStyle(.white)
                .padding(40)
            } else if model.loader != nil {
                if model.isStrip {
                    StripReader(model: model)
                } else {
                    PagedReader(model: model, style: settings.pageTurn)
                        // A new controller for each layout: the page curl's spine can't move once it's built.
                        .id("\(settings.pageTurn.rawValue)-\(settings.readingDirection.rawValue)-\(model.isLandscape)")
                        .ignoresSafeArea()
                }
                ReaderControls(model: model)
                    .opacity(model.controlsVisible && !model.atEnd ? 1 : 0)
                    .allowsHitTesting(model.controlsVisible && !model.atEnd)
            } else {
                ProgressView().tint(.white)
            }
        }
        .statusBarHidden(!model.controlsVisible)
        .persistentSystemOverlays(model.controlsVisible ? .automatic : .hidden)
        .sheet(isPresented: $model.showGrid) {
            PageGridSheet(model: model)
        }
        .sheet(isPresented: $model.showSettings) {
            ReaderSettingsSheet(model: model)
        }
    }
}

/// Top bar (close, title, bookmark) and bottom bar (pages, scrubber, reading settings).
struct ReaderControls: View {
    @Bindable var model: ReaderModel
    @State private var scrubValue: Double?

    var body: some View {
        VStack {
            HStack(spacing: 10) {
                Button {
                    model.router.readingVolume = nil
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("Close reader")
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    Text("\(model.title) · \(model.volume.label)").font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    if let chapter = model.chapterTitle {
                        Text(chapter).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: Capsule())
                Spacer(minLength: 0)
                Button {
                    model.toggleBookmark()
                } label: {
                    Image(systemName: model.isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(model.isBookmarked ? Theme.readerAccent : .white)
                        .frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(model.isBookmarked ? "Remove bookmark" : "Add bookmark")
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            Spacer()

            if let v = scrubValue, let loader = model.loader {
                ScrubPreview(loader: loader, page: page(for: v))
                    .transition(.opacity)
            }

            if model.isStrip {
                // Long strips scroll on their own (no scrubber), but Reading Settings must stay reachable
                // so Long Strip can be turned off again.
                HStack {
                    Spacer()
                    settingsButton
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            } else {
                HStack(spacing: 10) {
                    Button {
                        model.showGrid = true
                    } label: {
                        Image(systemName: "square.grid.2x2").font(.system(size: 18, weight: .medium)).frame(width: 50, height: 50)
                    }
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("Pages and chapters")

                    VStack(spacing: 10) {
                        HStack {
                            Label(model.isLandscape ? "Spreads" : "Turn sideways for spreads", systemImage: "book.pages")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\((scrubValue.map { page(for: $0) } ?? model.currentPage) + 1) / \(model.pageCount)")
                                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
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
                    .padding(.horizontal, 16)
                    .padding(.top, 11)
                    .padding(.bottom, 13)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))

                    settingsButton
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.15), value: scrubValue != nil)
    }

    private var settingsButton: some View {
        Button {
            model.showSettings = true
        } label: {
            Image(systemName: "textformat.size").font(.system(size: 18, weight: .medium)).frame(width: 50, height: 50)
        }
        .glassEffect(.regular.interactive(), in: Circle())
        .accessibilityLabel("Reading settings")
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

private struct ScrubPreview: View {
    let loader: PageLoader
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.white.opacity(0.1))
                }
            }
            .frame(width: 70, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text("\(page + 1)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .padding(5)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, 8)
        .task(id: page) {
            image = await loader.image(page, maxPixel: 240)
        }
    }
}

/// "You're on p. 112 on iPad · Go There": progress moved on another device while this one is open.
private struct GoThereBanner: View {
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
                Image(systemName: "xmark").font(.caption.weight(.bold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Stay Here")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 16)
        .foregroundStyle(.white)
        .task {
            try? await Task.sleep(for: .seconds(12))
            dismiss()
        }
    }
}
