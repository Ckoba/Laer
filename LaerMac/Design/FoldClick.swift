import AppKit
import SwiftUI

/// Selectable text that opened out of a clickable row. The part of it lying where the row was keeps the row's click,
/// so a second click at the same point folds it again; a drag still selects, and the rest is only text.
/// (Owner, 22 Dec 2026: "the button should never change place once clicked".)
struct FoldClick {
    /// How far down from the text's top the row reached.
    let height: CGFloat
    let action: () -> Void
}

extension EnvironmentValues {
    @Entry var foldClick: FoldClick?
}

extension NSTextView {
    /// Runs the text's own press handling, which returns once the button is up, then `fold` if the press was a
    /// plain click in its area: not a drag, not the click that lets go of a selection, and not on a link.
    func press(_ event: NSEvent, folding fold: FoldClick?, handle: (NSEvent) -> Void) {
        let hadSelection = selectedRange().length > 0
        let point = convert(event.locationInWindow, from: nil)
        let link = linkIsUnder(point)
        handle(event)
        guard let fold, event.clickCount == 1, !hadSelection, selectedRange().length == 0, !link, point.y <= fold.height,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else { return }
        fold.action()
    }

    private func linkIsUnder(_ point: CGPoint) -> Bool {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return false }
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(point)
        else { return false }
        return textStorage.attribute(.link, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) != nil
    }
}
