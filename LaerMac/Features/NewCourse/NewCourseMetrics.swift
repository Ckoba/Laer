import SwiftUI

/// Sizes of the redesigned Course screens and the widths of the pane at which they change (it
/// is narrower when the reader is open or the window is half a screen).
enum NewCourseMetrics {
    /// The widest the Plans column gets, the dates' margin and the plans' text: beyond it lines would grow endless.
    static let planColumn: CGFloat = 1_100
    /// The least width of the Plans pane with the dates beside the plans; below it they stand over the titles.
    static let datesBeside: CGFloat = 560
    /// A topic's name: a label over its plans, clearly under the course's (16 pt) and their titles (15 pt). As large as
    /// the titles, the three read as equal.
    nonisolated static let topicSize: CGFloat = TypeScale.control
    /// A topic header's row in the Plans list.
    nonisolated static let topicHeaderHeight: CGFloat = 24
    /// The space between two plans, with a thin line in its middle; it is also the raised card's edge above and below.
    nonisolated static let betweenPlans: CGFloat = 2 * NewCoursePlanLook.bleed + 1
    /// Between two that say no more than what and when: in exam period a course is a list of those.
    nonisolated static let betweenTightPlans: CGFloat = 2 * NewCoursePlanLook.tightBleed + 1
    nonisolated static let underHeading: CGFloat = 20
    /// The raised card reaches up into it, and its shadow stays clear of the heading.
    nonisolated static let cardUnderHeading: CGFloat = 28
    nonisolated static let betweenTopics: CGFloat = 40
    /// Under a folded topic, which is one line.
    nonisolated static let belowFoldedTopic: CGFloat = 20
    /// The free room at the pane's edge that the ticks beside the list need; with less there are none.
    static let railRoom: CGFloat = 40

    /// What stays free on either side of the Plans column.
    struct Margins: Equatable {
        var leading: CGFloat
        var trailing: CGFloat

        /// Beside a file every point counts. A wide pane has the ticks, the hung chevrons and the raised card's edge before
        /// the column, so more room there than after it. In between the margins grow with the pane, and never jump.
        private static let steps: [(width: CGFloat, margins: Margins)] = [
            (360, .init(leading: Space.s12, trailing: 10)),
            (datesBeside, .init(leading: Space.pageEdge, trailing: Space.pageEdge)),
            (880, .init(leading: Space.pageEdge, trailing: Space.pageEdge)),
            (952, wide),
        ]
        static let wide = Margins(leading: 56, trailing: Space.s32)

        static func plans(in width: CGFloat) -> Margins {
            guard let above = steps.firstIndex(where: { width < $0.width }) else {
                // The column stops growing, and then stands in the middle.
                let leading = max(wide.leading, (width - planColumn) / 2)
                return .init(leading: leading, trailing: max(wide.trailing, width - planColumn - leading))
            }
            guard above > 0 else { return steps[0].margins }
            let (from, to) = (steps[above - 1], steps[above]), share = (width - from.width) / (to.width - from.width)
            // On half points: the column starts and ends on a pixel, wherever the pane's edge stops.
            func between(_ side: KeyPath<Margins, CGFloat>) -> CGFloat {
                let (from, to) = (from.margins[keyPath: side], to.margins[keyPath: side])
                return (2 * (from + (to - from) * share)).rounded() / 2
            }
            return .init(leading: between(\.leading), trailing: between(\.trailing))
        }

        /// The course's head keeps to the page's edge and gives way with the list in a narrow pane, on every tab: its controls
        /// stand still as the tab changes.
        static func head(in width: CGFloat) -> Margins { plans(in: min(width, datesBeside)) }
    }
}

extension View {
    /// The column of a list tab (Updates, Tasks, Calendar): from the head's leading edge to the window's trailing
    /// margin, like Finder and Mail lists, so dates and actions sit at the right edge (owner, 16 Dec 2026).
    func newCourseListColumn() -> some View {
        padding(.horizontal, Space.pageEdge)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A list ends at the window's lower edge as Home's do: softly, not through the middle of a line. Drawn over the list,
    /// since a mask would have the whole list drawn again at every step of a scroll.
    func newCourseFootFade(_ tokens: NewUITokens) -> some View {
        overlay(alignment: .bottom) {
            LinearGradient(colors: [tokens.canvas.opacity(0), tokens.canvas], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// How often parts of the Plans list redraw or are measured again, counted in Debug builds only, so a
/// spec can check that scrolling moves the ticks' marks and redraws or re-measures no plan or file.
@MainActor enum NewCourseRenders {
    enum Part: Hashable {
        /// A plan's height worked out from its texts, without laying it out.
        case planHeight
        case plan, planMeasure, file, currentMark, planPosition, openLabel
        /// A topic's heading drawn, in the list or pinned.
        case heading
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
        /// The whole Plans list laid out.
        case list
        /// The course head's search field built, shown or not.
        case searchField
        /// An offline-files control body built.
        case offlineControl
        /// One saved-copy check inside `OfflineFileSaves.savedCopies`.
        case offlineCopyCheck
        /// One count of the files on disk while a save runs.
        case offlineCount
        /// A lookup of which plan to mark for the open file and scroll position.
        case markedPlanLookup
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

/// The type of a topic's heading, which steps down until its whole name fits its line. Measurements are kept by text and
/// size, so dragging the divider reuses them.
@MainActor enum NewCoursePlanType {
    /// Largest first.
    static let steps: [CGFloat] = [NewCourseMetrics.topicSize, NewCourseMetrics.topicSize - 1]

    /// Measured text can come out a hair wider on screen than in AppKit.
    private static let slack: CGFloat = 2

    static func size(title: String, tracking: CGFloat = 0, room: CGFloat) -> CGFloat {
        steps.first { need(title, size: $0, tracking: tracking) + slack <= room } ?? steps[steps.count - 1]
    }

    static func need(_ title: String, size: CGFloat, tracking: CGFloat) -> CGFloat {
        let key = "\(size)|\(tracking)|\(title)" as NSString
        if let hit = cache.object(forKey: key) { return CGFloat(hit.doubleValue) }
        let width = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .kern: tracking]).width
        cache.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()
}
