import Charts
import SwiftData
import SwiftUI

enum ReadingStats {
    struct Day {
        var date: Date
        var minutes: Double
    }

    static func minutesPerDay(_ sessions: [ReadingSession], days: Int) -> [Day] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var totals: [Date: Double] = [:]
        for s in sessions { totals[cal.startOfDay(for: s.start), default: 0] += s.seconds / 60 }
        return (0..<days).reversed().compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return Day(date: d, minutes: totals[d] ?? 0)
        }
    }

    /// Days in a row with some reading, counting today or yesterday as the end.
    static func streak(_ sessions: [ReadingSession]) -> Int {
        let cal = Calendar.current
        let days = Set(sessions.filter { $0.seconds >= 30 }.map { cal.startOfDay(for: $0.start) })
        var day = cal.startOfDay(for: Date())
        if !days.contains(day) { day = cal.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while days.contains(day) {
            count += 1
            day = cal.date(byAdding: .day, value: -1, to: day) ?? day
        }
        return count
    }

    static func bestStreak(_ sessions: [ReadingSession]) -> Int {
        let cal = Calendar.current
        let days = Set(sessions.filter { $0.seconds >= 30 }.map { cal.startOfDay(for: $0.start) }).sorted()
        var best = 0, run = 0
        var previous: Date?
        for d in days {
            if let p = previous, cal.date(byAdding: .day, value: 1, to: p) == d { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = d
        }
        return best
    }
}

/// Reading time over a week, month or year, with the year's totals and the series read most.
///
/// iPhone and the Duo outer screen: one column. Duo inner screen in landscape (and a landscape iPad):
/// the range and chart on the leading side of the fold, the totals and Most Read on the trailing side.
struct StatsView: View {
    @Query(sort: \ReadingSession.start) private var sessions: [ReadingSession]
    @Query private var allSeries: [Series]
    @Environment(AppSettings.self) private var settings
    @Environment(FoldState.self) private var fold
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Range: String, CaseIterable, Identifiable {
        case week, month, year
        var id: String { rawValue }
        var days: Int {
            switch self {
            case .week: 7
            case .month: 30
            case .year: 365
            }
        }
    }

    @State private var range: Range = .week

    /// The Duo's outer screen: the folded phone, compact width.
    private var isOuterScreen: Bool { fold.hasHinge && sizeClass == .compact }

    private var rangeSessions: [ReadingSession] {
        let start = Calendar.current.date(byAdding: .day, value: -(range.days - 1), to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return sessions.filter { $0.start >= start }
    }

    private var yearStart: Date { Calendar.current.date(from: Calendar.current.dateComponents([.year], from: Date())) ?? Date() }

    private var volumesThisYear: Int {
        allSeries.flatMap(\.volumes).filter { ($0.finishedAt ?? .distantPast) >= yearStart }.count
    }

    private var pagesThisYear: Int {
        sessions.filter { $0.start >= yearStart }.reduce(0) { $0 + $1.pages }
    }

    private var averageSitting: Double {
        let s = sessions.filter { $0.seconds >= 60 }
        return s.isEmpty ? 0 : s.reduce(0) { $0 + $1.seconds } / Double(s.count)
    }

    fileprivate struct SeriesTime: Identifiable {
        var series: Series
        var seconds: Double
        var id: UUID { series.id }
    }

    private var mostRead: [SeriesTime] {
        var totals: [UUID: Double] = [:]
        for s in sessions where s.start >= yearStart {
            if let id = s.seriesID { totals[id, default: 0] += s.seconds }
        }
        return allSeries.compactMap { s in totals[s.id].map { SeriesTime(series: s, seconds: $0) } }
            .sorted { $0.seconds > $1.seconds }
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
        .navigationTitle("Reading Stats")
    }

    // MARK: - One column (iPhone, Duo outer screen, inner portrait)

    private var singleColumn: some View {
        // The outer screen shows the title large, as in the design; iPhone keeps today's inline title.
        let titleMode: NavigationBarItem.TitleDisplayMode = isOuterScreen ? .large : .inline
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                rangePicker
                chartCard
                tiles
                mostReadSection(limit: isOuterScreen ? 2 : 5)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .navigationBarTitleDisplayMode(titleMode)
    }

    // MARK: - Two panes at the fold (Duo inner screen in landscape)

    private var splitLayout: some View {
        FoldSplit {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PaneTitle("Reading Stats")
                    rangePicker
                    chartCard
                }
                .padding(.leading, 22)
                .padding(.trailing, 12)
                .padding(.top, 24)
                .padding(.bottom, 30)
            }
        } trailing: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    tiles
                    mostReadSection(limit: 3)
                    footnote
                }
                .padding(.horizontal, 12)
                .padding(.top, 24)
                .padding(.bottom, 30)
            }
        }
        // The heading is drawn in the leading pane; Back stays in the bar column.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
    }

    // MARK: - Pieces

    private var rangePicker: some View {
        Picker("Range", selection: $range) {
            ForEach(Range.allCases) { Text($0.rawValue.capitalized).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            Tile(value: "\(volumesThisYear)", unit: "", label: "volumes finished this year")
            Tile(value: pagesThisYear.formatted(), unit: "", label: "pages this year")
            Tile(value: "\(ReadingStats.streak(sessions))", unit: "days", label: "day streak · best \(ReadingStats.bestStreak(sessions))")
            Tile(value: "\(Int(averageSitting / 60))", unit: "min", label: "average sitting")
        }
    }

    @ViewBuilder
    private func mostReadSection(limit: Int) -> some View {
        let items = Array(mostRead.prefix(limit))
        if let top = items.first {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Most Read This Year")
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        MostReadRow(series: item.series, seconds: item.seconds, fraction: item.seconds / max(top.seconds, 1))
                    }
                }
                .padding(.vertical, 4)
                .cardBackground(cornerRadius: 18)
            }
        }
    }

    private var footnote: some View {
        Text("Time counts while a volume is open in the reader. VoiceOver reads the chart as an audio graph.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var chartCard: some View {
        let data = range == .year ? monthly : ReadingStats.minutesPerDay(sessions, days: range.days)
        let total = rangeSessions.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Minutes read").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(rangeLabel).font(.caption).foregroundStyle(.secondary)
                }
                Text(durationText(total)).font(.title.weight(.bold)).monospacedDigit()
            }
            Chart(data, id: \.date) { d in
                BarMark(x: .value("Day", d.date, unit: range == .year ? .month : .day), y: .value("Minutes", d.minutes))
                    .foregroundStyle(Theme.accent.gradient)
                    .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: range == .week ? 7 : 6)) { _ in
                    AxisValueLabel(format: range == .week ? .dateTime.weekday(.narrow) : (range == .year ? .dateTime.month(.narrow) : .dateTime.day()))
                }
            }
            .frame(height: 160)
            .accessibilityLabel("Minutes read each day")
        }
        .padding(16)
        .cardBackground()
    }

    private var monthly: [ReadingStats.Day] {
        let cal = Calendar.current
        var totals: [Date: Double] = [:]
        for s in sessions {
            let m = cal.date(from: cal.dateComponents([.year, .month], from: s.start)) ?? s.start
            totals[m, default: 0] += s.seconds / 60
        }
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
        return (0..<12).reversed().compactMap { i in
            guard let m = cal.date(byAdding: .month, value: -i, to: thisMonth) else { return nil }
            return ReadingStats.Day(date: m, minutes: totals[m] ?? 0)
        }
    }

    private var rangeLabel: String {
        let end = Date()
        let start = Calendar.current.date(byAdding: .day, value: -(range.days - 1), to: end) ?? end
        return "\(start.formatted(.dateTime.month(.abbreviated).day()))–\(end.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// A series in Most Read: cover, title and time, and a bar against the series read most.
private struct MostReadRow: View {
    let series: Series
    let seconds: Double
    /// 0–1, this series' time over the top series' time.
    let fraction: Double
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let title = series.title(settings.titleLanguage)
        HStack(spacing: 12) {
            CoverView(urls: series.coverURLs, title: title, width: 28, cornerRadius: 3)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(durationText(seconds)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                ShareBar(fraction: fraction)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(durationText(seconds))
    }
}

/// An accent bar filled to `fraction` of the row's width.
private struct ShareBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(Theme.accent)
                .frame(width: max(8, proxy.size.width * min(max(fraction, 0), 1)))
        }
        .frame(height: 8)
    }
}

private struct Tile: View {
    var value: String
    var unit: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title.weight(.bold)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            }
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .cardBackground(cornerRadius: 18)
    }
}
