import AppKit
import SwiftUI

/// A plan's description. Its first line is a row like the files under it, and stays that row whether the rest is
/// folded or not: the same place, type and click target, so a second click where the first one landed always
/// undoes it. Opening only adds the lines below. (Owner, 22 Dec 2026: "the button should never change place once
/// clicked".) Dragging selects the words; only a plain click on the first line folds them away.
struct NewCourseDescription: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var overRow = false

    let planID: Int
    let text: String
    let ink: Color
    let strongInk: Color
    let isOpen: Bool
    /// Nil while measuring an offscreen plan: skips the disclosure button, hover tracking and selectable text.
    let hover: NewHoverFlag?
    /// Nil when a search shows the text because it matched there.
    let toggle: (() -> Void)?

    /// A file row's height, its icon column and the gap to its name.
    static let rowHeight = Size.listRowCompact
    private static let iconSlot: CGFloat = 18
    static let lineSpacing: CGFloat = 3
    static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: NewUITokens.nativeFont(.body)))
    private static let textLeading = Space.rowInset + iconSlot + Space.s8
    private static let textTop = (rowHeight - lineHeight) / 2

    var body: some View {
        if fitsOneLineAtMost {
            // Nothing to unfold where the whole text already shows, so no control offers to, and the words start on
            // the title's edge, like the time above them.
            ViewThatFits(in: .horizontal) {
                Text(verbatim: text)
                    .font(NewUITokens.font(.body))
                    .foregroundStyle(ink)
                    .fixedSize()
                    .modifier(NewCourseSelectableOnceHovered(hover: hover))
                    .padding(.leading, Space.rowInset)
                    .padding(.trailing, Space.rowInset)
                    .frame(height: Self.rowHeight)
                folding
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            folding
        }
    }

    private var fitsOneLineAtMost: Bool {
        !text.contains(where: \.isNewline)
            && (text as NSString).size(withAttributes: [.font: NewUITokens.nativeFont(.body)]).width <= NewUITokens.proseMeasure
    }

    @ViewBuilder private var folding: some View {
        let base = ZStack(alignment: .topLeading) {
            if toggle != nil {
                if hover != nil {
                    row
                } else {
                    Color.clear.frame(height: Self.rowHeight)
                }
            }
            words
                .frame(maxWidth: NewUITokens.proseMeasure, alignment: .topLeading)
                .padding(.top, Self.textTop)
                .padding(.bottom, Self.textTop)
                .padding(.leading, toggle == nil ? Space.rowInset : Self.textLeading)
                .padding(.trailing, Space.rowInset)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
        if hover != nil {
            base.onContinuousHover { phase in
                let over = if case .active(let point) = phase { point.y <= Self.rowHeight } else { false }
                if over != overRow { overRow = over }
            }
        } else {
            base
        }
    }

    /// The row under the words. Open, it takes no hover fill, which would mark one line of a paragraph; the chevron
    /// darkens instead.
    private var row: some View {
        NewHomeButton(shaped: isOpen, radius: Radius.m, action: { act() }) {
            Image(systemName: Symbol.disclosure)
                .font(.system(size: GlyphSize.micro, weight: .semibold))
                .foregroundStyle(overRow ? strongInk : ink)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .frame(width: Self.iconSlot)
                .padding(.leading, Space.rowInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.rowHeight)
        }
        .accessibilityLabel(isOpen ? "Hide description" : "Show description")
        .accessibilityIdentifier("course.description.\(planID)")
    }

    @ViewBuilder private var words: some View {
        if isOpen, hover?.holdsText == true {
            NewCourseDescriptionText(
                text: text, ink: NSColor(ink),
                fold: toggle.map { _ in FoldClick(height: Self.rowHeight - Self.textTop, action: { act() }) }
            )
        } else {
            Text(verbatim: text)
                .font(NewUITokens.font(.body))
                .foregroundStyle(ink)
                .lineSpacing(Self.lineSpacing)
                .lineLimit(isOpen ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false)
        }
    }

    private func act() {
        NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) { toggle?() }
    }
}

/// The open description's words as AppKit text, which tells a click from a drag: SwiftUI's selectable text keeps
/// every click for itself, so nothing under or over it could fold the description from its own first line.
struct NewCourseDescriptionText: NSViewRepresentable {
    let text: String
    let ink: NSColor
    let fold: FoldClick?

    func makeNSView(context: Context) -> TextView {
        let view = TextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.fold = fold
        guard view.shown?.text != text || view.shown?.ink != ink else { return }
        view.shown = (text, ink)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = NewCourseDescription.lineSpacing
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NewUITokens.nativeFont(.body), .foregroundColor: ink, .paragraphStyle: style
        ]))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    final class TextView: NSTextView {
        var fold: FoldClick?
        var shown: (text: String, ink: NSColor)?

        /// Tab goes on to the next file; the row under the text is the keyboard's way in.
        override var canBecomeKeyView: Bool { false }

        override func mouseDown(with event: NSEvent) {
            press(event, folding: fold) { super.mouseDown(with: $0) }
        }

        /// A selection belongs to the text last clicked.
        override func resignFirstResponder() -> Bool {
            let resigns = super.resignFirstResponder()
            if resigns { setSelectedRange(NSRange(location: 0, length: 0)) }
            return resigns
        }
    }
}
