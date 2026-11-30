import SwiftUI
import UIKit

/// Colours from the design: vermilion accent, iOS system greys, a reader that is always dark.
enum Theme {
    static let accentUI = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 90 / 255, blue: 60 / 255, alpha: 1)
            : UIColor(red: 217 / 255, green: 56 / 255, blue: 30 / 255, alpha: 1)
    }
    static let accent = Color(uiColor: accentUI)
    /// The reader is always dark, so it always uses the dark-mode accent.
    static let readerAccent = Color(red: 1.0, green: 90 / 255, blue: 60 / 255)
    static let warning = Color(uiColor: .systemOrange)
    static let success = Color(uiColor: .systemGreen)

    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let fill = Color(uiColor: .tertiarySystemFill)

    static func readerBackground(_ bg: ReaderBackground) -> Color {
        Color(uiColor: readerBackgroundUI(bg))
    }

    static func readerBackgroundUI(_ bg: ReaderBackground) -> UIColor {
        switch bg {
        case .black: .black
        case .charcoal: UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        case .paper: UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1)
        case .sepia: UIColor(red: 0.91, green: 0.85, blue: 0.74, alpha: 1)
        }
    }

    /// A stable placeholder colour for a title, for covers that haven't loaded or don't exist.
    static func placeholderColor(for text: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.36, green: 0.42, blue: 0.55), Color(red: 0.55, green: 0.36, blue: 0.33),
            Color(red: 0.33, green: 0.50, blue: 0.45), Color(red: 0.52, green: 0.45, blue: 0.30),
            Color(red: 0.45, green: 0.36, blue: 0.55), Color(red: 0.30, green: 0.46, blue: 0.58),
        ]
        var hash: UInt64 = 5381
        for b in text.utf8 { hash = (hash &* 33) &+ UInt64(b) }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

extension View {
    /// The rounded "card" used for grouped content outside of Lists.
    func cardBackground(cornerRadius: CGFloat = 22) -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
