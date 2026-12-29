import SwiftUI

/// How a lecture is drawn in the week grid, on Home and in Calendar. Surfaces are neutral and the course's hue is on
/// the bar alone (docs/ui-redesign.md). The three states are told apart by the surface: what is over lies almost flat on
/// the page with quieter words, what is coming has a light fill, and the next or chosen one is a crisp card.
struct NewScheduleBlockLook {
    let tokens: NewUITokens
    let state: NewUITokens.EventState

    static let radius: CGFloat = 7
    /// The bar stands inside the block with the same room above, below and before it.
    static func barInset(narrow: Bool) -> CGFloat { narrow ? 2.5 : 3 }
    static func barWidth(narrow: Bool) -> CGFloat { narrow ? 2.5 : 3 }

    private var dark: Bool { tokens.scheme == .dark }

    var fill: Color {
        switch state {
        case .upcoming: dark ? tokens.color(0x2A2A2D) : tokens.color(0xF0F0EE)
        case .past: dark ? tokens.color(0x212123) : tokens.color(0xF6F6F5)
        case .selected: dark ? tokens.color(0x38383B) : tokens.card
        }
    }

    /// Only the card has an edge at rest; Increase Contrast draws every block's.
    var edge: Color {
        if tokens.increaseContrast { return tokens.eventHairline(state) }
        guard state == .selected else { return .clear }
        return dark ? .white.opacity(0.12) : .black.opacity(0.14)
    }

    /// The hue of a lecture that is over is quieter, and still 3:1 on its block.
    var barOpacity: Double { state == .past && !tokens.increaseContrast ? (dark ? 0.82 : 0.92) : 1 }
}
