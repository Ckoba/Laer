import SwiftUI

/// Sizes of the redesigned Course screens that depend on the width of the pane they sit in (the pane
/// is narrower when the reader is open or the window is half a screen).
enum NewCourseMetrics {
    static let wide: CGFloat = 960
    static let half: CGFloat = 600
    /// The Plans column at full width.
    static let planColumn: CGFloat = 660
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
    /// Below half screen, a search with no rail and no chevrons gives the gutter back: the text starts where the
    /// trailing side's does, so the card's edges sit on the head's edge on both sides.
    static func plansLeading(for width: CGFloat, railless: Bool = false) -> CGFloat {
        railless && width < half ? plansTrailing(for: width) : max(edge(for: width), railClearance)
    }

    /// Space after the plans' text below the full width: at half screen as much as before it, so the card
    /// sits centred with the same space either side.
    /// Below half screen the raised card, which reaches `cardBleed` past the text, ends at the page edge
    /// instead of 6 pt from the window's.
    static func plansTrailing(for width: CGFloat) -> CGFloat {
        width >= half ? railClearance : edge(for: width) + cardBleed(for: width)
    }

    /// The one leading edge of the head and of the text beside the reader.
    static func edge(for width: CGFloat) -> CGFloat {
        Space.pageEdge
    }

    /// How far a raised card reaches past its text on each side.
    static func cardBleed(for width: CGFloat) -> CGFloat { width < half ? 14 : 18 }

    /// Space after the text on the trailing side, matching the leading page edge.
    static func trailingInset(for width: CGFloat) -> CGFloat {
        Space.pageEdge
    }
}

extension View {
    /// The column of a list tab (Updates, Tasks, Calendar): from the head's leading edge to the window's trailing
    /// margin, like Finder and Mail lists, so dates and actions sit at the right edge (owner, 16 Dec 2026).
    func newCourseListColumn(width: CGFloat) -> some View {
        padding(.leading, NewCourseMetrics.edge(for: width))
            .padding(.trailing, NewCourseMetrics.trailingInset(for: width))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How often parts of the Plans list redraw or are measured again, counted in Debug builds only, so a
/// spec can check that scrolling moves the overview's mark and redraws or re-measures no plan or file.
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
        /// The overview beside the list built.
        case overview
        /// The overview scrolled to the plan in view.
        case overviewScroll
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
        /// A linear scan of one plan's elements when looking up a file's plan.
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

/// In a narrow column a title keeps whole words when possible. A sticky topic needs its entire line.
/// Cache measurements by text and font so dragging the divider reuses them.
@MainActor enum NewCoursePlanType {
    enum Role { case next, plan, topic }

    /// Largest first. The next plan keeps clear of the plan titles under it (16) and a topic keeps clear of
    /// the 14 pt content, so the hierarchy holds at the smallest step.
    static func steps(_ role: Role) -> [CGFloat] {
        switch role {
        case .next: Array(stride(from: TypeScale.display, through: TypeScale.display - 8, by: -2))
        case .plan: [TypeScale.subheading, TypeScale.subheading - 1]
        case .topic: [TypeScale.heading, TypeScale.heading - 2, TypeScale.heading - 3]
        }
    }

    /// Below this width of text the Plans list packs tighter: the pin sits flush against the title and a time
    /// and date that do not share a line take one each.
    static let narrow: CGFloat = 300

    /// Measured text can come out a hair wider on screen than in AppKit, so a word needs this much slack.
    private static let slack: CGFloat = 2

    /// The step for `title` in a line `room` wide.
    static func size(
        _ role: Role, title: String, weight: NSFont.Weight, tracking: CGFloat = 0, room: CGFloat
    ) -> CGFloat {
        let steps = steps(role)
        for step in steps where need(role, title: title, size: step, weight: weight, tracking: tracking) + slack <= room {
            return step
        }
        return steps[steps.count - 1]
    }

    /// The width the title needs at `size`: its whole line for a topic, otherwise its longest unbreakable word.
    static func need(_ role: Role, title: String, size: CGFloat, weight: NSFont.Weight, tracking: CGFloat) -> CGFloat {
        let key = "\(role)|\(size)|\(weight.rawValue)|\(tracking)|\(title)" as NSString
        if let hit = cache.object(forKey: key) { return CGFloat(hit.doubleValue) }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .kern: tracking,
        ]
        let width: CGFloat
        if role == .topic {
            width = (title as NSString).size(withAttributes: attributes).width
        } else {
            width = pieces(title).map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        }
        cache.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }

    /// Where a line can break: after a space or a hyphen or dash, which stays with the piece before it.
    static func pieces(_ title: String) -> [String] {
        var result: [String] = [], current = ""
        for character in title {
            if character.isWhitespace {
                if !current.isEmpty { result.append(current) }
                current = ""
            } else {
                current.append(character)
                if "-–—".contains(character) { result.append(current); current = "" }
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()
}
