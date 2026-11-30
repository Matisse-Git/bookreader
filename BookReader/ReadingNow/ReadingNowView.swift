import SwiftData
import SwiftUI

/// What you're reading, what's next, and this week's reading time.
struct ReadingNowView: View {
    @Query private var allSeries: [Series]
    @Query(sort: \ReadingSession.start, order: .reverse) private var sessions: [ReadingSession]
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(AppLock.self) private var lock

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

    private var weekSeconds: Double {
        let start = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return sessions.filter { $0.start >= start }.reduce(0) { $0 + $1.seconds }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if let v = lastVolume, let s = v.series {
                    hero(v, series: s)
                } else {
                    ContentUnavailableView("Nothing in Progress", systemImage: "book",
                                           description: Text("Open a volume from your library and it shows up here."))
                }
                if !upNext.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle("Up Next")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(upNext) { item in
                                    upNextTile(item)
                                }
                            }
                        }
                        .scrollClipDisabled()
                    }
                }
                if !inProgress.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("In Progress")
                        VStack(spacing: 0) {
                            ForEach(Array(inProgress.prefix(6).enumerated()), id: \.element.id) { i, v in
                                if i > 0 { Divider().padding(.leading, 66) }
                                progressRow(v)
                            }
                        }
                        .cardBackground()
                    }
                }
                NavigationLink(value: StatsRoute()) {
                    WeekCard(seconds: weekSeconds, sessions: sessions)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("week")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("Reading Now")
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

    @ViewBuilder
    private func upNextTile(_ item: UpNext) -> some View {
        let title = item.series.title(settings.titleLanguage)
        if let v = item.volume {
            Button {
                router.open(v)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    CoverView(urls: v.coverURLs, title: "\(title)\n\(v.label)", width: 104)
                        .overlay(alignment: .topLeading) {
                            if Date().timeIntervalSince(v.addedAt) < 7 * 24 * 3600 { NewBadge().padding(5) }
                        }
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(v.label).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(width: 104, alignment: .leading)
            }
            .buttonStyle(.plain)
        } else if let n = item.missingNumber {
            Button {
                router.show(item.series)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    CoverView(urls: item.series.volumeCovers[String(n)].flatMap(URL.init(string:)).map { [$0] } ?? [],
                              title: "\(title)\nVol. \(n)", width: 104, greyed: true)
                        .overlay {
                            Image(systemName: "plus").font(.headline).frame(width: 36, height: 36)
                                .glassEffect(.regular, in: Circle())
                        }
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("Vol. \(n) · Not owned").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(width: 104, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Volume \(n), not in library. Add")
        }
    }

    private func progressRow(_ v: Volume) -> some View {
        Button {
            router.open(v)
        } label: {
            HStack(spacing: 12) {
                CoverView(urls: v.coverURLs, title: v.label, width: 40, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(v.series?.title(settings.titleLanguage) ?? v.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(v.label) · \(Int(v.progress * 100))%").font(.caption).foregroundStyle(.secondary)
                    ProgressLine(value: v.progress, height: 3)
                }
                Text(v.lastReadAt?.relativeShort ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
