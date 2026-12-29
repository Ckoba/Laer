import AppKit
import SwiftUI

/// A plan's description: one line, with "more" at its end when there is more. A click anywhere on it opens it, and a click
/// on the open text folds it again, so the second click never needs another place than the first (owner, 22 Dec 2026: "the
/// button should never change place once clicked"). Dragging selects the words.
struct NewCourseDescription: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOver = false
    /// The line's, for the words that fit it with "more" right after them.
    @State private var width: CGFloat?
    let tokens: NewUITokens

    let planID: Int
    let text: String
    /// The text without its line breaks.
    let oneLine: String
    let ink: Color
    let quietInk: Color
    var marks: NewCourseSearchMarks?
    /// It is longer than a line.
    let folds: Bool
    let isOpen: Bool
    /// Nil while measuring an offscreen plan: skips the button, hover tracking and selectable text.
    let hover: NewHoverFlag?
    /// Nil when a search shows the text because it matched there.
    let toggle: (() -> Void)?

    static let less = "\u{A0} " + String(localized: "less")
    private static let font = Font.system(size: TypeScale.control)
    private static let native = NSFont.systemFont(ofSize: TypeScale.control)
    private static let more = String(localized: "more")
    private static let moreWidth = ceil((more as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: TypeScale.control, weight: .medium)]).width) + 1

    var body: some View {
        if !folds {
            Text(tokens.marking(marks?.places(in: oneLine), in: oneLine))
                .font(Self.font)
                .foregroundStyle(ink)
                .lineLimit(1)
                .modifier(NewCourseSelectableOnceHovered(hover: hover))
        } else if isOpen || toggle == nil {
            open
        } else {
            closed
        }
    }

    private var closed: some View {
        let words = HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
            Text(verbatim: width.map { WholeWordText.cut(oneLine, font: Self.native, width: $0 - Self.moreWidth - Space.s8) } ?? oneLine)
                .foregroundStyle(ink)
                .lineLimit(1)
                .accessibilityLabel(oneLine)
            // Its weight tells it from the words it follows; in full ink it was louder than they are.
            Text(Self.more).fontWeight(.medium).foregroundStyle(isOver ? tokens.text : tokens.muted).fixedSize()
        }
        .font(Self.font)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        return Group {
            if hover != nil {
                button(label: "Show description") { words }.highlightOnHover { isOver = $0 }
            } else {
                words
            }
        }
    }

    private func button<Label: View>(label: LocalizedStringKey, @ViewBuilder _ content: @escaping () -> Label) -> some View {
        NewHomeButton(shaped: true, radius: Radius.chip, chromeInset: -Space.s4, action: act, label: content)
            .accessibilityLabel(label)
            .accessibilityIdentifier("course.description.\(planID)")
    }

    @ViewBuilder private var open: some View {
        let words = Group {
            if hover?.holdsText == true {
                NewCourseDescriptionText(
                    text: text, marks: marks?.places(in: text) ?? [], markInk: NSColor(tokens.courseMark), less: toggle == nil ? "" : Self.less, ink: NSColor(ink), quietInk: NSColor(quietInk),
                    fold: toggle.map { _ in FoldClick(height: .greatestFiniteMagnitude, action: { act() }) }
                )
            } else {
                Text(whole)
                    .font(Self.font)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: NewCoursePlanLook.noteMeasure, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        if hover != nil, toggle != nil {
            words.background {
                // The keyboard's and VoiceOver's way to fold it.
                button(label: "Hide description") { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
        } else {
            words
        }
    }

    private var marked: AttributedString { tokens.marking(marks?.places(in: text), in: text) }

    private var whole: AttributedString {
        var words = marked, less = AttributedString(toggle == nil ? "" : Self.less)
        words.foregroundColor = ink
        less.foregroundColor = quietInk
        return words + less
    }

    private func act() {
        NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) { toggle?() }
    }
}

/// The open description's words as AppKit text, which tells a click from a drag: SwiftUI's selectable text keeps
/// every click for itself, so nothing under or over it could fold the description.
struct NewCourseDescriptionText: NSViewRepresentable {
    let text: String
    /// What a search found, in UTF-16.
    var marks: [Range<Int>] = []
    var markInk = NSColor.clear
    /// Follows the text, and is not part of it.
    var less = ""
    let ink: NSColor
    var quietInk = NSColor.secondaryLabelColor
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
        let words = NSMutableAttributedString(string: text, attributes: [.font: NewCoursePlanLook.font, .foregroundColor: ink])
        for mark in marks { words.addAttribute(.backgroundColor, value: markInk, range: NSRange(mark)) }
        words.append(NSAttributedString(string: less, attributes: [.font: NewCoursePlanLook.font, .foregroundColor: quietInk]))
        guard view.shown != words else { return }
        view.shown = words
        view.textStorage?.setAttributedString(words)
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
        var shown: NSAttributedString?

        /// Tab goes on to the next file; the button under the text is the keyboard's way in.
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
