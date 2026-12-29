import AppKit
import SwiftUI

/// One selected pill shared by all segments of a segmented control, so a click slides it to the
/// new segment instead of the old segment losing its fill and the new one gaining it.
///
/// Each segment marks itself with `segmentPillAnchor(_:)`; the control draws the pill once with
/// `segmentPill(selection:pill:)`. A selection change slides the pill only when it is made through
/// `SegmentSlide.change`, from a pointer click, with Reduce Motion off. The request travels with
/// that one change's transaction, so a click that changes nothing leaves nothing behind for the
/// next change. Keyboard changes, and changes made anywhere else, snap.
enum SegmentSlide {
    /// A short spring with no overshoot: tabs are switched many times a day.
    static let animation: Animation = .spring(duration: 0.22, bounce: 0)

    /// Whether a change made now should slide the pill.
    static func slides(pointer: Bool, reduceMotion: Bool) -> Bool {
        pointer && !reduceMotion
    }

    /// The transaction a selection change runs in. Nothing but the pill reads it.
    static func transaction(pointer: Bool, reduceMotion: Bool) -> Transaction {
        var transaction = Transaction()
        transaction[SlidesKey.self] = slides(pointer: pointer, reduceMotion: reduceMotion)
        return transaction
    }

    /// Changes the selection, sliding the pill if the current event is a pointer click.
    @MainActor static func change(reduceMotion: Bool, _ change: () -> Void) {
        withTransaction(transaction(pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion), change)
    }

    fileprivate struct SlidesKey: TransactionKey {
        static let defaultValue = false
    }
}

extension Transaction {
    /// Whether this change slides a segmented control's pill.
    var slidesSegment: Bool { self[SegmentSlide.SlidesKey.self] }
}

private struct SegmentPillAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct SegmentPillModifier<Selection: Equatable, Pill: View>: ViewModifier {
    let selection: Selection
    let pill: () -> Pill

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(SegmentPillAnchorKey.self) { anchor in
                GeometryReader { proxy in
                    if let anchor {
                        let frame = proxy[anchor]
                        pill()
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
                // Only a selection change is decided here; other changes keep their own animation.
                .transaction(value: selection) { transaction in
                    transaction.animation = transaction.slidesSegment ? SegmentSlide.animation : nil
                    transaction.disablesAnimations = !transaction.slidesSegment
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

extension View {
    /// Marks this segment as the one the control's shared pill sits under while `selected`.
    func segmentPillAnchor(_ selected: Bool) -> some View {
        anchorPreference(key: SegmentPillAnchorKey.self, value: .bounds) { selected ? $0 : nil }
    }

    /// Draws `pill` once, under the segment marked by `segmentPillAnchor(true)`. A change of
    /// `selection` made through `SegmentSlide.change` from a click slides it there; any other
    /// change moves it at once.
    func segmentPill<Selection: Equatable, Pill: View>(
        selection: Selection, @ViewBuilder pill: @escaping () -> Pill
    ) -> some View {
        modifier(SegmentPillModifier(selection: selection, pill: pill))
    }
}

/// A segment of a filter bar: the notification filters and the course tabs (owner, 8 Dec 2026:
/// the course tab switcher matches the notification filter bar). The selected segment draws no fill of its
/// own: the bar's one `FilterSegmentPill` sits under it and slides. Others show a press or keyboard fill; the
/// pointer only brightens their ink, as the bar already has a shape of its own.
struct FilterSegmentStyle: ButtonStyle {
    let tokens: NewUITokens
    let selected: Bool
    let focused: Bool
    /// The ink at rest when the bar sits on a surface that needs another than the usual one.
    var restingInk: Color?
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let atRest = !selected && !focused && !hovered
        let fill = selected ? .clear : tokens.notificationFilterFill(selected: false, focused: focused,
                                                                     pressed: configuration.isPressed)
        configuration.label
            .foregroundStyle((atRest ? restingInk : nil)
                ?? tokens.notificationFilterInk(selected: selected, focused: focused, hovered: hovered))
            .background(shape.fill(fill))
            .contentShape(shape)
            .highlightOnHover { hovered = $0 }
    }
}

/// The flat pill under a filter bar's selected segment, drawn once through `segmentPill(selection:pill:)`
/// so it slides between segments: the course tabs' fill, with no shadow (audit, 22 Dec 2026).
struct FilterSegmentPill: View {
    let tokens: NewUITokens
    /// The selected segment has keyboard focus: the pill deepens a little, never a second raised segment.
    var focused = false

    var body: some View {
        Capsule()
            .fill(tokens.notificationFilterFill(selected: true, focused: focused, pressed: false))
    }
}

/// A segment's word: medium when chosen, regular otherwise, always in the medium word's room so choosing moves nothing.
struct SegmentTitle: View {
    let title: Text
    let size: NewUITokens.TextSize
    let selected: Bool

    init(_ title: String, size: NewUITokens.TextSize = .control, selected: Bool) {
        self.init(Text(title), size: size, selected: selected)
    }

    init(_ title: Text, size: NewUITokens.TextSize = .control, selected: Bool) {
        self.title = title
        self.size = size
        self.selected = selected
    }

    var body: some View {
        title.font(NewUITokens.font(size, .medium)).hidden()
            .overlay { title.font(NewUITokens.font(size, selected ? .medium : .regular)).fixedSize() }
    }
}

/// The flat segmented switch: one capsule on the tint, the chosen segment on a slightly stronger fill that
/// slides to a clicked one, the others muted (a course's tabs).
struct NewSegmentSwitch<Value: Hashable>: View {
    let tokens: NewUITokens
    @Binding var selection: Value
    let items: [(value: Value, title: String)]
    var identifier: (String) -> String = { _ in "" }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(items, id: \.value) { item in
                let selected = selection == item.value
                // The selected fill is the switch's one pill, which slides to a clicked segment.
                NewHomeButton(selected: selected, selectionIsPill: true, radius: Radius.popover, action: {
                    SegmentSlide.change(reduceMotion: reduceMotion) { selection = item.value }
                }) {
                    SegmentTitle(item.title, size: .caption, selected: selected)
                        .foregroundStyle(selected ? tokens.text : tokens.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, Space.s8)
                        .frame(height: Size.controlSmall)
                }
                .segmentPillAnchor(selected)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(item.title))
            }
        }
        .segmentPill(selection: selection) { Capsule().fill(tokens.switchChosen) }
        .padding(Space.s2)
        .background(Capsule().fill(tokens.switchTrack))
        .accessibilityElement(children: .contain)
    }
}
