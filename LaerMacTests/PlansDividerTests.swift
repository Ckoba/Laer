import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// The divider between Plans and an open file, dragged with the mouse in Laer's own window.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct PlansDividerTests {
    /// Every step used to work out the height of every plan of the course. Those far from the window now keep theirs until
    /// the divider is let go, and find the new one without a freeze and without moving what is on screen.
    @Test func draggingTheDividerWorksOutOnlyThePlansNearTheWindow() async throws {
        try await withSplit(plans: 80) { split in
            let positions = split.positions
            let expected = try await split.listHeight(after: 36)
            let id = try #require(positions.current), top = try #require(positions.top(of: id))
            let distant = Set(positions.tops.keys.filter { !positions.isDrawn($0) }.map(String.init))
            try #require(distant.count > 50)
            try split.press()
            for step in 1...3 {
                NewCourseRenders.reset()
                try await split.drag(by: CGFloat(step) * 12)
                await split.turn()
                #expect(NewCourseRenders.counts[.minute, default: 0] > 0, "step \(step) gave the list no new width")
                let worked = distant.intersection((NewCourseRenders.itemCounts[.planHeight] ?? [:]).keys)
                #expect(worked.isEmpty, "step \(step) worked out \(worked.count) distant plans")
            }
            NewCourseRenders.reset()
            try split.release()
            split.host.layoutSubtreeIfNeeded()
            #expect(NewCourseRenders.counts[.planHeight, default: 0] < distant.count / 2, "letting go worked out all plans at once")
            try await split.untilHeightsAreFound {
                #expect(abs((positions.top(of: id) ?? .infinity) - top) <= 1, "the list moved to \(positions.top(of: id) ?? -1)")
            }
            #expect(distant.allSatisfy { NewCourseRenders.itemCounts[.planHeight]?[$0] == 1 })
            #expect(abs(split.listHeight - expected) < 1, "the list is \(split.listHeight) tall, not \(expected)")
        }
    }

    /// A mouse says where it is twice as often as the screen draws. Each time laid the whole window out, and every second
    /// picture came too late.
    @Test func theDividerMovesOnceForEachPicture() {
        let steps = ReaderResizeSteps()
        var moves: [CGFloat] = []
        for distance in [1, 2, 3] { steps.take(CGFloat(distance)) { moves.append($0) } }
        #expect(moves == [1], "the first is seen at once, the others wait for the next picture")
        steps.takeLast()
        steps.takeLast()
        #expect(moves == [1, 3])
        steps.take(4) { moves.append($0) }
        steps.stop()
        steps.takeLast()
        #expect(moves == [1, 3], "nothing moves once the divider is let go")
        steps.take(5) { moves.append($0) }
        steps.take(6) { moves.append($0) }
        steps.finish(7) { moves.append($0) }
        steps.takeLast()
        #expect(moves == [1, 3, 5, 7], "it ends where the pointer let go, once")
    }

    /// The pointer goes on between the last place a drag tells of and the one where it lets go.
    @Test func theDividerEndsWherePointerLetsGo() async throws {
        try await withSplit(plans: 12) { split in
            try split.press()
            try await split.drag(by: 12)
            let width = split.readerWidth
            try split.release(at: 40)
            await split.turn()
            #expect(abs(split.readerWidth - (width - 28)) < 0.01, "let go 40 pt along, the divider went \(12 + width - split.readerWidth)")
        }
    }

    /// The width was kept in points: a file narrowed in a small window was a thin strip in full screen (owner, 29 Dec 2026).
    @Test func aDraggedFileKeepsItsShareAsTheWindowAndTheSidebarChange() async throws {
        try await withSplit(plans: 12, width: 1_100) { split in
            @MainActor func file() -> CGFloat { split.host.bounds.width - Size.frameEdge - split.reader }
            try split.press()
            try await split.drag(by: 100)
            try split.release()
            try await quietRenders(in: split.host)
            // The share that was kept, not one worked out from the width on screen: that is in whole pixels, and a wider window
            // would make its rounding larger too.
            let dragged = file(), share = try #require(split.model.reader.share)
            try #require(share > 0.45 && share < 0.55 && abs(dragged - share * split.splitWidth) < 1)
            for (width, sidebar) in [(1_800, true), (1_800, false), (1_100, false), (1_100, true)] {
                split.window.setContentSize(CGSize(width: width, height: 860))
                split.preferences.set(sidebar, forKey: "showsSidebar")
                await waitUntil {
                    split.host.layoutSubtreeIfNeeded()
                    return abs(split.splitWidth - (CGFloat(width) - Size.frameEdge - (sidebar ? Size.sidebar : 56))) < 1
                }
                try await quietRenders(in: split.host)
                #expect(abs(file() - share * split.splitWidth) < 1, "\(width), sidebar \(sidebar): \(file()) of \(split.splitWidth)")
            }
            #expect(abs(file() - dragged) < 1)
            // Dragged on past the least it can have, it is no less than what is seen once there is room.
            try split.press()
            try split.move(by: 400)
            try split.release(at: 400)
            await split.turn()
            #expect(abs(split.readerWidth - ReaderSweepLayout.minimumReaderWidth) < 0.01)
        }
    }

    /// The press readies the window for the first step. A click, or a hand that trembles, still moves nothing and does not fix
    /// the reader's width, and the list is told that the divider is held from the press on.
    @Test func aClickOnTheDividerMovesNothing() async throws {
        try await withSplit(plans: 48) { split in
            split.model.reader.share = nil
            try await quietRenders(in: split.host)
            let edge = split.reader
            try split.press()
            for _ in 0..<200 where !split.positions.isResizing { try await Task.sleep(for: .milliseconds(5)); await split.turn() }
            #expect(split.positions.isResizing, "the list does not know that the divider is held")
            try split.move(by: 0.5)
            await split.turn()
            #expect(abs(split.reader - edge) < 0.1)
            try split.release(at: 0.5)
            for _ in 0..<200 where split.positions.isResizing { try await Task.sleep(for: .milliseconds(5)); await split.turn() }
            #expect(!split.positions.isResizing)
            #expect(split.model.reader.share == nil, "a click fixed the reader at \(split.readerWidth)")
            try await quietRenders(in: split.host)
            #expect(split.reader == edge)
        }
    }

    /// A plan whose height stays the same is drawn at the new width ahead of its row in the list. Back at the first width
    /// there was nothing left for the row to take, and the plan stayed as narrow as it was drawn.
    @Test func thePlansAreAsWideAsBeforeWithTheDividerBackWhereItWas() async throws {
        try await withSplit(plans: 48) { split in
            @MainActor func plans(_ view: NSView) -> [NewCoursePlanHostView] {
                ((view as? NewCoursePlanHostView).map { [$0] } ?? []) + view.subviews.flatMap(plans)
            }
            // How much wider or narrower than its row each plan is drawn.
            @MainActor func ahead() -> [CGFloat] {
                plans(split.host).compactMap { plan in plan.subviews.first.map { $0.frame.width - plan.bounds.width } }
            }
            try #require(ahead().count > 4 && ahead().allSatisfy { $0 == 0 })
            @MainActor func drawn() -> [CGFloat] { plans(split.host).compactMap { $0.subviews.first?.frame.width } }
            let width = try #require(drawn().first)
            try split.press()
            for distance in [4, 8, 12, 16, 20] { try await split.drag(by: CGFloat(distance)); await split.turn() }
            try #require(ahead().contains { $0 != 0 }, "no plan was drawn ahead of its row")
            for distance in [10, 0] { try await split.drag(by: CGFloat(distance)); await split.turn() }
            // Held, the divider stands `ReaderDrag.readying` off its place.
            // A row that took another height on the way may have yet to go back.
            #expect(drawn().allSatisfy { abs($0 - width) <= ReaderDrag.readying * 1.01 }, "plans are \(drawn().filter { $0 != width }) wide, not \(width)")
            try split.release()
            try await split.untilHeightsAreFound {}
            try await quietRenders(in: split.host)
            #expect(ahead().allSatisfy { $0 == 0 }, "let go, plans are \(ahead().filter { $0 != 0 }) wider than their rows")
        }
    }

    enum Edge: CaseIterable { case divider, sidebar, window }

    /// A step used to go through every row of the course, twice, whatever moved the list's edge: more than a frame's time
    /// with a semester's plans, and only the divider spared the plans out of sight. Now a step lays the list out once and
    /// asks nothing of a row far from the window, which follows when the edge has come to rest.
    @Test(arguments: Edge.allCases) func aStepAsksNothingOfTheRowsOutOfSight(_ edge: Edge) async throws {
        try await withSplit(plans: 80) { split in
            let positions = split.positions
            let id = try #require(positions.current), top = try #require(positions.top(of: id)), height = split.window.frame.height
            let isFar = { (top: CGFloat) in top < -height || top > 2 * height }
            let plans = Set(positions.tops.filter { isFar($0.value) }.keys.map(String.init))
            // The pinned heading is drawn again over the list.
            let pinned = Set(positions.pinned.places.map(\.marker))
            let sections = Set(positions.headerTops.filter { isFar($0.value) }.keys).subtracting(pinned)
            let topics = Set(split.topics.filter { sections.contains($0.key) }.values)
            try #require(plans.count > 40 && topics.count > 4)
            let before = split.reader
            if edge == .divider { try split.press() }
            // On a busy Mac a step can take longer than the list waits: it follows when the test says so.
            positions.widthPause = .seconds(600)
            var worst = 0, steps = 0, reach: CGFloat = 0
            for step in 1...12 {
                NewCourseRenders.reset()
                let last = split.reader
                switch edge {
                case .divider: try await split.drag(by: CGFloat(step) * 6)
                // No notice of a resize: a window zoomed or tiled gives none.
                case .window: split.window.setContentSize(CGSize(width: 1440 - step * 8, height: Int(height)))
                // Back and forth. However few pictures a busy Mac shows of a slide, each turn is a step.
                case .sidebar: if step % 3 == 1 { split.preferences.set(step % 2 == 0, forKey: "showsSidebar") }
                }
                await split.turn()
                if edge == .sidebar {
                    try await Task.sleep(for: .milliseconds(12))
                    // Each turn of the sidebar is seen to move the list before the next, the first by more than a little.
                    let deadline = ContinuousClock.now + .seconds(30)
                    @MainActor func hasMoved() -> Bool {
                        NewCourseRenders.counts[.minute, default: 0] > 0 && abs(split.reader - last) > (step == 1 ? 20 : 0)
                    }
                    while step % 3 == 1, !hasMoved(), ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(2))
                        await split.turn()
                    }
                }
                reach = max(reach, abs(split.reader - before))
                steps += NewCourseRenders.counts[.minute, default: 0] > 0 ? 1 : 0
                // The sidebar may slide through several widths in one step of the test: the page is built once for each.
                // A window that gives no notice has moved the list before it hands it a width, and AppKit has a view that
                // moved laid out. Only from then on does the list know that its width is changing.
                let unannounced = edge == .window && step == 1 ? 1 : 0
                worst = max(worst, NewCourseRenders.counts[.list, default: 0] - NewCourseRenders.counts[.minute, default: 0] - unannounced)
                for part in [NewCourseRenders.Part.planHeight, .planMeasure, .plan] {
                    let asked = plans.intersection((NewCourseRenders.itemCounts[part] ?? [:]).keys)
                    #expect(asked.isEmpty, "step \(step): \(part) of \(asked.count) plans out of sight")
                }
                let asked = topics.intersection((NewCourseRenders.itemCounts[.heading] ?? [:]).keys)
                #expect(asked.isEmpty, "step \(step) drew \(asked.count) headings out of sight")
            }
            try #require(steps > 3 && reach > 20, "\(steps) steps, the list's edge went \(reach) pt")
            #expect(worst <= 0, "the list was laid out \(worst) times more than it had a new width")
            positions.widthPause = .milliseconds(100)
            if edge == .divider { try split.release() } else { positions.isOnScreen(true) }
            try await split.untilHeightsAreFound { #expect(abs((positions.top(of: id) ?? .infinity) - top) <= 1, "the list moved") }
            try await quietRenders(in: split.host)
            let found = split.listHeight
            #expect(!positions.isCatchingUp, "a heading or a plan still keeps its old width")
            _ = try await split.listHeight(after: 40)
            #expect(abs(split.listHeight - found) < 1, "the list came to rest at another height")
        }
    }

    /// Emoji, other scripts and saved files: such a plan is laid out for its height, which takes longer, so they go one at
    /// a time. One the person scrolls to before its turn has its height by the time it is seen.
    @Test(arguments: [false, true]) func plansThatMustBeLaidOutFollowOneAtATime(scrollsAway: Bool) async throws {
        try await withSplit(plans: 40, title: "🎓") { split in
            let positions = split.positions
            let expected = try await split.listHeight(after: 36)
            let id = try #require(positions.current), top = try #require(positions.top(of: id))
            try split.press()
            for step in 1...3 { try await split.drag(by: CGFloat(step) * 12); await split.turn() }
            try split.release()
            await split.turn()
            let kept = positions.tops.keys.filter { positions.slot(for: $0).keepsHeight }
            try #require(kept.count > 15)
            if scrollsAway {
                let clip = try #require(positions.scrollView?.contentView)
                positions.liveScroll(true)
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: split.listHeight - clip.bounds.height - 40))
                for _ in 0..<3 { await split.turn() }
                let seen = positions.tops.filter { $0.value > 0 && $0.value < clip.bounds.height }.keys
                try #require(!seen.isEmpty)
                #expect(seen.allSatisfy { !positions.slot(for: $0).keepsHeight }, "a plan in view kept its old height")
                positions.liveScroll(false)
            }
            var measured = 0, last = 0
            NewCourseRenders.reset()
            try await split.untilHeightsAreFound {
                let now = NewCourseRenders.itemCounts[.planMeasure]?.count ?? 0
                measured = max(measured, now - last)
                last = now
                if !scrollsAway { #expect(abs((positions.top(of: id) ?? .infinity) - top) <= 1, "the list moved") }
            }
            #expect(measured <= 2, "\(measured) plans were laid out in one turn")
            #expect(abs(split.listHeight - expected) < 1, "the list is \(split.listHeight) tall, not \(expected)")
        }
    }

    /// Plans drawn ahead of a scroll keep their old width through a resize like all others out of sight. Scrolled to before
    /// their turn, they stood in it for the whole scroll.
    @Test func aPlanDrawnAheadHasTheNewWidthOnceItIsSeen() async throws {
        try await withSplit(plans: 40, title: "🎓") { split in
            NewCoursePlanPositions.drawsRest = true
            defer { NewCoursePlanPositions.drawsRest = false }
            let positions = split.positions, clip = try #require(positions.scrollView?.contentView)
            positions.liveScroll(true)
            positions.liveScroll(false)
            await waitUntil { positions.tops.keys.allSatisfy(positions.isDrawn) }
            try split.press()
            for step in 1...3 { try await split.drag(by: CGFloat(step) * 12); await split.turn() }
            try split.release()
            await split.turn()
            positions.liveScroll(true)
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + 1.5 * clip.bounds.height))
            for _ in 0..<3 { await split.turn() }
            let seen = positions.tops.filter { $0.value > 0 && $0.value < clip.bounds.height }.keys
            try #require(seen.count > 1)
            #expect(seen.allSatisfy { !positions.slot(for: $0).keepsHeight }, "a plan in view kept its old width")
            positions.liveScroll(false)
        }
    }

    /// The list's width changes while the person scrolls, as when the sidebar slides: each step went back to where the list
    /// was before the scroll's latest one.
    @Test(arguments: [true, false]) func aScrollGoesOnWhileTheWidthChanges(scrollsFirst: Bool) async throws {
        try await withSplit(plans: 80) { split in
            let positions = split.positions, clip = try #require(positions.scrollView?.contentView)
            let id = try #require(positions.current), start = try #require(positions.top(of: id))
            positions.liveScroll(true)
            for step in 1...6 {
                let scroll = { clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + 30)) }
                if scrollsFirst { scroll() }
                split.window.setContentSize(CGSize(width: 1440 - step * 8, height: 860))
                split.host.layoutSubtreeIfNeeded()
                if !scrollsFirst { scroll() }
                await split.turn()
                await split.turn()
                let top = try #require(positions.top(of: id)), expected = start - CGFloat(step) * 30
                #expect(abs(top - expected) <= 2, "step \(step) left the plan at \(top), not \(expected)")
            }
            positions.liveScroll(false)
        }
    }

    /// A course opened on another tab: the head measured its controls there and told no one, so in Plans no topic pinned
    /// beside the course's name, however wide the window.
    @Test func plansKnowsTheHeadsControlsAfterAnotherTab() async throws {
        var found: [NewCoursePlansChrome] = []
        for tab in [CourseTab.plans, .materials] {
            try await withSplit(plans: 12, width: 1_900, startsOn: tab) { split in
                split.model.reader.item = nil
                try await quietRenders(in: split.host)
                let list = try #require(split.positions.scrollView as? NewCoursePlansScrollView)
                found.append(list.chrome)
            }
        }
        try #require(found.count == 2 && found[0].place != .belowHead)
        #expect(found[0] == found[1])
    }

    @Test func closingTheFileWithTheDividerHeldEndsTheDrag() async throws {
        try await withSplit(plans: 12) { split in
            try split.press()
            try await split.drag(by: 24)
            await split.turn()
            #expect(split.positions.isResizing)
            split.model.reader.item = nil
            for _ in 0..<200 where split.positions.isResizing { await split.turn(); try await Task.sleep(for: .milliseconds(5)) }
            #expect(!split.positions.isResizing)
        }
    }

    /// Beside a file in half a screen the date, the whole time and "Next" have no room on one line. The line went past the
    /// pane and took the plan along, cut at both sides (M1, 28 Dec 2026). A line a few points too long moved the plan by half
    /// of them, at widths that a scroll bar beside the list brings about on one Mac and not on another.
    @Test(arguments: [CGFloat(640), 700, 760], [NSScroller.Style.overlay, .legacy])
    func aNarrowPaneCutsNoPlan(width: CGFloat, scrollBar: NSScroller.Style) async throws {
        let restore = try preferScrollBars(scrollBar)
        defer { restore() }
        try await withSplit(showing: Self.transport(plans: 12, title: "Lecture about something rather long"), width: width) { split in
            let scroll = try #require(split.positions.scrollView)
            #expect(scroll.scrollerStyle == scrollBar)
            // What of the line has room depends on the day's name and the Mac's clock, so a few widths are tried.
            for step in 0..<6 {
                split.window.setContentSize(CGSize(width: width + CGFloat(step) * 8, height: split.window.frame.height))
                try await quietRenders(in: split.host)
                let pane = scroll.convert(scroll.bounds, to: nil)
                let titles = AccessibilityTree.elements(in: split.host).compactMap { element -> CGRect? in
                    guard AccessibilityTree.label(of: element)?.hasPrefix("Lecture about") == true,
                          let frame = element.accessibilityFrame?() else { return nil }
                    return split.window.convertFromScreen(frame)
                }.filter { pane.minY < $0.midY && $0.midY < pane.maxY && $0.width > 100 }
                try #require(titles.count > 1)
                let starts = titles.map(\.minX)
                #expect(starts.max()! - starts.min()! < 0.1, "\(step): the raised plan starts elsewhere: \(titles)")
                #expect(titles.allSatisfy { $0.minX > pane.minX + 8 && $0.maxX < pane.maxX }, "\(titles) in \(pane)")
            }
        }
    }

    /// With the sidebar opened in the smallest window the file keeps its least width and leaves the course 92 pt. The date and
    /// the room for the pin and the tick were wider than that, and moved every plan out at both sides (M1, 28 Dec 2026).
    @Test(arguments: [CGFloat(640), 680, 735]) func anOpenSidebarBesideAFileCutsNoPlan(width: CGFloat) async throws {
        try await withSplit(showing: Self.transport(plans: 12, title: "Lecture about something rather long"), width: width) { split in
            try #require(AccessibilityTree.first(in: split.host) {
                AccessibilityTree.label(of: $0) == "Show sidebar" && $0.accessibilityPerformPress?() == true
            } != nil)
            let scroll = try #require(split.positions.scrollView)
            @MainActor func pane() -> CGRect { scroll.convert(scroll.bounds, to: nil) }
            await waitUntil { abs(pane().minX - Size.sidebar) < 0.1 }
            try await quietRenders(in: split.host)
            let shown = pane()
            try #require(abs(shown.minX - Size.sidebar) < 0.1 && shown.width < 200, "the sidebar did not open: \(shown)")
            let titles = AccessibilityTree.elements(in: split.host).compactMap { element -> CGRect? in
                guard AccessibilityTree.label(of: element)?.hasPrefix("Lecture about") == true,
                      let frame = element.accessibilityFrame?(), frame.width > 0 else { return nil }
                return split.window.convertFromScreen(frame)
            }
            try #require(titles.count > 1)
            #expect(titles.allSatisfy { abs($0.minX - shown.minX - NewCourseMetrics.Margins.plans(in: shown.width).leading) < 0.6 && $0.maxX <= shown.maxX }, "\(titles) in \(shown)")
        }
    }

    /// The raised card reaches above its plan's words. A jump that stopped it where another plan stops left its upper edge
    /// under the topic's heading (M1, 28 Dec 2026).
    @Test(arguments: [CGFloat(640), 1_440]) func theNextLectureLandsWithItsCardWhole(width: CGFloat) async throws {
        try await withSplit(plans: 12, width: width) { split in
            let next = try #require(Self.planViews(in: split.host).compactMap(\.drawnBlock?.entry).first { $0.phase == .next })
            let positions = split.positions
            // The list opens on the lecture before it. Opened from Home or Calendar, the next one is jumped to.
            split.model.navigation.open(next.plan, courseId: LongCourse.courseId)
            await split.turn()
            await waitUntil { positions.pendingJump == nil && positions.current == next.id }
            let top = try #require(positions.tracker.planMarkerOffsets[next.id]) - positions.tracker.scrollOffset
            #expect(abs(top - NewCoursePlanPositions.cardReach - positions.planLine) <= 1, "the card's text is at \(top)")
        }
    }

    enum Moment: CaseIterable { case atRest, whileCatchingUp, leavingWhileDragging }

    /// The list and its plans go with the window, whatever a resize had them doing. Leaving only the course would not tell:
    /// SwiftUI holds on to the key handlers of the first list it showed, and with them to that list.
    @Test(arguments: Moment.allCases) func aResizedListIsLetGo(_ moment: Moment) async throws {
        var plans: [Split.Held] = []
        weak var list: NewCoursePlanPositions?
        try await withSplit(plans: 40, title: moment == .whileCatchingUp ? "🎓" : "Lecture") { split in
            try split.press()
            try await split.drag(by: 24)
            await split.turn()
            if moment != .leavingWhileDragging {
                try split.release()
                await split.turn()
            }
            if moment == .atRest { try await split.untilHeightsAreFound {} } else { try #require(split.plansKeepingHeight > 0) }
            plans = split.plans()
            list = split.list
            if moment == .leavingWhileDragging {
                split.model.navigation.show(.home)
                for _ in 0..<5 { await split.turn() }
                try split.release()
            }
        }
        try #require(plans.count == 40)
        await waitUntil { list == nil && plans.allSatisfy { $0.slot == nil } }
        #expect(list == nil)
        #expect(plans.count { $0.slot != nil } == 0)
    }

    /// A drag the system takes away never ends by itself. The divider stays, so its going cannot tell either.
    @Test func aCancelledDragEnds() async throws {
        try await withSplit(plans: 12) { split in
            try split.press()
            try await split.drag(by: 24)
            await split.turn()
            try #require(split.positions.isResizing)
            let width = split.reader
            split.interaction.isDisabled = true
            for _ in 0..<200 where split.positions.isResizing { await split.turn(); try await Task.sleep(for: .milliseconds(5)) }
            #expect(!split.positions.isResizing)
            try split.release()

            // The next drag starts from where the divider is, not from where the cancelled one began.
            split.interaction.isDisabled = false
            await split.turn()
            try split.press()
            try await split.drag(by: 10)
            await split.turn()
            #expect(abs(split.reader - width - 10) < 1.5, "the divider went from \(width) to \(split.reader)")
            try split.release()
        }
    }

    enum Opening: CaseIterable { case rightAfterAStep, whileScrolling, whileTheWheelTurns }

    /// A file that opened in the same turn as a step of a scroll took the list back to before that step, and one that opened
    /// during a scroll took it back to where it had opened, ten plans away, once the scroll had ended.
    @Test(arguments: Opening.allCases) func openingAFileKeepsThePlanBeingRead(_ opening: Opening) async throws {
        try await withSplit(plans: 48, opensFile: false) { split in
            let positions = split.positions, clip = try #require(positions.scrollView?.contentView), width = clip.bounds.width
            @MainActor func step(by distance: CGFloat) {
                if opening == .whileTheWheelTurns { positions.wheelTurned() }
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance))
            }
            // The plan a third of the way down, by where the plans are.
            @MainActor func read() throws -> (id: Int, top: CGFloat) {
                let above = positions.tops.filter { $0.value <= clip.bounds.height / 3 }
                return try #require(above.max { $0.value < $1.value }.map { (id: $0.key, top: $0.value) })
            }
            // The wheel rests when the test says so.
            positions.wheelPause = .seconds(600)
            if opening == .whileScrolling { positions.liveScroll(true) }
            step(by: 700)
            var reading = try read()
            split.model.reader.item = ViewerItem(id: "file", title: "File.pdf", fileURL: split.file)
            if opening != .rightAfterAStep {
                for _ in 0..<200 where clip.bounds.width == width { await split.turn() }
                try #require(clip.bounds.width < width)
                for _ in 0..<12 { step(by: 200); await split.turn() }
                for _ in 0..<3 { await split.turn() }
                let opened = reading.id
                reading = try read()
                #expect(reading.id > opened + 4, "the scroll was taken back: plan \(opened), then \(reading.id)")
                positions.liveScroll(false)
            }
            try await quietRenders(in: split.host)
            try await split.untilHeightsAreFound {}
            try #require(clip.bounds.width < width)
            let top = try #require(positions.top(of: reading.id))
            #expect(abs(top - reading.top) <= 1, "plan \(reading.id) went from \(reading.top) to \(top)")
        }
    }

    /// A resize held the plan a third of the way down. A file clicked further down opened beside a longer list, and its line
    /// went to the list's lower edge or below it.
    @Test(arguments: [0.3, 0.6, 0.95]) func theFileClickedStaysWhereItWasAsTheReaderOpensAndCloses(_ part: Double) async throws {
        try await withSplit(plans: 48, title: "A lecture whose long title takes more lines once a file stands beside it, number", opensFile: false) { split in
            let scroll = try #require(split.positions.scrollView), width = scroll.contentView.bounds.width
            @MainActor func row(_ id: String) -> CGRect? {
                AccessibilityTree.first(in: split.host) { $0.accessibilityIdentifier?() == id }?.accessibilityFrame?()
            }
            let list = split.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            let aim = list.maxY - list.height * part
            let clicked = try #require(AccessibilityTree.elements(in: split.host).filter {
                $0.accessibilityIdentifier?()?.hasPrefix("course.file.") == true && list.contains($0.accessibilityFrame?() ?? .infinite)
            }.min { abs(($0.accessibilityFrame?().midY ?? 0) - aim) < abs(($1.accessibilityFrame?().midY ?? 0) - aim) })
            let id = try #require(clicked.accessibilityIdentifier?()), before = try #require(row(id))
            try #require(clicked.accessibilityPerformPress?() == true)
            // The fixture's own file cannot be fetched, and the reader would close again.
            split.model.reader.item = ViewerItem(id: "file", title: "File.pdf", fileURL: split.file)
            await waitUntil { split.host.layoutSubtreeIfNeeded(); return scroll.contentView.bounds.width < width }
            try #require(scroll.contentView.bounds.width < width, "no file opened")
            try await split.untilHeightsAreFound {}
            try await quietRenders(in: split.host)
            let beside = try #require(row(id))
            #expect(abs(beside.maxY - before.maxY) <= 1, "opened, the line went down by \(before.maxY - beside.maxY)")
            #expect(beside.minY >= list.minY, "the line is cut off")
            split.model.reader.item = nil
            await waitUntil { split.host.layoutSubtreeIfNeeded(); return scroll.contentView.bounds.width == width }
            try await split.untilHeightsAreFound {}
            try await quietRenders(in: split.host)
            let after = try #require(row(id))
            #expect(abs(after.maxY - beside.maxY) <= 1, "closed, the line went down by \(beside.maxY - after.maxY)")
        }
    }

    /// Dragging the window's lower edge builds the page again at each step, with nothing new for the list in it. The whole
    /// list was laid out again all the same.
    @Test func aStepOfTheWindowsHeightAloneLeavesTheListAsItIs() async throws {
        try await withSplit(plans: 40) { split in
            let height = split.listHeight, full = Int(split.window.frame.height)
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: split.window)
            var built = 0
            for step in 1...8 {
                NewCourseRenders.reset()
                split.window.setContentSize(CGSize(width: 1440, height: full - step * 8))
                await split.turn()
                built += NewCourseRenders.counts[.minute, default: 0]
                #expect(NewCourseRenders.counts[.list, default: 0] == 0, "step \(step) laid the list out")
            }
            try #require(built > 4, "the page was built \(built) times")
            NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: split.window)
            try await quietRenders(in: split.host)
            #expect(split.listHeight == height)
        }
    }

    /// A row that keeps a height from another width shows as an uneven gap, or cuts what it draws.
    @Test(arguments: [CGFloat(640), 740, 1_180]) func eachPlanIsAsTallAsWhatItDraws(width: CGFloat) async throws {
        try await withSplit(showing: NewCourseSnapshotFixtures.transport(), course: NewCourseSnapshotFixtures.courseId, width: width) { split in
            let other = NSWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: 1_180, height: 760)), styleMask: .borderless,
                                 backing: .buffered, defer: true)
            defer { other.contentView = nil }
            var checked = 0
            @MainActor func check(_ when: String) async throws {
                try await quietRenders(in: split.host)
                try await split.untilHeightsAreFound {}
                for view in Self.planViews(in: split.host) {
                    guard let block = view.drawnBlock else { continue }
                    let textWidth = view.bounds.width - block.leadingReach - block.trailingReach
                    let alone = NSHostingView(rootView: block
                        .frame(width: textWidth, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .environment(split.model).environment(split.model.navigation))
                    other.contentView = alone
                    let room = view.bounds.height - 2 * NewCoursePlanLook.bleed, drawn = alone.fittingSize.height
                    checked += 1
                    #expect(abs(room - drawn) <= 0.5, "\(when): plan \(block.entry.id), text \(textWidth): room \(room), draws \(drawn)")
                }
            }
            try await check("opened")
            try split.press()
            for step in 1...3 { try await split.drag(by: CGFloat(step) * -5) }
            try split.release()
            try await check("divider")
            // The split leaves the list widths of any fraction.
            let reader = split.readerWidth
            for step in 1...6 {
                split.setReader(reader + CGFloat(step) * 1.7)
                try await check("\(step) steps of 1.7 pt")
            }
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: split.window)
            for step in 1...3 {
                split.window.setContentSize(CGSize(width: width + CGFloat(step) * 13, height: 860))
                await split.turn()
            }
            NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: split.window)
            try await check("window")
            // The list follows the sidebar's edge, so its slide is over once the list starts where that edge comes to rest.
            @MainActor func leading() -> CGFloat { split.positions.scrollView.map { $0.convert($0.bounds, to: nil).minX } ?? 0 }
            // 56 pt: the sidebar with its symbols alone.
            let start = leading(), travel = Size.sidebar - 56
            for moved in [travel, 0] {
                let button = try #require(AccessibilityTree.first(in: split.host) {
                    ["Hide sidebar", "Show sidebar"].contains(AccessibilityTree.label(of: $0)) && $0.accessibilityPerformPress?() == true
                })
                _ = button
                await waitUntil(timeout: .seconds(30)) {
                    split.host.layoutSubtreeIfNeeded()
                    return abs(abs(leading() - start) - moved) < 0.01
                }
                try #require(abs(abs(leading() - start) - moved) < 0.01, "the sidebar's slide did not end")
                try await check(moved > 0 ? "sidebar turned" : "sidebar turned back")
            }
            #expect(checked > 10, "only \(checked) plans were drawn")
        }
    }

    /// The course's tabs are a menu in a narrow list and a row of their own in a wide one. With the row's room still that of
    /// the menu, the topic's heading went up beside the course's name and ran in behind Today and the tabs.
    @Test func theTopicStaysUnderTheTabsWhenTheyTakeItsRoom() async throws {
        try await withSplit(plans: 40) { split in
            @MainActor func chrome() throws -> NewCoursePlansChrome {
                try #require(split.positions.scrollView as? NewCoursePlansScrollView).chrome
            }
            @MainActor func tabs() -> Bool {
                AccessibilityTree.first(in: split.host) { $0.accessibilityIdentifier() == CourseTab.materials.identifier } != nil
            }
            // Back to a row it has shown before, too.
            for reader in [CGFloat(760), 400, 760, 400, 340, 760, 340] {
                split.setReader(reader)
                try await quietRenders(in: split.host)
                #expect(tabs() == (reader < 760), "file \(reader): the tabs are \(tabs() ? "a row" : "a menu")")
                #expect(try chrome().place == .belowHead, "file \(reader): the topic went up beside the tabs")
            }
            // Without a file there is room for it, once the window is so wide that the column stands well in from the name.
            split.model.reader.item = nil
            split.window.setContentSize(CGSize(width: 1_900, height: 860))
            try await quietRenders(in: split.host)
            #expect(try chrome().place == .head)
        }
    }

    enum Movement: CaseIterable { case divider, window, sidebar }

    /// While the list's width changes, each plan on screen ends where the list has room for it and is as tall as what it
    /// draws. The raised card ran under the file beside it, and its title wrapped only once all had come to rest.
    @Test(arguments: Movement.allCases) func eachPlanKeepsToTheListAtEveryStep(of movement: Movement) async throws {
        try await withSplit(plans: 40) { split in
            let other = NSWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: 1_180, height: 760)), styleMask: .borderless,
                                 backing: .buffered, defer: true)
            defer { other.contentView = nil }
            @MainActor func shownPlans() -> [(block: NewCoursePlanBlock, drawn: NSView, room: CGFloat)] {
                guard let list = split.positions.scrollView else { return [] }
                let shown = list.contentView.convert(list.contentView.bounds, to: nil)
                return Self.planViews(in: split.host).compactMap { view in
                    guard let block = view.drawnBlock, let drawn = view.subviews.first else { return nil }
                    let place = drawn.convert(drawn.bounds, to: nil)
                    // Past the margin that a list of this width has after its plans.
                    let room = shown.maxX - place.maxX - NewCourseMetrics.Margins.plans(in: split.positions.room.list).trailing
                    return place.intersects(shown) ? (block, drawn, room) : nil
                }
            }
            let rest = Dictionary(shownPlans().map { ($0.block.entry.id, $0.room) }, uniquingKeysWith: { $1 })
            try #require(rest.count > 1)
            var heights: Set<CGFloat> = []
            @MainActor func check(_ when: String) {
                var checked = 0
                defer { #expect(checked > 0, "\(when): no plan was seen") }
                for (block, drawn, room) in shownPlans() {
                    guard let before = rest[block.entry.id] else { continue }
                    checked += 1
                    // To a thousandth of a point: 20.500000000000114 is 20.5, one point from 19.5.
                    let moved = (abs(room - before) * 1_000).rounded() / 1_000
                    #expect(moved <= 1, "\(when): plan \(block.entry.id) ends \(room) pt before the list does, \(before) at rest")
                    let alone = NSHostingView(rootView: block
                        .frame(width: drawn.bounds.width - block.leadingReach - block.trailingReach, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .environment(split.model).environment(split.model.navigation))
                    other.contentView = alone
                    let height = drawn.bounds.height - 2 * NewCoursePlanLook.bleed, draws = alone.fittingSize.height
                    heights.insert(height)
                    #expect(abs(height - draws) <= 0.5, "\(when): plan \(block.entry.id) has \(height) pt and draws \(draws)")
                }
            }
            switch movement {
            case .divider:
                try split.press()
                for step in (1...12).map({ $0 * -8 }) + (1...11).map({ $0 * 8 - 96 }) {
                    try await split.drag(by: CGFloat(step))
                    await split.turn()
                    check("divider at \(step)")
                }
                try split.release()
            case .window:
                NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: split.window)
                for step in (1...12).map({ $0 * -16 }) + (1...11).map({ $0 * 16 - 192 }) {
                    split.window.setContentSize(CGSize(width: 1_440 + CGFloat(step), height: 860))
                    await split.turn()
                    check("window at \(step)")
                }
                NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: split.window)
            case .sidebar:
                // The width counts as changing until the test is over, not until a busy Mac is late with a picture.
                split.positions.widthPause = .seconds(600)
                @MainActor func leading() -> CGFloat { split.positions.scrollView.map { $0.convert($0.bounds, to: nil).minX } ?? 0 }
                // 56 pt: the sidebar with its symbols alone.
                let start = leading(), travel = Size.sidebar - 56
                let deadline = ContinuousClock.now + .seconds(60)
                // The slower the Mac, the fewer places a slide is seen at, and the more slides it takes.
                var places: Set<CGFloat> = []
                while places.count < 12, ContinuousClock.now < deadline {
                    for (turn, end) in [("Hide sidebar", start - travel), ("Show sidebar", start)] {
                        try #require(AccessibilityTree.first(in: split.host) {
                            AccessibilityTree.label(of: $0) == turn && $0.accessibilityPerformPress?() == true
                        } != nil)
                        repeat {
                            await split.turn()
                            if places.insert(leading()).inserted { check("\(turn), the list at \(leading())") }
                        } while abs(leading() - end) > 0.01 && ContinuousClock.now < deadline
                    }
                }
                #expect(places.count >= 12, "the sidebar was seen at \(places.count) places")
            }
            #expect(heights.count > 1)
        }
    }

    enum Probe: String, CaseIterable { case narrowDivider, wideDivider, window, wideWindow }

    /// What a step of a resize costs the main thread, in its own time: other apps at work count little. Off unless asked for: `LAER_PLANS_PROBE=1 just app-test
    /// "PlansDividerTests/stepCost"`. Prints `[RESIZE]` lines.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAER_PLANS_PROBE"] != nil), arguments: Probe.allCases)
    func stepCost(_ probe: Probe) async throws {
        let isDivider = probe == .narrowDivider || probe == .wideDivider
        let width: CGFloat = probe == .wideDivider || probe == .wideWindow ? 1_900 : 1_440
        try await withSplit(plans: 80, width: width, opensFile: isDivider) { split in
            if probe == .wideDivider { split.setReader(480); try await quietRenders(in: split.host) }
            let reader = split.host.bounds.width - Size.frameEdge - split.reader
            let pane = { split.positions.scrollView?.bounds.width ?? 0 }, start = pane()
            var least = start, costs: [Double] = []
            NotificationCenter.default.post(name: isDivider ? .readerResizeWillStart : NSWindow.willStartLiveResizeNotification, object: isDivider ? nil : split.window)
            for step in Array(1...60) + Array(1...59).reversed() + Array(1...60) + Array(0...59).reversed() {
                let from = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                if isDivider { split.setReader(reader + CGFloat(step) * 3) } else {
                    split.window.setContentSize(CGSize(width: width - CGFloat(step) * 3, height: 860))
                }
                await split.turn()
                CATransaction.flush()
                costs.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - from) / 1_000_000)
                least = min(least, pane())
                try await Task.sleep(for: .milliseconds(4))
            }
            NotificationCenter.default.post(name: isDivider ? .readerResizeDidEnd : NSWindow.didEndLiveResizeNotification, object: isDivider ? nil : split.window)
            costs.sort()
            print(String(format: "[RESIZE] %@: pane %.0f to %.0f, median %.2f, 95%% %.2f, worst %.1f ms", probe.rawValue, start, least,
                         costs[costs.count / 2], costs[costs.count * 95 / 100], costs.last ?? 0))
        }
    }

    private static func planViews(in view: NSView) -> [NewCoursePlanHostView] {
        (view as? NewCoursePlanHostView).map { [$0] } ?? view.subviews.flatMap { planViews(in: $0) }
    }

    @MainActor @Observable final class Interaction { var isDisabled = false }

    private struct Window: View {
        let interaction: Interaction
        var body: some View { MainView().disabled(interaction.isDisabled) }
    }

    @MainActor private final class Split {
        struct Held { weak var slot: NewCoursePlanSlot? }
        func plans() -> [Held] { positions.tops.keys.map { Held(slot: positions.slot(for: $0)) } }
        var plansKeepingHeight: Int { positions.tops.keys.count { positions.slot(for: $0).keepsHeight } }

        let host: NSView, window: NSWindow, model: AppModel, interaction: Interaction, preferences: UserDefaults
        /// What a test opens beside the list.
        var file: URL?
        /// The name of each topic by its heading's marker.
        var topics: [String: String] {
            Dictionary(uniqueKeysWithValues: positions.headerTops.keys.compactMap { marker in
                marker.firstMatch(of: /5\d\d/).flatMap { Int($0.output) }.map { (marker, "Example topic \($0 - 500)") }
            })
        }
        /// Not held, so a test can see the list go.
        private(set) weak var list: NewCoursePlanPositions?
        var positions: NewCoursePlanPositions { list! }
        private var grab = CGPoint.zero
        init(host: NSView, window: NSWindow, model: AppModel, interaction: Interaction, preferences: UserDefaults) {
            (self.host, self.window, list, self.model, self.interaction) = (host, window, NewCourseRenders.positions, model, interaction)
            self.preferences = preferences
        }

        /// The reader's leading edge in the window: the list ends there.
        var reader: CGFloat { positions.scrollView.map { $0.convert($0.bounds, to: nil).maxX } ?? 0 }

        /// The window less the sidebar, which the reader has a share of.
        var splitWidth: CGFloat { host.bounds.width - Size.frameEdge - (positions.scrollView.map { $0.convert($0.bounds, to: nil).minX } ?? 0) }
        /// As wide as the person dragged the reader; 0 before they have.
        var readerWidth: CGFloat { (model.reader.share ?? 0) * splitWidth }
        func setReader(_ width: CGFloat) { model.reader.share = width / splitWidth }

        func press() throws {
            grab = CGPoint(x: reader + ReaderResizeHandle.width / 2, y: host.bounds.midY)
            width = host.bounds.width - Size.frameEdge - reader
            try send(.leftMouseDown, 0)
        }
        /// Drags the divider this far from where it was taken, and waits for the screen's next picture, which moves it.
        func drag(by distance: CGFloat) async throws {
            try send(.leftMouseDragged, distance)
            last = distance
            let deadline = ContinuousClock.now + .seconds(5)
            while abs(readerWidth - (width - distance)) > 0.5, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(abs(readerWidth - (width - distance)) <= 0.5, "the divider did not go \(distance) pt")
        }
        /// The same without the wait, for a move too small to show.
        func move(by distance: CGFloat) throws { try send(.leftMouseDragged, distance) }
        func release(at distance: CGFloat? = nil) throws { try send(.leftMouseUp, distance ?? last) }
        private var last: CGFloat = 0
        /// The file's when the divider was taken.
        private var width: CGFloat = 0

        private func send(_ type: NSEvent.EventType, _ distance: CGFloat) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: grab.x + distance, y: grab.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            )))
        }

        var listHeight: CGFloat { positions.scrollView?.documentView?.frame.height ?? 0 }

        /// How tall the list is with the divider this far along, laid out afresh. The divider goes back after.
        func listHeight(after distance: CGFloat) async throws -> CGFloat {
            let width = host.bounds.width - Size.frameEdge - reader
            setReader(width - distance)
            try await quietRenders(in: host)
            let height = listHeight
            setReader(width)
            try await quietRenders(in: host)
            return height
        }

        /// Calls `check` after each turn until no plan keeps its height from before the drag.
        func untilHeightsAreFound(_ check: () -> Void) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            repeat {
                await turn()
                check()
            } while positions.tops.keys.contains { positions.slot(for: $0).keepsHeight } && ContinuousClock.now < deadline
            #expect(!positions.tops.keys.contains { positions.slot(for: $0).keepsHeight }, "plans still keep their old height")
            for _ in 0..<3 { await turn(); check() }
        }

        /// One turn of the run loop, with the layout it leaves to do.
        func turn() async {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            host.layoutSubtreeIfNeeded()
        }
    }

    private static func transport(plans count: Int, title: String) -> RecordingTransport {
        let today = Calendar.current.startOfDay(for: Date())
        let line = "Read the <b>example</b> chapter before class and bring two questions about it. "
        let plans = (0..<count).map { index in
            let start = today.addingTimeInterval(Double(index - count / 2) * 86_400 + 36_900)
            return FixturePlans.plan(
                id: 1_000 + index, title: "\(title) \(index + 1): an example topic in week \(index / 2 + 1)", start: start,
                stop: start.addingTimeInterval(6_300), courseId: LongCourse.courseId,
                description: index % 3 == 0 ? "<p>\(line)</p>" : nil,
                topic: (id: 501 + index / 8, name: "Example topic \(index / 8 + 1)"),
                resources: (0..<(index % 12)).map { (index * 100 + $0, "Example reading \(index)-\($0) for the seminar.pdf") }
            )
        }
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                .json(FixtureResponses.page(#"{"CourseId": 41, "Title": "Example course", "Url": "/main.aspx?CourseID=41"}"#, count: 1))
            case "course/{id}/plans/all/v1": .json(FixtureResponses.plansPage(plans))
            default: nil
            }
        }
    }

    private func withSplit(
        plans: Int, title: String = "Lecture", width: CGFloat = 1_440, startsOn tab: CourseTab = .plans, opensFile: Bool = true,
        _ body: @MainActor (Split) async throws -> Void
    ) async throws {
        try await withSplit(showing: Self.transport(plans: plans, title: title), width: width, startsOn: tab, opensFile: opensFile, body)
    }

    private func withSplit(
        showing transport: RecordingTransport, course id: Int = LongCourse.courseId, width: CGFloat = 1_440, startsOn tab: CourseTab = .plans,
        opensFile: Bool = true, _ body: @MainActor (Split) async throws -> Void
    ) async throws {
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let course = try #require(model.courses.all.first { $0.courseId == id })
            await model.content.loadPlans(courseId: course.courseId)
            let url = try writeFindFixturePDF(pages: 6)
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerPlansDivider")
            defer { discardTestDefaults(preferences, suite: suite) }
            model.navigation.openPlans(courseId: course.courseId)
            model.navigation.selectCourseTab(tab, courseId: course.courseId)
            // On another tab there is none: closing it would have the head measure its controls again.
            if opensFile, tab == .plans { model.reader.item = ViewerItem(id: "file", title: "File.pdf", fileURL: url) }
            let size = CGSize(width: width, height: 860), interaction = Interaction()
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            let host = NSHostingView(rootView: Window(interaction: interaction).environment(model).environment(Updater()).defaultAppStorage(preferences))
            window.contentView = host
            window.showAwayFromPointer()
            if tab != .plans {
                try await quietRenders(in: host)
                model.navigation.selectCourseTab(.plans, courseId: course.courseId)
            }
            defer { window.contentView = nil; window.close() }
            try #require(try await landedPlans(in: host) != nil, "the list did not land")
            let split = Split(host: host, window: window, model: model, interaction: interaction, preferences: preferences)
            split.file = url
            try await quietRenders(in: host)
            try await body(split)
        }
    }
}
