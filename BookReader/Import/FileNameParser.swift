import Foundation

/// Reads a series name and a volume number out of a manga file name.
///
/// "Tidebreaker v06.cbz" → Tidebreaker, Vol. 6
/// "[Hollow Orbit] Vol.04 (Digital).cbr" → Hollow Orbit, Vol. 4
/// "TB_c021-026.cbz" → TB, chapters 21–26
/// "Tidebreaker 05.5 Extra.cbz" → Tidebreaker, Vol. 5.5, special
/// "Tidebreaker v06 (1).cbz" → Tidebreaker, Vol. 6, probably a duplicate copy
struct ParsedFileName: Equatable {
    var series: String
    var volume: Double?
    var chapterRange: String?
    var isSpecial: Bool
    var looksLikeCopy: Bool
}

enum FileNameParser {
    static func parse(_ fileName: String) -> ParsedFileName {
        var name = fileName
        let ext = (name as NSString).pathExtension.lowercased()
        if ["cbz", "zip", "cbr", "rar", "pdf", "epub", "cb7", "7z"].contains(ext) {
            name = (name as NSString).deletingPathExtension
        }

        // "name (1)" or "name copy" from duplicated downloads
        var looksLikeCopy = false
        if let r = name.range(of: #"\s(\(\d\)|copy)$"#, options: [.regularExpression, .caseInsensitive]) {
            looksLikeCopy = true
            name.removeSubrange(r)
        }

        // A bracketed group that wraps the whole title, "[Hollow Orbit] Vol.04", is the series.
        var bracketSeries: String?
        if let m = name.firstMatch(of: #/^\[([^\]]+)\]\s*(?:v|vol|volume|ch|c)\.?\s*\d/#.ignoresCase()) {
            bracketSeries = String(m.1)
        }

        // Drop [groups] and (Digital), (2019), (Scans) etc.
        name = name.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\((?:[^)]*(?:digital|scan|color|colour|raw|eng|jp|\d{4})[^)]*)\)"#, with: " ", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: #"\{[^}]*\}"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: "_", with: " ")
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)

        let specialWords = #"\b(extra|extras|special|specials|omake|side stor(?:y|ies)|bonus|one[- ]?shot)\b"#
        let isSpecial = name.range(of: specialWords, options: [.regularExpression, .caseInsensitive]) != nil

        var volume: Double?
        var chapters: String?
        var cut: String.Index?

        // v06, vol. 4, volume 12, 第3巻
        if let m = name.firstMatch(of: #/(?i)(?:^|[\s\-.])(?:v|vol|volume|tome|t)\.?\s*(\d{1,4}(?:\.\d)?)(?!\d)/#) {
            volume = Double(m.1)
            cut = m.range.lowerBound
        } else if let m = name.firstMatch(of: #/第\s*(\d{1,4})\s*巻/#) {
            volume = Double(m.1)
            cut = m.range.lowerBound
        }

        // c021-026, ch. 31, chapter 5
        if let m = name.firstMatch(of: #/(?i)(?:^|[\s\-.])(?:c|ch|chap|chapter)\.?\s*(\d{1,4}(?:\.\d)?)(?:\s*-\s*c?(\d{1,4}(?:\.\d)?))?(?!\d)/#) {
            let a = trimZeros(String(m.1))
            if let b = m.2 {
                chapters = "\(a)–\(trimZeros(String(b)))"
            } else {
                chapters = a
            }
            if volume == nil { cut = m.range.lowerBound }
        }

        // A bare number at the end: "Snowfield Diary 01", "Tidebreaker 05.5 Extra"
        if volume == nil && chapters == nil {
            if let m = name.firstMatch(of: #/\s#?(\d{1,3}(?:\.\d)?)(?:\s+(?i:extra|extras|special|omake|bonus))?\s*$/#) {
                volume = Double(m.1)
                cut = m.range.lowerBound
            } else if let m = name.firstMatch(of: #/\s(\d{1,3})\s*-\s*(\d{1,3})\s*$/#) {
                // "kitsune courier 01-10": a pack of volumes
                chapters = nil
                volume = Double(m.1)
                cut = m.range.lowerBound
                _ = m.2
            }
        }

        var series = bracketSeries ?? (cut.map { String(name[..<$0]) } ?? name)
        series = series.replacingOccurrences(of: specialWords, with: " ", options: [.regularExpression, .caseInsensitive])
        series = series.trimmingCharacters(in: CharacterSet(charactersIn: " -–—.,:#"))
        series = series.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if series.isEmpty { series = (fileName as NSString).deletingPathExtension }
        series = titleCased(series)

        return ParsedFileName(series: series, volume: volume, chapterRange: chapters, isSpecial: isSpecial, looksLikeCopy: looksLikeCopy)
    }

    /// Lower-case letters and digits only, so "Kitsune_Courier" and "kitsune courier" land in one series.
    static func key(for title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static func trimZeros(_ s: String) -> String {
        if let d = Double(s) { return Volume.format(d) }
        return s
    }

    /// "kitsune courier" → "Kitsune Courier"; titles that already have capitals stay as they are.
    private static func titleCased(_ s: String) -> String {
        guard s == s.lowercased() else { return s }
        return s.split(separator: " ").map { w in w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ")
    }
}
