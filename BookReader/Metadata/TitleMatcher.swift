import Foundation

/// Scores how well an AniList entry matches the series name read from file names.
enum TitleMatcher {
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        var out = ""
        var lastWasSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// 0…1. Equal titles score 1; small typos and extra words cost a little.
    static func similarity(_ x: String, _ y: String) -> Double {
        let a = normalize(x), b = normalize(y)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        let ca = Array(a), cb = Array(b)
        let edit = 1 - Double(levenshtein(ca, cb)) / Double(max(ca.count, cb.count))
        let ta = Set(a.split(separator: " ")), tb = Set(b.split(separator: " "))
        let jaccard = Double(ta.intersection(tb).count) / Double(ta.union(tb).count)
        // "Tidebreaker" vs "Tidebreaker: Ebb" share every word of the shorter title
        let containment = Double(ta.intersection(tb).count) / Double(min(ta.count, tb.count))
        let compactA = a.replacingOccurrences(of: " ", with: ""), compactB = b.replacingOccurrences(of: " ", with: "")
        if compactA == compactB { return 0.97 }
        return max(edit, jaccard * 0.95, containment * 0.72)
    }

    static func confidence(fileTitle: String, media: AniListMedia) -> Double {
        var best = media.allTitles.map { similarity(fileTitle, $0) }.max() ?? 0
        // People import manga far more often than novels with the same name.
        switch media.format {
        case "NOVEL": best -= 0.07
        case "ONE_SHOT": best -= 0.05
        default: break
        }
        return min(1, max(0, best))
    }

    /// Candidates sorted best first, with `confidence` filled in.
    static func rank(_ results: [AniListMedia], for fileTitle: String) -> [AniListMedia] {
        results.map { m in
            var m = m
            m.confidence = confidence(fileTitle: fileTitle, media: m)
            return m
        }
        .sorted { ($0.confidence ?? 0) > ($1.confidence ?? 0) }
    }
}
