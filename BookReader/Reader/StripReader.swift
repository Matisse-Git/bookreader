import SwiftUI

/// Long strips (webtoons) scroll vertically at full width, with a progress bar at the bottom.
struct StripReader: View {
    @Bindable var model: ReaderModel
    @State private var visible: Int?

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<model.pageCount, id: \.self) { i in
                            StripPage(loader: model.loader, page: i)
                                .id(i)
                        }
                        EndCardView(model: model)
                            .frame(minHeight: 700)
                            .id(model.pageCount)
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: $visible, anchor: .top)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { model.controlsVisible.toggle() }
                }
                .onAppear {
                    proxy.scrollTo(model.currentPage, anchor: .top)
                }
                .onChange(of: visible) { _, v in
                    guard let v else { return }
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

            if model.controlsVisible {
                HStack(spacing: 12) {
                    Text("\(Int(progress * 100))%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    ProgressLine(value: progress, height: 4, tint: Theme.readerAccent)
                    Text(nextLabel).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 18)
                .frame(height: 52)
                .glassEffect(.regular, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .foregroundStyle(.white)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var progress: Double {
        guard model.pageCount > 1 else { return 0 }
        return Double(model.currentPage) / Double(model.pageCount - 1)
    }

    private var nextLabel: String {
        if let next = model.nextVolume { return "\(next.label.replacingOccurrences(of: "Vol.", with: "Ep.")) next" }
        return "Last episode"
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
