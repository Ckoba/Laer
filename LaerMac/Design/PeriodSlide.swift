import SwiftUI

/// Slides content to its next or previous page when the person clicks: a schedule's grid to a new
/// week or day (‹, › or Today), and Home's lecture card to a newly chosen plan. The old page leaves
/// toward the side the new one pushes it to, in the direction of time. Keyboard changes and Reduce
/// Motion snap, as does any change made without `PeriodSlide.change`.
enum PeriodSlide {
    /// What a change slides. Each surface slides only for its own changes, so a click that picks a
    /// plan does not also animate the schedule it was made in.
    enum Target: Hashable {
        case schedule
        case lecture
    }

    /// A page-sized move, so a slower spring than a control's, settling with no overshoot.
    static let animation: Animation = .spring(duration: 0.38, bounce: 0)

    /// The transaction a change runs in. Only the target's slide animates: everything else the
    /// change touches (labels, selection, side panels) still updates at once.
    static func transaction(_ target: Target, pointer: Bool, reduceMotion: Bool) -> Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        transaction[SlidesKey.self] = SegmentSlide.slides(pointer: pointer, reduceMotion: reduceMotion) ? target : nil
        return transaction
    }

    /// Makes a change, sliding `target` if the current event is a pointer click.
    @MainActor static func change(_ target: Target, reduceMotion: Bool, _ change: () -> Void) {
        withTransaction(transaction(target, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion), change)
    }

    fileprivate struct SlidesKey: TransactionKey {
        static let defaultValue: Target? = nil
    }
}

extension Transaction {
    /// The surface this change slides to a new page, if any.
    var pageSlide: PeriodSlide.Target? { self[PeriodSlide.SlidesKey.self] }
}

/// The pages a surface has shown and which way each one came in and went out. A reference the
/// surface keeps across updates: a page's exit is fixed by the change that removes it, which comes
/// after the page was last drawn, and never changes after that, so a quick ›, ›, ‹ cannot turn
/// around a page that is already leaving.
final class PeriodSlideDirection {
    /// The identity of the page now shown. It changes only when the page does.
    private(set) var current = 0
    private var forward = true
    private var page: AnyHashable?
    private var group: AnyHashable?
    private var time: Date?
    private var entries: [Int: Bool] = [:]
    private var exits: [Int: Bool] = [:]

    /// Records the page now shown and when it falls, and returns its identity. A later page than
    /// the last one is a forward move; a page with no time keeps the last direction. A change of
    /// `group` (the calendar's Day or Week view) is not a new page: the content keeps its identity
    /// and updates in place, so the event that has keyboard focus keeps it.
    @discardableResult
    func show(_ page: AnyHashable, at time: Date?, group: AnyHashable? = nil) -> Int {
        defer {
            self.page = page
            self.group = group
            if let time { self.time = time }
        }
        guard let last = self.page, last != page, group == self.group else { return current }
        if let previous = self.time, let time, previous != time { forward = time > previous }
        exits[current] = forward
        current += 1
        entries[current] = forward
        // A slide lasts well under a second; a few pages back is all that can still be moving.
        entries = entries.filter { $0.key > current - 8 }
        exits = exits.filter { $0.key > current - 8 }
        return current
    }

    /// Whether page `identity` came in from the trailing side, as a later page does.
    func entersForward(_ identity: Int) -> Bool { entries[identity] ?? forward }
    /// Whether page `identity` leaves toward the leading side, as it does when a later page replaces it.
    func exitsForward(_ identity: Int) -> Bool { exits[identity] ?? forward }
}

private struct PeriodSlideTransition: Transition {
    let direction: PeriodSlideDirection
    let identity: Int

    func body(content: Content, phase: TransitionPhase) -> some View {
        let fraction: CGFloat = switch phase {
        case .willAppear: direction.entersForward(identity) ? 1 : -1
        case .didDisappear: direction.exitsForward(identity) ? -1 : 1
        case .identity: 0
        }
        content.visualEffect { content, proxy in
            content.offset(x: proxy.size.width * fraction)
        }
    }
}

extension View {
    /// Shows this view as the grid of `period`, sliding on a `.schedule` change from a click.
    /// The sliding pages are clipped at the grid's leading and trailing edges only: above and below,
    /// the mask reaches one whole grid height further, so a lifted event's shadow or anything else
    /// drawn past the grid's top or bottom is never cut.
    func periodSlide(_ period: Date, view: AnyHashable? = nil, direction: PeriodSlideDirection) -> some View {
        pageSlide(.schedule, page: period, at: period, group: view, direction: direction)
            .mask {
                GeometryReader { proxy in
                    Rectangle().padding(.vertical, -proxy.size.height)
                }
            }
    }

    /// Shows this view as `page`, which falls at `time`. A change of page made through
    /// `PeriodSlide.change(target, ...)` from a click slides the old page out and this one in;
    /// any other change swaps them at once. The caller clips.
    func pageSlide(
        _ target: PeriodSlide.Target, page: AnyHashable, at time: Date?, group: AnyHashable? = nil,
        direction: PeriodSlideDirection
    ) -> some View {
        let identity = direction.show(page, at: time, group: group)
        return ZStack {
            self
                .id(identity)
                .transition(PeriodSlideTransition(direction: direction, identity: identity))
        }
        .transaction { transaction in
            guard transaction.pageSlide == target else { return }
            transaction.animation = PeriodSlide.animation
            transaction.disablesAnimations = false
        }
    }
}
