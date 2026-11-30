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

struct StatsView: View {
    @Query(sort: \ReadingSession.start) private var sessions: [ReadingSession]
    @Query private var allSeries: [Series]
    @Environment(AppSettings.self) private var settings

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

    private struct SeriesTime: Identifiable {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)

                chartCard

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    Tile(value: "\(volumesThisYear)", unit: "", label: "volumes finished this year")
                    Tile(value: pagesThisYear.formatted(), unit: "", label: "pages this year")
                    Tile(value: "\(ReadingStats.streak(sessions))", unit: "days", label: "day streak · best \(ReadingStats.bestStreak(sessions))")
                    Tile(value: "\(Int(averageSitting / 60))", unit: "min", label: "average sitting")
                }

                if !mostRead.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Most Read This Year")
                        VStack(spacing: 0) {
                            ForEach(Array(mostRead.prefix(5).enumerated()), id: \.element.id) { i, item in
                                if i > 0 { Divider().padding(.leading, 64) }
                                HStack(spacing: 12) {
                                    CoverView(urls: item.series.coverURLs, title: item.series.title(settings.titleLanguage), width: 36, cornerRadius: 4)
                                    Text(item.series.title(settings.titleLanguage)).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(durationText(item.seconds)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                        }
                        .cardBackground()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("Reading Stats")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chartCard: some View {
        let data = range == .year ? monthly : ReadingStats.minutesPerDay(sessions, days: range.days)
        let total = rangeSessions.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Minutes read").font(.subheadline.weight(.semibold))
                    Text(rangeLabel).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(durationText(total)).font(.title2.weight(.bold)).monospacedDigit()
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
