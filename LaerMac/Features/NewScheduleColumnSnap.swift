import SwiftUI

/// Where a sideways-scrolling week may rest: the start, or with a day column's leading edge on the viewport's, so
/// the leading edge is never a half-cut day (the gap before the column hides the day ahead of it). The way macOS Calendar's week view scrolls
/// by days. The end of the week keeps that rule by padding the content's tail (under one column) instead of
/// resting on a cut one.
struct NewScheduleColumnSnap: Equatable {
    /// Each day column's leading edge and width in content coordinates, the leading inset included.
    let leadings: [CGFloat]
    let widths: [CGFloat]
    let inset: CGFloat
    let viewport: CGFloat
    /// The content's width, insets included, before the tail padding.
    let contentWidth: CGFloat

    private static let tolerance: CGFloat = 0.5

    /// Snapping applies where the week scrolls and a day column with its margins fits the viewport.
    var isActive: Bool {
        guard let widest = widths.max(), leadings.count == widths.count else { return false }
        return contentWidth > viewport + Self.tolerance && viewport >= widest + inset
    }

    private var columnStops: [CGFloat] {
        ([0] + leadings.map { max(0, $0) }).sorted().reduce(into: [CGFloat]()) { stops, stop in
            if let last = stops.last, stop - last <= Self.tolerance { return }
            stops.append(stop)
        }
    }

    /// Extra room after the last day, so the last stop the week can rest on is a column's leading edge.
    var trailingPadding: CGFloat {
        guard isActive else { return 0 }
        let maximum = contentWidth - viewport
        guard let stop = columnStops.first(where: { $0 >= maximum - Self.tolerance }) else { return 0 }
        return max(0, stop - maximum)
    }

    /// The offsets the week rests on, in order.
    var stops: [CGFloat] {
        guard isActive else { return [] }
        let maximum = contentWidth + trailingPadding - viewport
        return columnStops.filter { $0 <= maximum + Self.tolerance }
    }

    func snapped(_ offset: CGFloat) -> CGFloat {
        Self.nearest(in: stops, to: offset) ?? offset
    }

    /// The stop closest to `offset`, or nil when there are none.
    static func nearest(in stops: [CGFloat], to offset: CGFloat) -> CGFloat? {
        stops.min { abs($0 - offset) < abs($1 - offset) }
    }

    /// The offset that brings a column wholly into view from `current`, or nil when it already is. A column to
    /// the left comes to the leading edge; one to the right moves only as far as it takes to fit.
    func stop(forColumn index: Int, from current: CGFloat) -> CGFloat? {
        guard isActive, leadings.indices.contains(index) else { return nil }
        let leading = leadings[index]
        let trailing = leading + widths[index]
        if current <= leading + Self.tolerance, trailing <= current + viewport + Self.tolerance { return nil }
        let stops = stops
        let reachable = stops.filter { $0 <= leading + Self.tolerance }
        if leading < current { return reachable.last }
        return reachable.first { trailing <= $0 + viewport + Self.tolerance } ?? reachable.last
    }

    /// The stop the week rests on once its columns change width under it (events arriving, a resize). `day` is the
    /// day last brought into view, kept whole; nil after a scroll by hand, which keeps the nearest column's edge.
    func rest(from offset: CGFloat, showing day: Int?) -> CGFloat? {
        guard isActive else { return nil }
        let nearest = snapped(offset)
        return day.flatMap { stop(forColumn: $0, from: nearest) } ?? nearest
    }
}

struct NewScheduleColumnScroll: ScrollTargetBehavior {
    let stops: [CGFloat]

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard let stop = NewScheduleColumnSnap.nearest(in: stops, to: target.rect.minX) else { return }
        target.rect.origin.x = stop
    }
}

/// The sideways offset, kept where a change does not redraw the schedule.
final class NewScheduleScrollOffset {
    var value: CGFloat = 0
    /// The day last brought into view and the offset that did it.
    var landing: (day: Date, offset: CGFloat)?

    /// That day, unless the week was scrolled by hand since.
    var landedDay: Date? { landing.flatMap { abs($0.offset - value) <= 1 ? $0.day : nil } }
}
