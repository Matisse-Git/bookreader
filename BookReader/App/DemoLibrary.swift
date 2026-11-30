import SwiftData
import UIKit

/// Sample library for UI tests and screenshots (launched with `-demo`). Covers and pages are
/// drawn here, so no network or real books are needed.
@MainActor
enum DemoLibrary {
    struct Spec {
        var title: String
        var romaji: String?
        var native: String?
        var owned: [Int]
        var total: Int?
        var read: Int
        /// Volume being read and how far into it, in percent.
        var current: (Int, Int)?
        var status: ReadingStatus?
        var hue: CGFloat
        var lastRead: TimeInterval?
        var strip = false
    }

    static let specs: [Spec] = [
        Spec(title: "Tidebreaker", romaji: "Shiosai no Tsurugi", native: "潮騒の剣", owned: [1, 2, 3, 4, 5, 6, 7], total: 8, read: 4, current: (5, 58), status: .reading, hue: 0.58, lastRead: -2 * 3600),
        Spec(title: "Hollow Orbit", romaji: "Kūdō Kidō", native: "空洞軌道", owned: [1, 2, 3, 5, 6], total: 9, read: 2, current: (3, 70), status: .reading, hue: 0.72, lastRead: -26 * 3600),
        Spec(title: "Lantern Street", romaji: "Chōchin Dōri", native: "提灯通り", owned: [1, 2, 3], total: 3, read: 3, current: nil, status: .completed, hue: 0.08, lastRead: -50 * 3600),
        Spec(title: "Iron Garden", romaji: "Tetsu no Niwa", native: "鉄の庭", owned: [1, 2, 3, 4], total: 6, read: 1, current: (2, 40), status: .reading, hue: 0.33, lastRead: -6 * 24 * 3600),
        Spec(title: "Moonlit Bakery", romaji: "Tsukiyo no Panya", native: "月夜のパン屋", owned: [1, 2, 3, 4, 5, 6], total: 6, read: 3, current: nil, status: .paused, hue: 0.12, lastRead: -9 * 24 * 3600),
        Spec(title: "Kitsune Courier", romaji: "Kitsune Bin", native: "きつね便", owned: Array(1...10), total: 10, read: 10, current: nil, status: .completed, hue: 0.02, lastRead: -20 * 24 * 3600),
        Spec(title: "Snowfield Diary", romaji: "Setsugen Nikki", native: "雪原日記", owned: [1, 2], total: nil, read: 0, current: nil, status: .planning, hue: 0.55, lastRead: nil),
        Spec(title: "Neon Ferry", romaji: nil, native: nil, owned: [12, 13], total: nil, read: 0, current: (12, 50), status: .reading, hue: 0.85, lastRead: -30 * 24 * 3600, strip: true),
    ]

    static func seed(_ context: ModelContext, settings: AppSettings) {
        let docs = AppPaths.documents
        try? FileManager.default.removeItem(at: docs)
        docs.ensuringDirectory()
        settings.hasImportedBefore = true
        if ProcessInfo.processInfo.arguments.contains("-emptyLibrary") { return }

        var favorites: [Series] = []
        for spec in specs {
            let series = Series(fileTitle: spec.title)
            series.englishTitle = spec.title
            series.romajiTitle = spec.romaji
            series.nativeTitle = spec.native
            series.matchState = .matched
            series.matchConfidence = 0.98
            series.anilistID = abs(spec.title.hashValue % 100_000)
            series.totalVolumes = spec.total
            series.publishingStatus = spec.total == nil ? "RELEASING" : "FINISHED"
            series.authors = "Rei Aoyama"
            series.genres = ["Action", "Drama"]
            series.averageScore = 84
            series.summary = "A swordsmith’s apprentice follows the tide line north, looking for the blade that split the sea."
            series.readingStatus = spec.status
            series.isStrip = spec.strip
            series.addedAt = Date().addingTimeInterval(-40 * 24 * 3600)
            series.lastReadAt = spec.lastRead.map { Date().addingTimeInterval($0) }
            context.insert(series)

            let coverFile = AppPaths.thumbnails.appendingPathComponent("series-\(series.id.uuidString).jpg")
            try? cover(title: spec.title, volume: nil, hue: spec.hue).jpegData(compressionQuality: 0.85)?.write(to: coverFile)
            series.coverURL = coverFile.absoluteString

            for n in spec.owned {
                let folder = docs.appendingPathComponent("\(spec.title) v\(String(format: "%02d", n))", isDirectory: true).ensuringDirectory()
                let pages = spec.strip ? 6 : 12
                for p in 0..<pages {
                    let image = spec.strip ? stripPage(p, hue: spec.hue) : page(p, hue: spec.hue)
                    try? image.jpegData(compressionQuality: 0.7)?.write(to: folder.appendingPathComponent(String(format: "%03d.jpg", p + 1)))
                }
                let volume = Volume(fileName: folder.lastPathComponent, relativePath: folder.lastPathComponent, kind: .folder)
                volume.number = Double(n)
                volume.pageCount = pages
                volume.addedAt = Date().addingTimeInterval(n == spec.owned.last ? -3600 : -30 * 24 * 3600)
                if spec.owned.firstIndex(of: n).map({ $0 < spec.read }) ?? false {
                    volume.isFinished = true
                    volume.currentPage = pages - 1
                    volume.finishedAt = Date().addingTimeInterval(-Double(n) * 24 * 3600)
                }
                if let (cv, page) = spec.current, cv == n {
                    volume.currentPage = min(pages - 2, page * pages / 100)
                    volume.lastReadAt = series.lastReadAt
                }
                volume.fileSize = folder.allocatedSize
                context.insert(volume)
                volume.series = series
                try? cover(title: spec.title, volume: n, hue: spec.hue).jpegData(compressionQuality: 0.85)?.write(to: volume.thumbnailURL)
            }
            if spec.status == .reading || spec.status == .completed { favorites.append(series) }
        }

        // A series that needs review, and one with problems.
        let review = Series(fileTitle: "Senbazuru")
        review.matchState = .needsReview
        review.candidates = [
            AniListMedia(id: 1, title: .init(romaji: "Senbazuru", english: "Thousand Cranes", native: "千羽鶴"), synonyms: nil, format: "MANGA",
                         status: "FINISHED", volumes: 8, chapters: nil, startDate: .init(year: 2019), coverImage: nil, genres: nil,
                         averageScore: nil, isAdult: false, description: nil, staff: nil, confidence: 0.78),
            AniListMedia(id: 2, title: .init(romaji: "Senbazuru Hime", english: nil, native: nil), synonyms: nil, format: "ONE_SHOT",
                         status: "FINISHED", volumes: 1, chapters: nil, startDate: .init(year: 2015), coverImage: nil, genres: nil,
                         averageScore: nil, isAdult: false, description: nil, staff: nil, confidence: 0.55),
        ]
        context.insert(review)
        let reviewFolder = docs.appendingPathComponent("senbazuru_v01", isDirectory: true).ensuringDirectory()
        for p in 0..<4 { try? page(p, hue: 0.95).jpegData(compressionQuality: 0.7)?.write(to: reviewFolder.appendingPathComponent("\(p).jpg")) }
        let rv = Volume(fileName: "senbazuru_v01.cbz", relativePath: "senbazuru_v01", kind: .folder)
        rv.number = 1
        rv.pageCount = 196
        context.insert(rv)
        rv.series = review
        try? page(0, hue: 0.95).jpegData(compressionQuality: 0.8)?.write(to: rv.thumbnailURL)

        let collection = LibraryCollection(name: "Favorites")
        context.insert(collection)
        collection.series = favorites
        let rainy = LibraryCollection(name: "Rainy Day Reads")
        context.insert(rainy)
        rainy.series = Array(favorites.suffix(2))

        // A week of reading sessions.
        let tide = (try? context.fetch(FetchDescriptor<Series>()))?.first { $0.fileTitle == "Tidebreaker" }
        let minutes: [Double] = [22, 35, 0, 18, 41, 27, 49]
        for (i, m) in minutes.enumerated() where m > 0 {
            let day = Calendar.current.date(byAdding: .day, value: -(6 - i), to: Date()) ?? Date()
            context.insert(ReadingSession(start: day, seconds: m * 60, pages: Int(m * 2.4), seriesID: tide?.id, volumeID: nil))
        }
        try? context.save()
    }

    static func cover(title: String, volume: Int?, hue: CGFloat) -> UIImage {
        let size = CGSize(width: 400, height: 600)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let base = UIColor(hue: hue, saturation: 0.45, brightness: 0.55, alpha: 1)
            let light = UIColor(hue: hue, saturation: 0.3, brightness: 0.85, alpha: 1)
            let colors = [light.cgColor, base.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            UIColor.white.withAlphaComponent(0.18).setFill()
            UIBezierPath(ovalIn: CGRect(x: 60, y: 170, width: 280, height: 280)).fill()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 44, weight: .heavy), .foregroundColor: UIColor.white, .paragraphStyle: style]
            (title.uppercased() as NSString).draw(in: CGRect(x: 20, y: 40, width: 360, height: 120), withAttributes: attrs)
            if let volume {
                let v: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 90, weight: .black), .foregroundColor: UIColor.white.withAlphaComponent(0.9), .paragraphStyle: style]
                ("\(volume)" as NSString).draw(in: CGRect(x: 0, y: 470, width: 400, height: 110), withAttributes: v)
            }
        }
    }

    static func page(_ index: Int, hue: CGFloat) -> UIImage {
        let size = CGSize(width: 720, height: 1024)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.97, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.1, alpha: 1).setStroke()
            let panels: [CGRect] = [
                CGRect(x: 30, y: 30, width: 660, height: 300), CGRect(x: 30, y: 350, width: 320, height: 340),
                CGRect(x: 370, y: 350, width: 320, height: 340), CGRect(x: 30, y: 710, width: 660, height: 284),
            ]
            for (i, r) in panels.enumerated() {
                UIColor(hue: hue, saturation: 0.08, brightness: 0.95 - CGFloat((i + index) % 3) * 0.08, alpha: 1).setFill()
                let path = UIBezierPath(rect: r)
                path.fill()
                path.lineWidth = 5
                path.stroke()
            }
            UIColor.white.setFill()
            let bubble = UIBezierPath(ovalIn: CGRect(x: 470, y: 60, width: 180, height: 120))
            bubble.fill()
            bubble.lineWidth = 3
            bubble.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: UIColor.black]
            ("\(index + 1)" as NSString).draw(at: CGPoint(x: 345, y: 990 - 28), withAttributes: attrs)
        }
    }

    static func stripPage(_ index: Int, hue: CGFloat) -> UIImage {
        let size = CGSize(width: 720, height: 2200)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(hue: hue, saturation: 0.25, brightness: 0.25 + CGFloat(index % 3) * 0.1, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 1, alpha: 0.9).setFill()
            UIBezierPath(roundedRect: CGRect(x: 80, y: 300, width: 420, height: 160), cornerRadius: 70).fill()
            UIBezierPath(roundedRect: CGRect(x: 240, y: 1400, width: 400, height: 150), cornerRadius: 70).fill()
        }
    }
}
