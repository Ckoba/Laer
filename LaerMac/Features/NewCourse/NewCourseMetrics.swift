import SwiftUI

/// Sizes of the redesigned Course screens that depend on the width of the pane they sit in (the pane
/// is narrower when the reader is open or the window is half a screen).
enum NewCourseMetrics {
    static let wide: CGFloat = 960
    static let half: CGFloat = 600
    /// The Plans column at full width.
    static let planColumn: CGFloat = 660
    /// Resources rows stop here so the hover actions stay near the names.
    static let resourcesMax: CGFloat = 760
    static let spineWidth: CGFloat = 64
    /// The text edge to the spine's right edge: the raised card's bleed (18 pt at full width, where the spine
    /// shows) plus 16 pt clear of the card's edge, so the next plan's date has the room every other date has.
    static let spineGap: CGFloat = 18 + 16
    static let railInset: CGFloat = 4
    /// A topic header's row in the Plans list, below its scroll marker.
    nonisolated static let topicHeaderHeight: CGFloat = 24
    static let railWidth: CGFloat = 24
    /// What the rail takes at the pane's leading edge (owner, 7 Dec 2026: far left of the content): its inset
    /// and the widest a tick grows (the current plan's under the pointer, wider than the rail at rest), 4 pt
    /// clear, then the topic chevrons' 24 pt column, which hangs left of the plans' text.
    static let railClearance: CGFloat = railInset + max(railWidth, NewCourseRailGeometry.widest) + 4 + 24

    /// Where the plans' text starts below the full width, clear of the rail and its chevrons.
    static func plansLeading(for width: CGFloat) -> CGFloat { max(edge(for: width), railClearance) }

    /// Space after the plans' text below the full width: at half screen as much as before it, so the card
    /// sits centred with the same space either side.
    static func plansTrailing(for width: CGFloat) -> CGFloat { width >= half ? railClearance : edge(for: width) }

    /// The one leading edge of the head and of the text beside the reader.
    static func edge(for width: CGFloat) -> CGFloat {
        width >= wide ? 28 : width >= half ? 42 : 28
    }

    /// How far a raised card reaches past its text on each side.
    static func cardBleed(for width: CGFloat) -> CGFloat { width < half ? 14 : 18 }

    /// Space after the text on the trailing side, which keeps the card clear of the rail.
    static func trailingInset(for width: CGFloat) -> CGFloat {
        width >= wide ? 28 : width >= half ? 42 : 44
    }
}

/// How often parts of the Plans list redraw or are measured again, counted in Debug builds only, so a
/// spec can check that scrolling moves the overview's mark and redraws or re-measures no plan or file.
@MainActor enum NewCourseRenders {
    enum Part: Hashable { case plan, file, currentMark, planPosition, openLabel
        /// One pass of the Plans position logic over everything reported since the last.
        case settle
        /// A plan's pin button drawn.
        case pin
        /// A file row's drawn save control (with its hover tracking and tooltip) built.
        case saveControl
        /// The Plans list looked at the clock (once a minute).
        case minute
        /// A check that a saved file is still on disk.
        case fileCheck
        /// One pass over every saved file to find which are still on disk, for Saved first and the Saved filter.
        case savedScan
        /// The course head's search field built, shown or not.
        case searchField
    }

    #if DEBUG
    static var counts: [Part: Int] = [:]
    /// The same counts per plan or row, so a spec can tell a first drawing from a redraw.
    static var itemCounts: [Part: [String: Int]] = [:]

    static func reset() {
        counts = [:]
        itemCounts = [:]
    }

    /// The most times any one plan or row was counted.
    static func most(_ part: Part) -> Int { itemCounts[part]?.values.max() ?? 0 }

    /// The last Plans list drawn, so a spec can read where its plans sit.
    static weak var positions: NewCoursePlanPositions?
    #endif

    static func track(_ positions: NewCoursePlanPositions) {
        #if DEBUG
        // A list an earlier spec let go of can still be drawn again (its model or clock changing) while a later
        // spec runs: only a list made after the one tracked takes its place.
        guard (self.positions?.serial ?? -1) <= positions.serial else { return }
        self.positions = positions
        #endif
    }

    static func note(_ part: Part, item: @autoclosure () -> String? = nil) {
        #if DEBUG
        counts[part, default: 0] += 1
        if let item = item() { itemCounts[part, default: [:]][item, default: 0] += 1 }
        #endif
    }
}
