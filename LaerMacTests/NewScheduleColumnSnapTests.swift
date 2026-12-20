import SwiftUI
import Testing
@testable import Laer

/// A week beside the reader at the 640 pt minimum scrolls sideways; it must rest on whole day columns.
struct NewScheduleColumnSnapTests {
    /// Seven 100 pt days after a 50 pt hour axis, 10 pt insets and 4 pt gaps, in a 285 pt viewport.
    private func week(viewport: CGFloat = 285) -> NewScheduleColumnSnap {
        let leadings = (0..<7).map { CGFloat(10 + 54 + $0 * 104) }
        return NewScheduleColumnSnap(
            leadings: leadings, widths: Array(repeating: 100, count: 7), inset: 10, viewport: viewport,
            contentWidth: 10 + 54 + 7 * 104 - 4 + 10
        )
    }

    @Test func everyRestingOffsetIsTheStartOrAColumnsLeadingEdge() {
        let snap = week()
        #expect(snap.isActive)
        let columnEdges = (0..<7).map { CGFloat(64 + $0 * 104) }
        #expect(snap.stops.allSatisfy { $0 == 0 || columnEdges.contains($0) })
        // The end of the week rests on a column too, with the tail padded rather than a column cut.
        let end = snap.stops.last ?? 0
        #expect(columnEdges.contains(end))
        #expect(end + snap.viewport == snap.contentWidth + snap.trailingPadding)
        #expect(snap.trailingPadding >= 0 && snap.trailingPadding < 104)
        for offset in stride(from: CGFloat(0), through: 700, by: 13) {
            #expect(snap.stops.contains(snap.snapped(offset)))
        }
    }

    @Test func aDayOpensWholeAndAtAColumnBoundaryWhereTheViewportCutItBefore() throws {
        let snap = week()
        // Wednesday sits at 272..372: a minimal scroll left it flush at the trailing edge and Monday cut.
        let stop = try #require(snap.stop(forColumn: 2, from: 0))
        #expect(stop == 168) // Tuesday's leading edge: Tuesday and Wednesday whole, Thursday partly
        #expect(snap.stops.contains(stop))
        #expect(272 >= stop && 372 <= stop + snap.viewport)
        // Monday and Tuesday are whole from the start, so nothing moves.
        #expect(snap.stop(forColumn: 0, from: 0) == nil)
        #expect(snap.stop(forColumn: 1, from: 0) == nil)
    }

    @Test func aColumnToTheLeftComesToTheLeadingEdgeAndAWholeOneStaysPut() throws {
        let snap = week()
        let stop = try #require(snap.stop(forColumn: 0, from: 366))
        #expect(stop == 64)
        #expect(snap.stop(forColumn: 3, from: 262) == nil)
    }

    @Test func aWeekWhoseColumnsChangeWidthRestsOnAWholeColumnAgain() throws {
        let snap = week()
        // Saturday was brought in while the columns were narrower; now it would be cut, and the leading day with it.
        let kept = try #require(snap.rest(from: 340, showing: 5))
        #expect(snap.stops.contains(kept))
        #expect(584 >= kept && 684 <= kept + snap.viewport)
        // After a scroll by hand, the nearest column's edge.
        #expect(snap.rest(from: 180, showing: nil) == 168)
        #expect(snap.rest(from: 5, showing: nil) == 0)
    }

    @Test func aViewportNarrowerThanAColumnDoesNotSnap() {
        let snap = week(viewport: 100)
        #expect(!snap.isActive)
        #expect(snap.stops.isEmpty && snap.trailingPadding == 0)
    }
}
