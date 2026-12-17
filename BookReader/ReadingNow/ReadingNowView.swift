import SwiftData
import SwiftUI

/// What you're reading, what's next, and this week's reading time.
///
/// iPhone: one column with an Up Next carousel. Duo outer screen: one column with a compact hero, a
/// 4-column Up Next grid and a one-line week summary. Duo inner screen in landscape (and a landscape
/// iPad): two panes split at the fold, what you're reading on the leading side and what's next on the
/// trailing side.
struct ReadingNowView: View {
    @Query private var allSeries: [Series]
    @Query(sort: \ReadingSession.start, order: .reverse) private var sessions: [ReadingSession]
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(AppLock.self) private var lock
    @Environment(FoldState.self) private var fold
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The Duo's outer screen: the folded phone, compact width.
    private var isOuterScreen: Bool { fold.hasHinge && sizeClass == .compact }

    private var visible: [Series] {
        allSeries.filter { !(settings.adultMode == .hide && $0.isAdultContent && !lock.adultUnlocked) }
    }

    private var lastVolume: Volume? {
        visible.flatMap(\.volumes)
            .filter { $0.lastReadAt != nil && !$0.isFinished && $0.problem == nil }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }

    private struct UpNext: Identifiable {
        var series: Series
        var volume: Volume?
        var missingNumber: Int?
        var id: String { series.id.uuidString + (volume?.id.uuidString ?? "m\(missingNumber ?? 0)") }
    }

    /// The next volume of every series being read; a missing next volume shows greyed.
    private var upNext: [UpNext] {
        let reading: [Series] = visible
            .filter { $0.readingStatus == .reading || ($0.lastReadAt != nil && $0.readingStatus != .completed && $0.readingStatus != .dropped) }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        var items: [UpNext] = []
        for s in reading {
            // The furthest volume finished or started; the one after it is up next, owned or not.
            let started: Double = s.readableVolumes.filter { $0.isFinished || $0.currentPage > 0 }.compactMap(\.number).max() ?? 0
            let nextNumber = Int(started) + 1
            let next = s.readableVolumes.first { !$0.isFinished && $0.currentPage == 0 && ($0.number ?? 0) > started }
            if s.missingNumbers.contains(nextNumber), (next?.number ?? .infinity) > Double(nextNumber) {
                items.append(UpNext(series: s, missingNumber: nextNumber))
            } else if let next {
                items.append(UpNext(series: s, volume: next))
            }
        }
        for s in visible where s.lastReadAt == nil && s.readingStatus == .planning {
            if let first = s.readableVolumes.first { items.append(UpNext(series: s, volume: first)) }
        }
        return items
    }

    private var inProgress: [Volume] {
        visible.flatMap(\.volumes)
            .filter { $0.currentPage > 0 && !$0.isFinished && $0.problem == nil && $0.id != lastVolume?.id }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
    }

    /// The hero volume and the rest of In Progress, for "See All".
    private var allInProgress: [Volume] {
        var volumes: [Volume] = []
        if let v = lastVolume { volumes.append(v) }
        return volumes + inProgress
    }

    private var finishedRecently: [Volume] {
        visible.flatMap(\.volumes)
            .filter { $0.isFinished && $0.finishedAt != nil && $0.kind != .duplicate }
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
    }

    private var weekSeconds: Double {
        let start = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return sessions.filter { $0.start >= start }.reduce(0) { $0 + $1.seconds }
    }

    private var volumesThisMonth: Int {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        return visible.flatMap(\.volumes).filter { ($0.finishedAt ?? .distantPast) >= start }.count
    }

    var body: some View {
        FoldReader { isSplit in
            if isSplit {
                splitLayout
            } else {
                singleColumn
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("Reading Now")
        .navigationDestination(for: InProgressRoute.self) { _ in
            InProgressList(volumes: allInProgress)
        }
    }

    // MARK: - One column (iPhone, Duo outer screen, inner portrait)

    private var singleColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isOuterScreen ? 16 : 26) {
                if isOuterScreen {
                    heroSection(coverWidth: 64)
                    upNextGridSection(titleSize: 18, spacing: 12)
                    inProgressSection(limit: 2, seeAll: true)
                    WeekLine(seconds: weekSeconds, streak: ReadingStats.streak(sessions))
                } else {
                    heroSection(coverWidth: nil)
                    upNextCarouselSection
                    inProgressSection(limit: 6, seeAll: false)
                    weekLink
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
    }

    private var weekLink: some View {
        NavigationLink(value: StatsRoute()) {
            WeekCard(seconds: weekSeconds, sessions: sessions)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("week")
    }

    // MARK: - Two panes at the fold (Duo inner screen in landscape)

    private var splitLayout: some View {
        FoldSplit {
            ScrollView {
                leadingPane
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.top, 24)
                    .padding(.bottom, 30)
            }
        } trailing: {
            ScrollView {
                trailingPane
                    .padding(.leading, 12)
                    .padding(.trailing, 12)
                    .padding(.top, 24)
                    .padding(.bottom, 30)
            }
        }
        // The heading is drawn in the leading pane so both panes start at the same height.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    /// Hero and In Progress: what you're reading.
    private var leadingPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            paneHeading
            heroSection(coverWidth: 92)
            inProgressSection(limit: 3, seeAll: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Up Next, Finished Recently and the week: what's next.
    private var trailingPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            upNextPaneSection
            finishedRecentlySection
            WeekSummaryCard(seconds: weekSeconds, sessions: sessions, volumesThisMonth: volumesThisMonth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var paneHeading: some View {
        let count = allInProgress.count
        return VStack(alignment: .leading, spacing: 4) {
            PaneTitle("Reading Now")
            if count > 0 {
                Text(count == 1 ? "1 volume in progress" : "\(count) volumes in progress")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Hero

    /// The volume read last. `coverWidth` nil is the iPhone's large card with a full-width Resume.
    @ViewBuilder
    private func heroSection(coverWidth: CGFloat?) -> some View {
        if let v = lastVolume, let s = v.series {
            if let coverWidth {
                compactHero(v, series: s, coverWidth: coverWidth)
            } else {
                hero(v, series: s)
            }
        } else {
            ContentUnavailableView("Nothing in Progress", systemImage: "book",
                                   description: Text("Open a volume from your library and it shows up here."))
        }
    }

    private func hero(_ v: Volume, series s: Series) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(urls: v.coverURLs, title: s.title(settings.titleLanguage), width: 110, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 5) {
                    Eyebrow(text: "Last read \(v.lastReadAt?.relativeShort ?? "")")
                    Text(s.title(settings.titleLanguage)).font(.title2.weight(.bold)).lineLimit(2)
                    Text("\(v.label) · \(v.pageText)").font(.subheadline).foregroundStyle(.secondary)
                    ProgressLine(value: v.progress, height: 4).padding(.top, 4)
                }
            }
            ProminentButton(title: "Resume", systemImage: "book.fill") { router.open(v) }
        }
        .padding(16)
        .cardBackground()
    }

    /// The Duo's hero: a smaller cover, with Resume as a capsule under the progress line.
    private func compactHero(_ v: Volume, series s: Series, coverWidth: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 14) {
            CoverView(urls: v.coverURLs, title: s.title(settings.titleLanguage), width: coverWidth, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 3) {
                Eyebrow(text: "Last read \(v.lastReadAt?.relativeShort ?? "")")
                Text(s.title(settings.titleLanguage)).font(.title3.weight(.bold)).lineLimit(2)
                Text("\(v.label) · \(v.pageText)").font(.footnote).foregroundStyle(.secondary)
                ProgressLine(value: v.progress, height: 4).padding(.top, 6)
                Button("Resume", systemImage: "play.fill") { router.open(v) }
                    .font(.subheadline.weight(.bold))
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .padding(.top, 8)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    // MARK: - Up Next

    /// iPhone: a carousel of 104 pt covers.
    @ViewBuilder
    private var upNextCarouselSection: some View {
        let items = upNext
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Up Next")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            upNextTile(item, width: 104, small: false)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    /// Duo outer screen: four covers to a row.
    @ViewBuilder
    private func upNextGridSection(titleSize: CGFloat, spacing: CGFloat) -> some View {
        let items = Array(upNext.prefix(8))
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Up Next").font(.system(size: titleSize, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                upNextGrid(items, spacing: spacing)
            }
        }
    }

    /// Duo inner screen: the trailing pane's heading, a line under it and four covers to a row.
    @ViewBuilder
    private var upNextPaneSection: some View {
        let items = Array(upNext.prefix(8))
        VStack(alignment: .leading, spacing: 2) {
            Text("Up Next").font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(items.isEmpty ? "Start a series and its next volume shows up here." : "The next volume of each series you are reading")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !items.isEmpty {
                upNextGrid(items, spacing: 16)
                    .padding(.top, 8)
            }
        }
    }

    private func upNextGrid(_ items: [UpNext], spacing: CGFloat) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: 4)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(items) { item in
                upNextTile(item, width: nil, small: true)
            }
        }
    }

    /// A cover with its title. `width` nil fills a grid column.
    @ViewBuilder
    private func upNextTile(_ item: UpNext, width: CGFloat?, small: Bool) -> some View {
        let title = item.series.title(settings.titleLanguage)
        let titleFont: Font = .system(size: small ? 12 : 13, weight: .semibold)
        let detailFont: Font = .system(size: small ? 11 : 12)
        let plusFont: Font = small ? Font.subheadline.weight(.semibold) : Font.headline
        let plusSize: CGFloat = small ? 30 : 36
        if let v = item.volume {
            Button {
                router.open(v)
            } label: {
                VStack(alignment: .leading, spacing: small ? 4 : 6) {
                    CoverView(urls: v.coverURLs, title: "\(title)\n\(v.label)", width: width, cornerRadius: small ? 4 : 6)
                        .overlay(alignment: .topLeading) {
                            if Date().timeIntervalSince(v.addedAt) < 7 * 24 * 3600 { NewBadge().padding(5) }
                        }
                    Text(title).font(titleFont).lineLimit(1)
                    Text(v.label).font(detailFont).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if let n = item.missingNumber {
            Button {
                router.show(item.series)
            } label: {
                VStack(alignment: .leading, spacing: small ? 4 : 6) {
                    CoverView(urls: item.series.volumeCovers[String(n)].flatMap(URL.init(string:)).map { [$0] } ?? [],
                              title: "\(title)\nVol. \(n)", width: width, greyed: true, cornerRadius: small ? 4 : 6)
                        .overlay {
                            Image(systemName: "plus")
                                .font(plusFont)
                                .frame(width: plusSize, height: plusSize)
                                .glassEffect(.regular, in: Circle())
                        }
                    Text(title).font(titleFont).foregroundStyle(.secondary).lineLimit(1)
                    Text("Vol. \(n) · Not owned").font(detailFont).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Volume \(n), not in library. Add")
        }
    }

    // MARK: - In Progress

    @ViewBuilder
    private func inProgressSection(limit: Int, seeAll: Bool) -> some View {
        let volumes = inProgress
        if !volumes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if seeAll && volumes.count > limit {
                    SectionTitle(title: "In Progress") {
                        NavigationLink(value: InProgressRoute()) {
                            Text("See All").font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                    }
                } else {
                    SectionTitle("In Progress")
                }
                VStack(spacing: 0) {
                    ForEach(Array(volumes.prefix(limit).enumerated()), id: \.element.id) { i, v in
                        if i > 0 { Divider().padding(.leading, 66) }
                        progressRow(v)
                    }
                }
                .cardBackground()
            }
        }
    }

    private func progressRow(_ v: Volume) -> some View {
        Button {
            router.open(v)
        } label: {
            InProgressRow(volume: v)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Finished Recently

    @ViewBuilder
    private var finishedRecentlySection: some View {
        let volumes = Array(finishedRecently.prefix(2))
        if !volumes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Finished Recently")
                VStack(spacing: 0) {
                    ForEach(Array(volumes.enumerated()), id: \.element.id) { i, v in
                        if i > 0 { Divider().padding(.leading, 58) }
                        FinishedRow(volume: v)
                    }
                }
                .cardBackground(cornerRadius: 14)
            }
        }
    }
}

/// Pushed by "See All" under In Progress on the Duo's outer screen.
struct InProgressRoute: Hashable {}

/// A volume being read: cover, title, volume and percent, progress line, when.
private struct InProgressRow: View {
    let volume: Volume
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            CoverView(urls: volume.coverURLs, title: volume.label, width: 40, cornerRadius: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(volume.series?.title(settings.titleLanguage) ?? volume.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(volume.label) · \(Int(volume.progress * 100))%").font(.caption).foregroundStyle(.secondary)
                ProgressLine(value: volume.progress, height: 3)
            }
            Text(volume.lastReadAt?.relativeShort ?? "").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Every volume being read, most recent first.
private struct InProgressList: View {
    let volumes: [Volume]
    @Environment(AppRouter.self) private var router

    var body: some View {
        List {
            ForEach(volumes) { v in
                Button {
                    router.open(v)
                } label: {
                    InProgressRow(volume: v)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
            }
        }
        .navigationTitle("In Progress")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Lantern Street, Vol. 3 · Finished Nov 26 · series complete" with the series' stars.
private struct FinishedRow: View {
    let volume: Volume
    @Environment(AppSettings.self) private var settings

    private var detail: String {
        var text = "Finished \(volume.finishedAt?.relativeShort ?? "")"
        if let s = volume.series, s.isFinishedReading, s.publishingStatus == "FINISHED", s.missingNumbers.isEmpty {
            text += " · series complete"
        }
        return text
    }

    var body: some View {
        let series = volume.series
        let title = series?.title(settings.titleLanguage) ?? volume.fileName
        let label = NavigationLink(value: series?.id ?? volume.id) {
            HStack(spacing: 12) {
                CoverView(urls: volume.coverURLs, title: volume.label, width: 32, cornerRadius: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(title), \(volume.label)").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let score = series?.score, score > 0 {
                    Stars(score: score)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        return label
            .buttonStyle(.plain)
            .disabled(series == nil)
    }
}

/// Five small stars, the series' own rating filled in.
private struct Stars: View {
    let score: Int

    var body: some View {
        HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { i in
                Image(systemName: "star.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(i < score ? Theme.accent : Theme.fill)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(score == 1 ? "1 star" : "\(score) stars")
    }
}

/// "This week · 3 h 12 m · 5-day streak" with a bar per day.
struct WeekCard: View {
    var seconds: Double
    var sessions: [ReadingSession]

    var body: some View {
        let days = ReadingStats.minutesPerDay(sessions, days: 7)
        let maxMinutes = max(days.map(\.minutes).max() ?? 1, 1)
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(text: "This week")
                Text(durationText(seconds)).font(.title2.weight(.bold)).monospacedDigit()
                Text("\(ReadingStats.streak(sessions))-day streak").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(days, id: \.date) { d in
                    Capsule()
                        .fill(d.minutes > 0 ? Theme.accent : Theme.fill)
                        .frame(width: 8, height: max(6, 44 * d.minutes / maxMinutes))
                }
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.leading, 6)
        }
        .padding(16)
        .cardBackground()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows reading stats")
    }
}

/// The Duo inner screen's week card: day letters under the bars, today in the accent colour, and a
/// "See All Stats" button instead of the whole card being a link.
private struct WeekSummaryCard: View {
    var seconds: Double
    var sessions: [ReadingSession]
    var volumesThisMonth: Int

    private var detail: String {
        let streak = "\(ReadingStats.streak(sessions))-day streak"
        let month = volumesThisMonth == 1 ? "1 volume this month" : "\(volumesThisMonth) volumes this month"
        return "\(streak) · \(month)"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(text: "This week")
                Text(durationText(seconds)).font(.title2.weight(.bold)).monospacedDigit()
                Text(detail).font(.caption).foregroundStyle(.secondary)
                NavigationLink(value: StatsRoute()) {
                    Text("See All Stats").font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .padding(.top, 4)
                .accessibilityIdentifier("week")
            }
            Spacer(minLength: 0)
            DayBars(days: ReadingStats.minutesPerDay(sessions, days: 7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cardBackground(cornerRadius: 16)
    }
}

/// Seven bars, Monday to Sunday style letters under them, today in the accent colour.
private struct DayBars: View {
    let days: [ReadingStats.Day]

    var body: some View {
        let maxMinutes = max(days.map(\.minutes).max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(days, id: \.date) { d in
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(color(for: d))
                        .frame(width: 10, height: max(2, 34 * d.minutes / maxMinutes))
                        .frame(height: 34, alignment: .bottom)
                    Text(d.date.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Minutes read each day this week")
        .accessibilityValue(days.map { "\($0.date.formatted(.dateTime.weekday(.wide))) \(Int($0.minutes))" }.joined(separator: ", "))
    }

    private func color(for day: ReadingStats.Day) -> Color {
        if Calendar.current.isDateInToday(day.date) { return Theme.accent }
        return day.minutes > 0 ? Color(uiColor: .systemGray3) : Theme.fill
    }
}

/// The Duo outer screen's week: one line and a Stats button.
private struct WeekLine: View {
    var seconds: Double
    var streak: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("This week \(Text(durationText(seconds)).bold().foregroundStyle(.primary)) · \(streak)-day streak")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            NavigationLink(value: StatsRoute()) {
                Text("Stats").font(.footnote.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .accessibilityIdentifier("week")
        }
        .padding(.horizontal, 4)
    }
}
