import SwiftUI

/// A title on two lines breaks about in its middle, so no word is left alone on the second.
struct EvenLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        func size(_ width: CGFloat) -> CGSize { text.sizeThatFits(.init(width: width, height: nil)) }
        guard let room = proposal.width, room.isFinite, room > 0 else { return text.sizeThatFits(proposal) }
        let whole = size(room), line = size(.infinity).height
        // Three lines are the most it takes: a narrower one would be cut and no taller, so there is nothing to go by.
        guard whole.height > line * 1.5, whole.height < line * 2.5 else { return whole }
        var tooNarrow = whole.width / 2, fits = whole.width
        while fits - tooNarrow > 2 {
            let middle = (tooNarrow + fits) / 2
            if size(middle).height > whole.height + 0.5 { tooNarrow = middle } else { fits = middle }
        }
        return CGSize(width: fits.rounded(.up), height: whole.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: bounds.height))
    }
}
