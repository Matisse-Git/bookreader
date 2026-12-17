import SwiftUI

/// Takes the place of the next page after the last one: what you read, and what's next.
/// At the end of a finished series with AniList connected, it asks for a rating instead.
///
/// Close lives in the reader's toolbar (at the top of the bar column on the iPhone Duo), so the card has
/// none of its own. In a spread the card takes the next page's half and the last page stays beside it.
struct EndCardView: View {
    let model: ReaderModel
    /// Shown as a page of the book (page curl) rather than full screen, so it may be short on room.
    var inBook = false
    /// The last page is on screen beside the card, so "Swipe back" isn't needed.
    var besideLastPage = false

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.16, green: 0.09, blue: 0.07), Color(red: 0.067, green: 0.067, blue: 0.075)],
                           center: .top, startRadius: 0, endRadius: 520)
                .ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content.padding(.vertical, 60) }
                    .scrollIndicators(.hidden)
            }
            .padding(chromePadding)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onAppear { model.finishVolume() }
    }

    @ViewBuilder private var content: some View {
        if model.isLastOfSeries && model.account.isConnected {
            RateContent(model: model)
        } else {
            EndContent(model: model, showsSwipeBack: !besideLastPage)
        }
    }

    /// The card is hosted by the page view, outside SwiftUI's safe area, so it keeps clear of the status
    /// bar, the bars and the Duo's bar column itself. Beside the last page it only touches one side.
    private var chromePadding: EdgeInsets {
        let insets = model.chromeInsets
        let cardOnLeft = besideLastPage && model.isRTL
        let cardOnRight = besideLastPage && !model.isRTL
        return EdgeInsets(top: insets.top,
                          leading: cardOnRight ? 0 : insets.leading,
                          bottom: insets.bottom,
                          trailing: cardOnLeft ? 0 : insets.trailing)
    }
}

private struct EndContent: View {
    let model: ReaderModel
    var showsSwipeBack = true

    var body: some View {
        let series = model.series
        let read = series?.readCount ?? 0
        let total = max(series?.readableVolumes.count ?? 1, series?.totalVolumes ?? 0)
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(Theme.readerAccent, in: Circle())
                    .padding(.bottom, 12)
                    .accessibilityHidden(true)
                Text("\(model.volume.label.replacingOccurrences(of: "Vol.", with: "Volume")) complete")
                    .font(.system(size: 28, weight: .bold))
                    .multilineTextAlignment(.center)
                Button("Undo") { model.undoFinish() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.readerAccent)
            }
            HStack(spacing: 10) {
                stat(durationText(model.volume.readingSeconds + model.sittingSeconds).replacingOccurrences(of: " m", with: ""), unit: "m", label: "Read in")
                stat("\(model.pageCount)", unit: "", label: "Pages")
                stat("\(model.volume.sittings + 1)", unit: "", label: "Sittings")
            }
            if let series {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(series.title(model.settings.titleLanguage)).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(read) of \(total) read").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 3) {
                        ForEach(0..<max(total, 1), id: \.self) { i in
                            Capsule().fill(i < read ? Theme.readerAccent : Color.white.opacity(0.18)).frame(height: 5)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("\(read) of \(total) volumes read")
                }
                .padding(16)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if let next = model.nextVolume {
                HStack(spacing: 14) {
                    CoverView(urls: next.coverURLs, title: next.label, width: 58, cornerRadius: 5)
                    VStack(alignment: .leading, spacing: 3) {
                        Eyebrow(text: "Up next", color: .white.opacity(0.6))
                        Text(next.label.replacingOccurrences(of: "Vol.", with: "Volume")).font(.headline)
                        Text("\(next.pageCount) pages · in your library").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Read") {
                        model.endSession()
                        model.router.readingVolume = next
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.readerAccent)
                    .fontWeight(.semibold)
                }
                .padding(14)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else if let n = model.nextMissingNumber {
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle").font(.title2).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Volume \(n) isn’t in your library").font(.subheadline.weight(.semibold))
                        Text("Add it from the series page").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if showsSwipeBack {
                Text("Swipe back to see page \(model.pageCount) again")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: 480)
    }

    private func stat(_ value: String, unit: String, label: String) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title2.weight(.bold)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct RateContent: View {
    let model: ReaderModel
    @State private var stars = 0

    var body: some View {
        let series = model.series
        let title = series?.title(model.settings.titleLanguage) ?? ""
        let count = series?.readableVolumes.count ?? 0
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text("\(title) complete").font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    Text("All \(count) volumes read · \(Int(model.sittingSeconds / 60)) min this sitting ·")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Undo") { model.undoFinish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.readerAccent)
                }
            }
            VStack(spacing: 12) {
                Text("Rate \(title)").font(.headline)
                HStack(spacing: 14) {
                    ForEach(1...5, id: \.self) { i in
                        Button {
                            stars = i
                            model.rate(i)
                        } label: {
                            Image(systemName: i <= stars ? "star.fill" : "star")
                                .font(.system(size: 32))
                                .foregroundStyle(i <= stars ? Theme.readerAccent : .white.opacity(0.5))
                        }
                        .accessibilityLabel("\(i) star\(i == 1 ? "" : "s")")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Score")
                Text("Uses your AniList score · 5 stars").font(.caption).foregroundStyle(.secondary)
                Label("Status set to Completed on AniList", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.success)
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: 480)
        .onAppear { stars = series?.score ?? 0 }
    }
}
