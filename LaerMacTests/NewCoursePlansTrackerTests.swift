import CoreGraphics
import Foundation
import LaerCore
import Testing
@testable import Laer

/// Plans shaped like real courses (counts only, every text synthetic): many topics, many undated plans, uneven
/// note lengths up to about 3,800 characters and up to 13 files a plan. Host `example.itslearning.com`.
enum ShapedPlans {
    /// 52 plans in 18 topics, 7 undated, today about two thirds in.
    static var large: [PlanPreview] { make(dated: 45, topics: 18, undated: 7, seed: 1) }
    /// 47 plans, 23 of them undated, in 6 topics.
    static var halfUndated: [PlanPreview] { make(dated: 24, topics: 6, undated: 23, seed: 2) }
    /// 9 plans, none dated: the list never lands.
    static var allUndated: [PlanPreview] { make(dated: 0, topics: 0, undated: 9, seed: 3) }

    private static let sentence = "Read the example chapter before class and bring two questions about it. "

    /// A note length and a file count that vary from plan to plan, the way real ones do.
    private static func shape(_ index: Int, seed: Int) -> (note: Int, files: Int) {
        let mix = (index * 7 + seed * 13) % 17
        let note = [0, 0, 80, 240, 600, 1_200, 3_800, 150, 0, 400, 2_100, 60, 0, 900, 300, 0, 1_700][mix]
        let files = [0, 1, 3, 13, 2, 0, 6, 1, 9, 0, 4, 11, 1, 0, 2, 5, 7][(mix + index) % 17]
        return (note, files)
    }

    /// One plan's shape: id, title, start (nil when undated), topic, note and file names.
    struct Shape {
        var id: Int
        var title: String
        var start: Date?
        var topic: (id: Int, name: String)?
        var note: String?
        var files: [String]
    }

    static func shapes(dated: Int, topics: Int, undated: Int, seed: Int, today: Date) -> [Shape] {
        var shapes: [Shape] = []
        func note(_ length: Int) -> String? {
            length == 0 ? nil : String(String(repeating: sentence, count: length / sentence.count + 1).prefix(length))
        }
        for index in 0..<undated {
            let (length, files) = shape(index, seed: seed)
            shapes.append(Shape(id: 5_000 + index, title: "Example material \(index + 1)", start: nil, topic: nil, note: note(length),
                                files: (0..<files).map { "Example reading \(index)-\($0).pdf" }))
        }
        for index in 0..<dated {
            let (length, files) = shape(index + 100, seed: seed)
            // Two thirds have happened. Topics take runs of uneven length.
            let start = today.addingTimeInterval(Double(index - dated * 2 / 3) * 3 * 86_400 + 9 * 3_600)
            let topic = topics == 0 ? nil : min(index * topics / max(dated, 1), topics - 1)
            shapes.append(Shape(id: 6_000 + index, title: "Session \(index + 1): an example heading", start: start,
                                topic: topic.map { (700 + $0, "Example topic \($0 + 1)") }, note: note(length),
                                files: (0..<files).map { "Example slides \(index)-\($0).pdf" }))
        }
        return shapes
    }

    static func make(dated: Int, topics: Int, undated: Int, seed: Int) -> [PlanPreview] {
        let today = Calendar(identifier: .gregorian).startOfDay(for: CoursePlanFixture.now)
        return shapes(dated: dated, topics: topics, undated: undated, seed: seed, today: today).map { shape in
            CoursePlanFixture.plan(
                shape.id, shape.title, start: shape.start?.formatted(.iso8601),
                stop: shape.start?.addingTimeInterval(7_200).formatted(.iso8601),
                topic: shape.topic.map { ($0.id, $0.name) }, note: shape.note, files: shape.files
            )
        }
    }
}

/// A Plans list laid out with heights that follow each plan's note and files, as recorded positions: where
/// each plan and topic header sits in the content. Rows report the way the screen does, built only near
/// the viewport when `lazy`.
@MainActor
struct RecordedPlansList {
    struct Plan { var id: Int; var offset: CGFloat; var spaceAbove: CGFloat; var height: CGFloat }
    struct Header { var marker: String; var offset: CGFloat }

    var layout: NewCoursePlansLayout
    var plans: [Plan] = []
    var headers: [Header] = []
    var contentHeight: CGFloat = 0
    var height: CGFloat = 760

    init(_ layout: NewCoursePlansLayout, folded: Set<String> = [], pinnedHeight: CGFloat = 0) {
        self.layout = layout
        var y = NewCourseHead.band + pinnedHeight
        func plan(_ entry: NewCoursePlanEntry, spaceAbove: CGFloat) {
            // Exercise the fully expanded layout, including tall descriptions.
            let noteLines = (CGFloat(entry.note.count + entry.descriptionText.count) / 95).rounded(.up)
            let height = 22 + 20 + (noteLines > 0 ? 8 + noteLines * 22 : 0) + CGFloat(entry.elements.count) * 28
                + (entry.elements.isEmpty ? 30 : 10)
            plans.append(Plan(id: entry.id, offset: y, spaceAbove: spaceAbove, height: height))
            y += spaceAbove + height
        }
        if !layout.undated.isEmpty {
            y += 38 + 28
            for entry in layout.undated { plan(entry, spaceAbove: 20) }
        }
        for section in layout.sections {
            if section.name != nil {
                headers.append(Header(marker: "section-\(section.id)", offset: y + 38))
                y += 38 + NewCourseMetrics.topicHeaderHeight
            }
            if section.name != nil, folded.contains(section.foldKey) { continue }
            for (index, entry) in section.entries.enumerated() { plan(entry, spaceAbove: index == 0 ? 20 : 34) }
        }
        contentHeight = y + 80
    }

    var maxScroll: CGFloat { max(contentHeight - height, 0) }

    var outline: NewCoursePlansTracker.Outline {
        NewCoursePlansTracker.Outline(
            undated: layout.undated.map(\.id),
            sections: layout.sections.map {
                .init(id: $0.id, topicKey: $0.topicKey, name: $0.name, range: $0.range, isPast: $0.isPast, planIDs: $0.entries.map(\.id))
            },
            isSearching: layout.isSearching, firstPlanRow: plans.first?.id, landingPlanID: layout.landingPlanID
        )
    }

    /// Where a plan's scroll marker sits in the content.
    func markerOffset(ofPlan id: Int) -> CGFloat? {
        plans.first { $0.id == id }.map { $0.offset + $0.spaceAbove }
    }

    /// What the rows report with the list scrolled to `scroll`: every row, or with `lazy` the rows within a
    /// screen of the viewport, and the rows let go of. `order` shuffles the reports within the frame.
    func reports(at scroll: CGFloat, lazy: Bool, order: [Int]? = nil) -> [(inout NewCoursePlansTracker) -> Bool] {
        let near = (scroll - height)...(scroll + height * 2)
        var out: [(inout NewCoursePlansTracker) -> Bool] = []
        for plan in plans {
            let held = !lazy || near.contains(plan.offset) || near.contains(plan.offset + plan.height)
            out.append { $0.plan(plan.id, offset: held ? plan.offset : nil, spaceAbove: plan.spaceAbove) }
        }
        for header in headers {
            let held = !lazy || near.contains(header.offset)
            out.append { $0.header(header.marker, offset: held ? header.offset : nil) }
        }
        out.append { $0.scrolled(to: scroll) }
        guard let order else { return out }
        return order.map { out[$0 % out.count] }
    }

    /// Feeds the reports; true when any of them changed what the tracker holds.
    @discardableResult
    func feed(_ tracker: inout NewCoursePlansTracker, at scroll: CGFloat, lazy: Bool = true, order: [Int]? = nil) -> Bool {
        reports(at: scroll, lazy: lazy, order: order).reduce(false) { changed, report in report(&tracker) || changed }
    }
}

/// Headless: the Plans list's position logic, fed recorded positions instead of a scrolled list.
@MainActor
struct NewCoursePlansTrackerTests {
    static func tracker(_ list: RecordedPlansList) -> NewCoursePlansTracker {
        var tracker = NewCoursePlansTracker(
            band: NewCourseHead.band, landingLine: landingLine, headerHeight: NewCourseMetrics.topicHeaderHeight
        )
        tracker.viewportChanged(height: list.height)
        tracker.layoutChanged(list.outline)
        return tracker
    }

    static func layout(_ plans: [PlanPreview], query: String = "") -> NewCoursePlansLayout {
        CoursePlanFixture.layout(plans, query: query)
    }

    static var landingLine: CGFloat { NewCoursePlanPositions.landingLine }
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Scrolling over already measured lectures must never rebuild the semester's geometry.
    @Test func scrollingReusesTheMeasuredLayoutUntilAPlanMoves() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        _ = tracker.shouldLand()
        list.feed(&tracker, at: 0, lazy: false)
        _ = tracker.settle()
        let initial = tracker.geometryPasses
        let first = try #require(tracker.published.current)
        for offset in stride(from: CGFloat(20), through: list.maxScroll, by: 20) {
            tracker.scrolled(to: offset)
            _ = tracker.settle()
        }
        #expect(tracker.published.current != first)
        #expect(tracker.geometryPasses == initial)
        tracker.plan(first, offset: list.maxScroll + list.height)
        tracker.scrolled(to: 0)
        _ = tracker.settle()
        #expect(tracker.published.current != first)
        #expect(tracker.geometryPasses == initial + 1)
    }

    // MARK: Settling

    /// The same frame reported twice publishes nothing the second time, and scrolling that moves nothing
    /// the overview or the head's topic show publishes nothing either.
    @Test(arguments: [false, true]) func theSameFrameTwicePublishesNothing(lazy: Bool) {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        _ = tracker.shouldLand()
        let scroll = list.maxScroll / 2
        list.feed(&tracker, at: scroll, lazy: lazy)
        let settled1 = tracker.settle()
        #expect(settled1.publish != nil)
        let changed = list.feed(&tracker, at: scroll, lazy: lazy)
        #expect(!changed)
        let again = tracker.settle()
        #expect(again.publish == nil && again.scroll == nil)
        // A point down, inside the same plan and with no header near: dirty, but nothing to publish.
        let quiet = try! #require(stride(from: scroll, to: scroll + 400, by: 1).first { offset in
            var probe = tracker
            list.feed(&probe, at: offset + 1, lazy: lazy)
            return probe.settle().publish == nil
        })
        let moved = list.feed(&tracker, at: quiet + 1, lazy: lazy)
        #expect(moved)
        let settled2 = tracker.settle()
        #expect(settled2.publish == nil)
    }

    /// Rows report in whatever order the list lays them out; the result is the same, ties included.
    @Test(arguments: [ShapedPlans.large, ShapedPlans.halfUndated, ShapedPlans.allUndated])
    func reportOrderWithinAFrameDoesNotMatter(plans: [PlanPreview]) {
        let list = RecordedPlansList(Self.layout(plans))
        var ordered = Self.tracker(list)
        var shuffled = Self.tracker(list)
        _ = ordered.shouldLand()
        _ = shuffled.shouldLand()
        var generator = SeededGenerator(seed: 7)
        for scroll in stride(from: 0, through: list.maxScroll, by: 37) {
            let count = list.reports(at: scroll, lazy: true).count
            list.feed(&ordered, at: scroll)
            list.feed(&shuffled, at: scroll, order: Array(0..<count).shuffled(using: &generator))
            let orderedResult = ordered.settle().publish
            let shuffledResult = shuffled.settle().publish
            #expect(orderedResult == shuffledResult, "at \(scroll)")
            #expect(ordered.published == shuffled.published, "at \(scroll)")
        }
        // Two plans level with each other: the later one in reading order is the lower, whichever reports first.
        let ids = list.plans.prefix(2).map(\.id)
        var first = Self.tracker(list)
        var second = Self.tracker(list)
        first.plan(ids[0], offset: 100)
        first.plan(ids[1], offset: 100)
        second.plan(ids[1], offset: 100)
        second.plan(ids[0], offset: 100)
        let settled3 = first.settle()
        #expect(settled3.publish?.current == ids[1])
        let settled4 = second.settle()
        #expect(settled4.publish?.current == ids[1])
    }

    // MARK: Jumps

    /// A jump to a plan not laid out yet does not scroll until it is, then scrolls at most six times, even when
    /// the rows laid out around it keep moving it.
    @Test func aJumpScrollsAtMostSixTimes() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        let target = list.plans[40]
        let marker = "plan-\(target.id)"
        let first = tracker.startJump(marker: marker, line: Self.landingLine, isRow: true)
        #expect(first == nil, "a plan not laid out yet was scrolled to")
        var scrolls: [NewCoursePlansTracker.Scroll] = []
        // Each pass the rows built with real heights leave the marker a little off where it was aimed.
        for pass in 0..<20 {
            tracker.plan(target.id, offset: 1_000 + CGFloat(pass) * 13, spaceAbove: target.spaceAbove)
            tracker.scrolled(to: 900)
            if let scroll = tracker.settle().scroll { scrolls.append(scroll) }
        }
        #expect(scrolls.count == NewCoursePlansTracker.maxScrolls, "\(scrolls.count) scrolls")
        #expect(scrolls.dropFirst().allSatisfy { $0.target == marker }, "a built marker is reached by itself")
    }

    /// Once the person scrolls (wheel, keys or scroller alike), a jump being aimed never scrolls again.
    @Test func aJumpNeverScrollsAfterThePersonScrolls() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        let target = list.plans[40]
        _ = tracker.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        tracker.personScrolled()
        for pass in 0..<6 {
            list.feed(&tracker, at: 1_000 + CGFloat(pass) * 40)
            let settled5 = tracker.settle()
            #expect(settled5.scroll == nil)
        }
        #expect(tracker.jump == nil)
    }

    /// A jump waits for its marker to be laid out however long that takes (a busy Mac building a long course),
    /// with no time limit, and gives up only after a bounded number of the list's passes without it.
    @Test func aJumpWaitsForItsMarkerByPassesNotTime() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let target = list.plans[40]
        var tracker = Self.tracker(list)
        _ = tracker.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        // Passes in which other rows report but not the target: nothing scrolls, the jump waits.
        for pass in 0..<10 {
            tracker.plan(list.plans[0].id, offset: CGFloat(pass))
            let settled = tracker.settle()
            #expect(settled.scroll == nil)
        }
        #expect(tracker.jump != nil, "the jump stopped waiting for its marker")
        // The marker reports: the jump aims at it.
        list.feed(&tracker, at: 500, lazy: false)
        let aimed = tracker.settle()
        #expect(aimed.scroll == .init(target: "plan-\(target.id)", line: Self.landingLine))

        // A marker that never reports is given up after the bounded wait.
        var never = Self.tracker(list)
        _ = never.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        for pass in 0...NewCoursePlansTracker.maxWaits {
            never.plan(list.plans[0].id, offset: CGFloat(pass))
            _ = never.settle()
        }
        #expect(never.jump == nil)

        // Nor does it aim while the viewport has no height yet.
        var noViewport = NewCoursePlansTracker(band: NewCourseHead.band, landingLine: Self.landingLine, headerHeight: NewCourseMetrics.topicHeaderHeight)
        noViewport.layoutChanged(list.outline)
        _ = noViewport.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        list.feed(&noViewport, at: 500, lazy: false)
        let early = noViewport.settle()
        #expect(early.scroll == nil)
        noViewport.viewportChanged(height: list.height)
        let late = noViewport.settle()
        #expect(late.scroll?.target == "plan-\(target.id)")
    }

    /// Once its marker sits where it was aimed, a jump is over: rows that move after that (an image, a note
    /// laid out again) never scroll the list.
    @Test func aPlacedJumpNeverScrollsAgain() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let target = list.plans[40]
        var tracker = Self.tracker(list)
        _ = tracker.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        let placed = try #require(list.markerOffset(ofPlan: target.id)) - Self.landingLine
        list.feed(&tracker, at: placed)
        let settled = tracker.settle()
        #expect(settled.scroll == nil)
        #expect(tracker.jump == nil, "a placed jump goes on")
        tracker.plan(target.id, offset: target.offset + 172, spaceAbove: target.spaceAbove)
        let shifted = tracker.settle()
        #expect(shifted.scroll == nil, "a layout shift after placement scrolled again")
    }

    /// A jump to a plan near the end of the list counts as placed once the list is scrolled to its end, the
    /// marker still below the line, and to one at the start once it is at its start.
    @Test func aJumpClampedAtTheListsEndCountsAsPlaced() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let last = try! #require(list.plans.last)
        var tracker = Self.tracker(list)
        _ = tracker.startJump(marker: "plan-\(last.id)", line: Self.landingLine, isRow: true)
        list.feed(&tracker, at: list.maxScroll)
        let top = try! #require(tracker.tops[last.id])
        #expect(top > Self.landingLine, "the last plan reaches its line: the fixture is too short")
        let settled9 = tracker.settle(edges: .init(atEnd: true))
        #expect(settled9.scroll == nil)
        #expect(tracker.jump == nil)
        // Not at the end, the same position is aimed again.
        var short = Self.tracker(list)
        _ = short.startJump(marker: "plan-\(last.id)", line: Self.landingLine, isRow: true)
        list.feed(&short, at: list.maxScroll)
        let settled10 = short.settle()
        #expect(settled10.scroll != nil)

        let first = try! #require(list.plans.first)
        var top0 = Self.tracker(list)
        _ = top0.startJump(marker: "plan-\(first.id)", line: 400, isRow: true)
        list.feed(&top0, at: 0)
        let settled11 = top0.settle(edges: .init(atStart: true))
        #expect(settled11.scroll == nil)
    }

    /// A jump being aimed ends when searching starts or when its plan or header leaves the list, and goes on
    /// through any other layout change.
    @Test func aJumpEndsWhenSearchingStartsOrItsMarkerLeaves() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let target = list.plans[40]
        let section = try #require(list.outline.sections.first { $0.planIDs.contains(target.id) })
        func aimed(at marker: String) -> NewCoursePlansTracker {
            var tracker = Self.tracker(list)
            _ = tracker.startJump(marker: marker, line: Self.landingLine, isRow: true)
            return tracker
        }

        var outline = list.outline
        outline.landingPlanID = nil
        var tracker = aimed(at: "plan-\(target.id)")
        tracker.layoutChanged(outline)
        #expect(tracker.jump != nil, "a layout change that keeps the plan ended the jump")

        outline = list.outline
        outline.isSearching = true
        tracker = aimed(at: "plan-\(target.id)")
        tracker.layoutChanged(outline)
        #expect(tracker.jump == nil, "searching started, the jump goes on")

        let without = NewCoursePlansTracker.Outline(
            undated: list.outline.undated,
            sections: list.outline.sections.map { var s = $0; s.planIDs.removeAll { $0 == target.id }; return s },
            firstPlanRow: list.outline.firstPlanRow, landingPlanID: list.outline.landingPlanID
        )
        tracker = aimed(at: "plan-\(target.id)")
        tracker.layoutChanged(without)
        #expect(tracker.jump == nil, "the plan left the list, the jump goes on")

        let noHeader = NewCoursePlansTracker.Outline(
            undated: list.outline.undated, sections: list.outline.sections.filter { $0.id != section.id },
            firstPlanRow: list.outline.firstPlanRow, landingPlanID: list.outline.landingPlanID
        )
        tracker = aimed(at: NewCoursePlansTracker.headerMarker(sectionID: section.id))
        tracker.layoutChanged(noHeader)
        #expect(tracker.jump == nil, "the header left the list, the jump goes on")
    }

    /// A marker the list already holds lands exactly with its first scroll, and the jump ends once the list
    /// reports it there, with no second scroll; a plan in a folded topic is no row, so nothing goes on aiming at it.
    @Test func aJumpToABuiltMarkerOrAFoldedPlanScrollsOnce() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        list.feed(&tracker, at: 0, lazy: false)
        let target = list.plans[30]
        let scroll = tracker.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: true)
        #expect(scroll == .init(target: "plan-\(target.id)", line: Self.landingLine))
        let placed = try #require(list.markerOffset(ofPlan: target.id)) - Self.landingLine
        list.feed(&tracker, at: placed, lazy: false)
        let settled = tracker.settle()
        #expect(settled.scroll == nil)
        #expect(tracker.jump == nil)
        var folded = Self.tracker(list)
        _ = folded.startJump(marker: "plan-\(target.id)", line: Self.landingLine, isRow: false)
        #expect(folded.jump == nil)
    }

    /// A second click-jump made while the first still glides: the first glide ending must not end the second's,
    /// or the list cuts to the second plan mid-glide (Codex review, 8 Dec 2026).
    @Test func anEarlierGlideEndingLeavesALaterOneGliding() async {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let positions = NewCoursePlanPositions()
        var scrolls: [(scroll: NewCoursePlansTracker.Scroll, glides: Bool, done: () -> Void)] = []
        positions.perform = { scroll, animation, done in scrolls.append((scroll, animation != nil, done)) }
        positions.viewportChanged(height: list.height)
        positions.layoutChanged(list.outline)
        for plan in list.plans { positions.plan(plan.id, offset: plan.offset, spaceAbove: plan.spaceAbove) }
        for header in list.headers { positions.header(header.marker, offset: header.offset) }
        positions.scrolled(to: 0)
        // One main-queue turn: whatever the positions scheduled before it has settled.
        func turn() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        await turn()
        let (a, b) = (list.plans[20].id, list.plans[40].id)
        positions.jump(to: NewCoursePlansTracker.planMarker(a), line: Self.landingLine, isRow: true, plan: a, glide: .default)
        positions.jump(to: NewCoursePlansTracker.planMarker(b), line: Self.landingLine, isRow: true, plan: b, glide: .default)
        #expect(scrolls.map(\.glides) == [true, true])
        let before = scrolls.count
        scrolls[0].done()
        await turn()
        #expect(scrolls.count == before, "the first glide ending re-aimed the second at once: \(scrolls.dropFirst(before).map(\.scroll))")
        #expect(positions.tracker.isGliding)
    }

    // MARK: The plan in view

    /// The plan in view is the lowest one starting above a line a third of the way down the list, or the
    /// first below it when none does; it follows scrolling through a long course, forward and back.
    @Test func thePlanInViewFollowsScrolling() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        let lands = tracker.shouldLand()
        #expect(lands)
        let landsAgain = tracker.shouldLand()
        #expect(!landsAgain, "it lands once")
        let line = NewCourseHead.band + (list.height - NewCourseHead.band) / 3
        var seen: [Int] = []
        for scroll in stride(from: 0, through: list.maxScroll, by: 25) {
            list.feed(&tracker, at: scroll)
            _ = tracker.settle()
            let expected = list.plans.last { $0.offset - scroll <= line }?.id ?? list.plans.first?.id
            #expect(tracker.published.current == expected, "at \(scroll)")
            if seen.last != tracker.published.current, let current = tracker.published.current { seen.append(current) }
        }
        #expect(seen == list.plans.map(\.id).filter(seen.contains), "out of order: \(seen)")
        #expect(seen.count >= list.plans.count - 2, "\(seen.count) of \(list.plans.count) plans marked")
    }

    /// Before the list lands the plan in view is the one the landing marks, not the first rows reported.
    @Test func beforeLandingTheMarkWaitsForTheLanding() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        var tracker = Self.tracker(list)
        let landing = try! #require(list.layout.landingPlanID)
        _ = tracker.mark(landing)
        list.feed(&tracker, at: 0)
        _ = tracker.settle()
        #expect(tracker.published.current == landing)
        let lands = tracker.shouldLand()
        #expect(lands)
        list.feed(&tracker, at: 10)
        _ = tracker.settle()
        #expect(tracker.published.current != landing)
    }

    /// When nothing lands, as in a course with no dated plan or while searching, the overview's mark follows
    /// scrolling from the start.
    @Test(arguments: [false, true]) func theMarkFollowsScrollingWhenNothingLanded(searching: Bool) {
        let layout = searching ? Self.layout(ShapedPlans.large, query: "example") : Self.layout(ShapedPlans.allUndated)
        #expect(layout.landingPlanID == nil)
        let list = RecordedPlansList(layout)
        var tracker = Self.tracker(list)
        let lands = tracker.shouldLand()
        #expect(!lands)
        var marks: Set<Int> = []
        for scroll in stride(from: 0, through: list.maxScroll, by: 50) {
            list.feed(&tracker, at: scroll)
            _ = tracker.settle()
            if let current = tracker.published.current { marks.insert(current) }
        }
        #expect(marks.count >= min(list.plans.count - 2, 5), "the mark stayed on \(marks.sorted())")
    }

    /// Scrolled up into a pinned group tall enough to push every plan off screen, the overview marks the first
    /// plan, the one coming next below it, not the plan last in view.
    @Test func aTallPinnedGroupLeavesTheFirstPlanMarked() {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large), pinnedHeight: 3_000)
        var tracker = Self.tracker(list)
        _ = tracker.shouldLand()
        list.feed(&tracker, at: 3_500)
        _ = tracker.settle()
        #expect(tracker.published.current != list.plans.first?.id)
        list.feed(&tracker, at: 0)
        _ = tracker.settle()
        #expect(tracker.tops.isEmpty)
        #expect(tracker.published.current == list.plans.first?.id)
    }

    // MARK: Sticky topic headers

    /// Each header's drawn top at `scroll`, as the screen draws it: where it sits in the list, slid down by the
    /// sticky offset with the rooms the tracker published.
    static func drawnHeaders(_ list: RecordedPlansList, _ tracker: NewCoursePlansTracker, at scroll: CGFloat) -> [CGFloat] {
        list.headers.map { header in
            let top = header.offset - scroll
            return top + NewCourseStickyHeading.offset(top: top, room: tracker.published.rooms[header.marker])
        }
    }

    /// Owner, 9 Dec 2026 ("have the topic be right above ... so it dont flicker like this"): the topic you are in
    /// stays right above its plans, just under the head, and the next topic's header pushes it up. Down the whole
    /// list and back up: the last header to reach the head sticks there, or rides right above the next header
    /// pushing it; no header ever slides up or runs into the next; and the rooms behind it never change with
    /// scrolling, so scrolling publishes nothing for the headers.
    @Test(arguments: [ShapedPlans.large, ShapedPlans.halfUndated])
    func theTopicHeaderSticksUnderTheHeadUntilTheNextPushesItUp(plans: [PlanPreview]) throws {
        let list = RecordedPlansList(Self.layout(plans))
        try #require(list.headers.count >= 5)
        var tracker = Self.tracker(list)
        _ = tracker.shouldLand()
        tracker.personScrolled()
        let line = NewCoursePlanPositions.landingLine
        let height = NewCourseMetrics.topicHeaderHeight
        let gap = NewCoursePlansTracker.pushGap
        list.feed(&tracker, at: 0, lazy: false)
        _ = tracker.settle()
        let rooms = tracker.published.rooms
        try #require(rooms.count >= list.headers.count - 1)
        var stuck = 0
        let offsets = Array(stride(from: CGFloat(0), through: list.maxScroll, by: 7))
        for scroll in offsets + offsets.reversed() {
            list.feed(&tracker, at: scroll, lazy: false)
            _ = tracker.settle()
            #expect(tracker.published.rooms == rooms, "scrolling to \(scroll) changed the rooms")
            let drawn = Self.drawnHeaders(list, tracker, at: scroll)
            for (index, header) in list.headers.enumerated() {
                let top = header.offset - scroll
                #expect(drawn[index] >= top - 0.5, "\(header.marker) slid up at \(scroll)")
                #expect(NewCourseStickyHeading.coversBand(top: top) == (top <= line + 0.5),
                        "\(header.marker) band cover mismatch at \(top)")
                if index + 1 < drawn.count {
                    #expect(drawn[index] + height + gap <= drawn[index + 1] + 0.5, "\(header.marker) ran into the next at \(scroll)")
                }
            }
            guard let last = list.headers.lastIndex(where: { $0.offset - scroll <= line }) else { continue }
            let pushed = last + 1 < drawn.count && abs(drawn[last] + height + gap - drawn[last + 1]) <= 0.5
            #expect(abs(drawn[last] - line) <= 0.5 || pushed, "\(list.headers[last].marker) drawn at \(drawn[last]) at \(scroll)")
            if abs(drawn[last] - line) <= 0.5, list.headers[last].offset - scroll < line - 1 { stuck += 1 }
        }
        #expect(stuck > offsets.count / 2, "a header stuck under the head at only \(stuck) offsets")
    }

    /// A jump or a landing onto a topic's first plan brings its header with it, standing where it then sticks;
    /// into the middle of a topic the plan lands whole below its topic's stuck header. The list opening onto a
    /// plan is a landing too. A search's results keep their topic headers, which stick the same way, so a jump to
    /// a result in the middle of a topic lands below its header as well.
    @Test(arguments: [(false, ""), (true, ""), (false, "session")])
    func aJumpLandsWholeBelowItsTopicsStuckHeader(opening: Bool, query: String) throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large, query: query))
        try #require(list.layout.isSearching == !query.isEmpty)
        let section = try #require(list.layout.sections.dropFirst(2).first { $0.entries.count >= 3 && $0.name != nil })
        let index = try #require(list.headers.firstIndex { $0.marker == "section-\(section.id)" })
        for id in [section.entries[0].id, section.entries[1].id, section.entries[2].id] {
            var driver = NewCoursePlansJumpTests.Driver(list, at: 0)
            // A search never lands; its results are reached by a jump.
            let lands = driver.tracker.shouldLand()
            #expect(lands == query.isEmpty)
            let (marker, line) = NewCoursePlanPositions.landing(on: id, in: list.layout)
            driver.jump(toPlan: id, line: line, marker: marker, holds: !opening)
            let drawn = Self.drawnHeaders(list, driver.tracker, at: driver.scroll)[index]
            #expect(abs(drawn - NewCoursePlanPositions.landingLine) <= 0.5, "plan \(id): its header drawn at \(drawn)")
            let top = try #require(driver.top(ofPlan: id))
            #expect(top >= NewCourseStickyHeading.canvasFoot, "plan \(id) starts at \(top), under its header's canvas")
            #expect(abs(top - NewCoursePlanPositions.planLine) <= 0.5, "plan \(id) starts at \(top), not where every plan of a topic lands")
        }
    }

    // MARK: The cover

    /// Owner, 8 Dec 2026 ("probs no" to the plan above showing faintly through the head): at rest after a
    /// landing or a jump, nothing of the rows above the plan it put under the head shows in the head's band,
    /// onto a topic's first plan or into the middle of one. Scrolling on down the rows above stay hidden as
    /// they go; scrolling back up lets them show again, and the cover is gone for good. In a topic, the cover
    /// reaches down to its stuck header, whose own canvas hides the rows above the plan below it.
    @Test(arguments: [ShapedPlans.large, ShapedPlans.halfUndated])
    func nothingAboveALandedPlanShowsThroughTheHead(plans: [PlanPreview]) throws {
        let list = RecordedPlansList(Self.layout(plans))
        let named = list.layout.sections.filter { $0.name != nil && $0.entries.count >= 2 }
        let picks = named.prefix(4).flatMap { [$0.entries[0].id, $0.entries[1].id] }
        try #require(!picks.isEmpty)
        /// How far down the rows above `anchor` reach, of those still on screen at `scroll`.
        func rowsAbove(_ anchor: CGFloat, at scroll: CGFloat) -> [CGFloat] {
            let plans = list.plans.map { (top: $0.offset - scroll, foot: $0.offset + $0.spaceAbove + $0.height - scroll) }
            let headers = list.headers.map { (top: $0.offset - scroll, foot: $0.offset + NewCourseMetrics.topicHeaderHeight - scroll) }
            return (plans + headers).filter { $0.foot <= anchor + 0.5 && $0.foot > 0 }.map(\.foot)
        }
        for id in picks {
            var driver = NewCoursePlansJumpTests.Driver(list, at: list.maxScroll / 2)
            let (marker, line) = NewCoursePlanPositions.landing(on: id, in: list.layout)
            driver.jump(toPlan: id, line: line, marker: marker)
            let anchorOffset = try #require(marker.hasPrefix("plan-") ? list.markerOffset(ofPlan: id)
                : list.headers.first { $0.marker == marker }?.offset)
            let cover = try #require(driver.tracker.published.cover, "no cover after landing on \(id)")
            #expect(cover.opacity == 1)
            // Every pick sits in a named topic, whose header sticks right under the cover.
            #expect(abs(cover.height - NewCoursePlanPositions.landingLine) <= 0.5, "the cover reaches \(cover.height)")
            let hidden = NewCourseStickyHeading.canvasFoot
            for foot in rowsAbove(anchorOffset - driver.scroll, at: driver.scroll) {
                #expect(foot <= hidden + 0.5, "a row above \(id) reaches \(foot) pt down, hidden to \(hidden)")
            }
            // The person scrolls on down a little: the cover follows and the rows above stay under it.
            driver.tracker.personScrolled()
            for scroll in stride(from: driver.scroll, through: min(driver.scroll + 90, list.maxScroll), by: 6) {
                list.feed(&driver.tracker, at: scroll)
                _ = driver.tracker.settle()
                let height = driver.tracker.published.cover.map { $0.opacity == 1 ? $0.height : 0 } ?? 0
                let hidden = height >= NewCoursePlanPositions.landingLine - 0.5 ? NewCourseStickyHeading.canvasFoot : height
                for foot in rowsAbove(anchorOffset - scroll, at: scroll) where foot > 0.5 {
                    #expect(foot <= hidden + 0.5, "scrolled to \(scroll), a row above \(id) reaches \(foot) pt, hidden to \(hidden)")
                }
            }
            // Back up past where it landed: the cover thins out and goes, and stays gone.
            list.feed(&driver.tracker, at: max(driver.scroll - 300, 0))
            _ = driver.tracker.settle()
            #expect(driver.tracker.published.cover == nil)
            list.feed(&driver.tracker, at: driver.scroll)
            _ = driver.tracker.settle()
            #expect(driver.tracker.published.cover == nil, "the cover came back for \(id)")
        }
    }

    /// The cover stays while the plan it was laid for stays put: folding or unfolding another topic below it
    /// moves nothing above, so it keeps hiding the rows above the plan.
    @Test func foldingAnotherTopicKeepsTheCover() throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let named = list.layout.sections.filter { $0.name != nil && $0.entries.count >= 2 }
        let section = try #require(named.first)
        let below = try #require(named.dropFirst(2).first)
        var driver = NewCoursePlansJumpTests.Driver(list, at: 0)
        _ = driver.tracker.shouldLand()
        let id = section.entries[1].id
        let (marker, line) = NewCoursePlanPositions.landing(on: id, in: list.layout)
        driver.jump(toPlan: id, line: line, marker: marker)
        let cover = try #require(driver.tracker.published.cover)
        // The person folds a topic further down: the list ends any jump, lays out again, and nothing above moves.
        driver.tracker.endJump()
        let folded = RecordedPlansList(list.layout, folded: [below.foldKey])
        folded.feed(&driver.tracker, at: driver.scroll, lazy: false)
        _ = driver.tracker.settle()
        #expect(driver.top(ofPlan: id) == line)
        #expect(driver.tracker.published.cover == cover)
    }

    /// While a jump glides to its plan, the cover never lays the canvas solid over the band before the plan has
    /// arrived: it thickens only as the plan nears its line, from above as from below, and is whole once there.
    @Test(arguments: [false, true]) func aGlidingJumpCoversTheBandOnlyAsItArrives(fromBelow: Bool) throws {
        let list = RecordedPlansList(Self.layout(ShapedPlans.large))
        let section = try #require(list.layout.sections.filter { $0.name != nil && $0.entries.count >= 2 }.dropFirst(3).first)
        let id = section.entries[1].id
        let (marker, line) = NewCoursePlanPositions.landing(on: id, in: list.layout)
        let target = try #require(list.markerOffset(ofPlan: id)) - line
        let start = fromBelow ? target - 600 : target + 600
        var tracker = Self.tracker(list)
        list.feed(&tracker, at: start, lazy: false)
        _ = tracker.settle()
        _ = tracker.shouldLand()
        tracker.personScrolled()
        _ = tracker.startJump(marker: marker, line: line, isRow: true, plan: id)
        tracker.glide(true)
        for step in 0...60 {
            let scroll = start + (target - start) * CGFloat(step) / 60
            list.feed(&tracker, at: scroll, lazy: false)
            _ = tracker.settle()
            let top = try #require(list.markerOffset(ofPlan: id)) - scroll
            if let cover = tracker.published.cover, abs(top - line) > 0.5 {
                #expect(cover.opacity < 1, "the plan \(top - line) pt off its line, the cover is solid")
            }
        }
        tracker.glide(false)
        _ = tracker.settle()
        #expect(tracker.published.cover?.opacity == 1)
    }
}

/// Headless: a jump carried out on a recorded list that builds every plan at once, as the list does. A scroll
/// to a marker that has reported lands exactly; a jump to one that has not reported yet (the list just built or
/// its topic just unfolded) waits and aims once it reports. The list stops at its ends.
@MainActor
struct NewCoursePlansJumpTests {
    @MainActor struct Driver {
        var list: RecordedPlansList
        var tracker: NewCoursePlansTracker
        var scroll: CGFloat
        var error: CGFloat = 900
        var scrolls = 0

        /// `laidOut` false is a list just built: nothing has reported where it sits yet, as on a cold open.
        init(_ list: RecordedPlansList, at scroll: CGFloat, laidOut: Bool = true) {
            self.list = list
            tracker = NewCoursePlansTrackerTests.tracker(list)
            self.scroll = scroll
            guard laidOut else { return }
            list.feed(&tracker, at: scroll, lazy: false)
            _ = tracker.settle()
        }

        var edges: NewCoursePlansTracker.Edges { .init(atStart: scroll <= 0.5, atEnd: scroll >= list.maxScroll - 0.5) }

        mutating func perform(_ request: NewCoursePlansTracker.Scroll) {
            scrolls += 1
            let isRow = request.target.hasPrefix("row-")
            let marker = isRow ? String(request.target.dropFirst(4)) : request.target
            let offset = marker.hasPrefix("plan-")
                ? list.markerOffset(ofPlan: Int(marker.dropFirst(5))!)
                : list.headers.first { $0.marker == marker }?.offset
            guard let offset else { return }
            scroll = min(max(offset - request.line + (isRow ? error : 0), 0), list.maxScroll)
            error /= 3
        }

        /// Jumps to a plan the way the list does, then lets the list lay out and settle until it stops asking.
        /// `marker` is the topic header's for the first plan of a topic, which brings its header with it.
        /// `holds` false is a landing, which keeps no plan in view.
        mutating func jump(toPlan id: Int, line: CGFloat, marker: String? = nil, holds: Bool = true) {
            if let first = tracker.startJump(marker: marker ?? "plan-\(id)", line: line, isRow: true, plan: holds ? id : nil) { perform(first) }
            for _ in 0..<20 {
                list.feed(&tracker, at: scroll, lazy: false)
                guard let next = tracker.settle(edges: edges).scroll else { break }
                perform(next)
            }
        }

        func top(ofPlan id: Int) -> CGFloat? { list.markerOffset(ofPlan: id).map { $0 - scroll } }
    }

    static var line: CGFloat { NewCoursePlansTrackerTests.landingLine }

    /// A plan far up, far down or in between lands where a jump from the plan next to it puts it, within
    /// six scrolls; opening the course on a plan, which jumps the same way, does too.
    @Test(arguments: [ShapedPlans.large, ShapedPlans.halfUndated])
    func farAndNearJumpsPlaceAPlanAlike(plans: [PlanPreview]) throws {
        let list = RecordedPlansList(NewCoursePlansTrackerTests.layout(plans))
        let picks = [list.plans[2], list.plans[list.plans.count / 2], list.plans[list.plans.count - 6]]
        for target in picks {
            for start in [CGFloat(0), list.maxScroll] {
                var far = Driver(list, at: start)
                far.jump(toPlan: target.id, line: Self.line)
                var near = Driver(list, at: far.scroll)
                if let neighbour = list.plans.first(where: { $0.offset > target.offset }) {
                    near.jump(toPlan: neighbour.id, line: Self.line)
                }
                near.jump(toPlan: target.id, line: Self.line)
                let (a, b) = (try #require(far.top(ofPlan: target.id)), try #require(near.top(ofPlan: target.id)))
                #expect(abs(a - Self.line) <= 0.5, "plan \(target.id) from \(start) at \(a)")
                #expect(abs(a - b) <= 0.5, "plan \(target.id) at \(a) after a long jump, \(b) after a short one")
                #expect(far.scrolls <= NewCoursePlansTracker.maxScrolls, "\(far.scrolls) scrolls")
                // Opened cold, before anything has reported: the jump waits, then aims at the marker once it
                // reports.
                var cold = Driver(list, at: start, laidOut: false)
                cold.jump(toPlan: target.id, line: Self.line)
                let c = try #require(cold.top(ofPlan: target.id))
                #expect(abs(c - a) <= 0.5, "plan \(target.id) at \(c) opened cold, \(a) after a jump")
                #expect(cold.tracker.jump == nil, "the cold jump is still being aimed")
            }
        }
    }

    /// Owner, 8 Dec 2026: clicking a plan in the overview scrolled to it but marked the one below. Whatever the
    /// plan's height, a jump leaves the plan it went to as the one in view, at the reading line or held at the
    /// end of the list, until the person scrolls; then the mark follows scrolling again. The plan lands whole
    /// below the head's controls.
    @Test(arguments: [ShapedPlans.large, ShapedPlans.halfUndated])
    func aJumpedToPlanStaysTheOneInView(plans: [PlanPreview]) throws {
        let list = RecordedPlansList(NewCoursePlansTrackerTests.layout(plans))
        var marked = 0
        for target in list.plans {
            let (marker, line) = NewCoursePlanPositions.landing(on: target.id, in: list.layout)
            var driver = Driver(list, at: list.maxScroll / 2)
            _ = driver.tracker.shouldLand()
            driver.jump(toPlan: target.id, line: line, marker: marker)
            for _ in 0..<3 {
                list.feed(&driver.tracker, at: driver.scroll, lazy: false)
                _ = driver.tracker.settle(edges: driver.edges)
            }
            let top = try #require(driver.top(ofPlan: target.id))
            #expect(top >= NewCourseHead.band, "plan \(target.id) landed at \(top), under the head ending at \(NewCourseHead.band)")
            #expect(driver.tracker.published.current == target.id, "jumped to \(target.id), marked \(String(describing: driver.tracker.published.current))")
            if driver.tracker.published.current == target.id { marked += 1 }
            // The person scrolls on: the mark follows the reading line again.
            driver.tracker.personScrolled()
            let scrolled = min(driver.scroll + 1_200, list.maxScroll)
            guard scrolled > driver.scroll + 300 else { continue }
            list.feed(&driver.tracker, at: scrolled, lazy: false)
            _ = driver.tracker.settle()
            let reading = NewCourseHead.band + (list.height - NewCourseHead.band) / 3
            let expected = list.plans.last { $0.offset - scrolled <= reading }?.id
            #expect(driver.tracker.published.current == expected, "after scrolling on from \(target.id)")
        }
        #expect(marked == list.plans.count)
    }

    /// A course whose plans have all ended opens on its last plan, at the end of the list, also when its plans
    /// are tall, and stops aiming once it is there.
    @Test func anEndedCourseOpensOnItsLastPlanAtTheEnd() throws {
        let ended = ShapedPlans.make(dated: 17, topics: 0, undated: 4, seed: 5).map { plan -> PlanPreview in
            var plan = plan
            plan.start = plan.start?.addingTimeInterval(-200 * 86_400)
            plan.stop = plan.stop?.addingTimeInterval(-200 * 86_400)
            return plan
        }
        let list = RecordedPlansList(NewCoursePlansTrackerTests.layout(ended))
        let landing = try #require(list.layout.landingPlanID)
        #expect(landing == list.plans.last?.id)
        var driver = Driver(list, at: 0)
        driver.jump(toPlan: landing, line: Self.line)
        #expect(abs(driver.scroll - list.maxScroll) <= 0.5, "at \(driver.scroll) of \(list.maxScroll)")
        let top = try #require(driver.top(ofPlan: landing))
        #expect(top > 0 && top < list.height)
        #expect(driver.scrolls <= 2, "\(driver.scrolls) scrolls to reach the end")
    }
}

/// Headless: the rows the Plans list is built from.
@MainActor
struct NewCoursePlansRowsTests {
    static func ids(_ rows: [NewCoursePlansList.Row]) -> [String] { rows.map(\.id) }

    /// The empty or failed state sits below the pinned group's anchor, so its spinner turning into the taller
    /// failure is not read as the pinned group resizing, which would scroll it up under the head (Codex review,
    /// 10 Dec 2026).
    @Test func theEmptyStateNeverMovesThePinnedGroupAnchor() {
        let rows = Self.ids(NewCoursePlansList.rows(NewCoursePlansTrackerTests.layout([]), folded: [], cardBleed: 18))
        #expect(rows == ["below-pinned", "empty"])
    }

    /// A folded topic shows its header and hides its plans, and the next topic's plans follow its header.
    @Test func aFoldedTopicKeepsItsHeaderAndHidesItsPlans() throws {
        let layout = NewCoursePlansTrackerTests.layout(ShapedPlans.large)
        let section = try #require(layout.sections.first { $0.name != nil && $0.entries.count >= 2 })
        let index = try #require(layout.sections.firstIndex { $0.id == section.id })
        let next = layout.sections[index + 1]
        let rows = Self.ids(NewCoursePlansList.rows(layout, folded: [section.foldKey], cardBleed: 18))
        let header = try #require(rows.firstIndex(of: "row-section-\(section.id)"))
        #expect(section.entries.allSatisfy { !rows.contains("row-plan-\($0.id)") })
        #expect(rows[header + 1] == "row-section-\(next.id)" || rows[header + 1] == "now")
        let open = Self.ids(NewCoursePlansList.rows(layout, folded: [], cardBleed: 18))
        #expect(section.entries.allSatisfy { open.contains("row-plan-\($0.id)") })
    }

    /// Owner, 9 Dec 2026: "some topics have the same name but are seperate topics ... when one ... iss collpased/
    /// expanded they all do , lets do so its only one". Each header folds only the plans under it: a topic the
    /// course lists twice under one name, and one topic that comes back after another (one id, two sections).
    @Test(arguments: [false, true]) func eachHeaderOfOneNameFoldsOnItsOwn(oneTopic: Bool) throws {
        let secondID = oneTopic ? 7 : 8
        let plans = [
            CoursePlanFixture.plan(30, "Discussion one", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z", topic: (7, "Discussion")),
            CoursePlanFixture.plan(31, "Lecture", start: "2026-09-08T08:00:00Z", stop: "2026-09-08T10:00:00Z", topic: (9, "Lectures")),
            CoursePlanFixture.plan(32, "Discussion two", start: "2026-09-15T08:00:00Z", stop: "2026-09-15T10:00:00Z",
                                   topic: (secondID, "Discussion")),
        ]
        let listed = oneTopic ? [(7, "Discussion"), (9, "Lectures")] : [(7, "Discussion"), (9, "Lectures"), (8, "Discussion")]
        let topics = listed.map { id, name in
            try! JSONDecoder().decode(LaerCore.Topic.self, from: Data(#"{"TopicId": \#(id), "TopicName": "\#(name)", "FolderId": \#(id + 100)}"#.utf8))
        }
        let layout = CoursePlanFixture.layout(plans, topics: topics)
        let first = try #require(layout.section(containing: 30))
        let second = try #require(layout.section(containing: 32))
        try #require(first.id != second.id)
        for (folding, other) in [(first, 32), (second, 30)] {
            let rows = Self.ids(NewCoursePlansList.rows(layout, folded: [folding.foldKey], cardBleed: 18))
            #expect(!rows.contains("row-plan-\(folding.entries[0].id)"))
            #expect(rows.contains("row-plan-\(other)"), "folding one Discussion folded the other too")
        }
    }

    /// A folded topic's header carries what it holds (Opus Plans audit PC4): its plan count and each file
    /// kind's count. An open topic carries nothing, since its plans show below it.
    @Test func aFoldedTopicCountsItsPlansAndFileKinds() throws {
        let layout = NewCoursePlansTrackerTests.layout(ShapedPlans.large)
        let section = try #require(layout.sections.first { $0.name != nil && $0.entries.contains { !$0.elements.isEmpty } })
        func contents(folded: Set<String>) -> NewCourseTopicContents?? {
            for row in NewCoursePlansList.rows(layout, folded: folded, cardBleed: 18) {
                if case .heading(_, _, _, _, _, _, let marker, let contents) = row,
                   marker == "section-\(section.id)" { return .some(contents) }
            }
            return nil
        }
        let folded = try #require(contents(folded: [section.foldKey]) ?? nil)
        #expect(folded.planCount == section.entries.count)
        // Every fixture file is a PDF.
        #expect(folded.kinds == [.init(kind: .pdf, count: section.entries.flatMap(\.elements).count)])
        #expect(try #require(contents(folded: [])) == nil)
    }

    /// Owner, 8 Dec 2026: Undated folds as a topic does. Its header has a chevron, folding it hides its plans
    /// and keeps its header, and searching shows every match with no chevron.
    @Test func undatedFoldsLikeATopic() throws {
        let key = NewCourseCollapsedTopics.undatedKey
        func undated(_ rows: [NewCoursePlansList.Row]) -> (isOpen: Bool, foldKey: String)?? {
            for row in rows {
                if case .heading(let id, _, _, _, _, let fold, _, _) = row, id == "undated" { return .some(fold) }
            }
            return nil
        }
        let layout = NewCoursePlansTrackerTests.layout(ShapedPlans.large)
        #expect(!layout.undated.isEmpty)
        let open = NewCoursePlansList.rows(layout, folded: [], cardBleed: 18)
        let openFold = try #require(undated(open), "no Undated header")
        #expect(openFold?.isOpen == true && openFold?.foldKey == key, "Undated has no open chevron")
        #expect(layout.undated.allSatisfy { Self.ids(open).contains("row-plan-\($0.id)") })
        let folded = NewCoursePlansList.rows(layout, folded: [key], cardBleed: 18)
        let foldedFold = try #require(undated(folded), "folding Undated hid its header")
        #expect(foldedFold?.isOpen == false && foldedFold?.foldKey == key, "Undated has no folded chevron")
        #expect(layout.undated.allSatisfy { !Self.ids(folded).contains("row-plan-\($0.id)") })
        #expect(layout.sections.flatMap(\.entries).allSatisfy { Self.ids(folded).contains("row-plan-\($0.id)") })
        let searching = NewCoursePlansTrackerTests.layout(ShapedPlans.large, query: "example")
        let found = NewCoursePlansList.rows(searching, folded: [], cardBleed: 18)
        if let fold = undated(found) { #expect(fold == nil, "searching shows a chevron") }
    }

    /// A folded topic that holds the now line shows the line under its header.
    @Test func aFoldedTopicKeepsTheNowLine() throws {
        // Two topics of ten plans, today inside the second.
        let layout = NewCoursePlansTrackerTests.layout(ShapedPlans.make(dated: 20, topics: 2, undated: 0, seed: 6))
        guard case .beforeEntry(let sectionID, _) = try #require(layout.now) else {
            Issue.record("the now line falls between topics in this fixture")
            return
        }
        let section = try #require(layout.sections.first { $0.id == sectionID })
        let rows = Self.ids(NewCoursePlansList.rows(layout, folded: [section.foldKey], cardBleed: 18))
        let header = try #require(rows.firstIndex(of: "row-section-\(section.id)"))
        #expect(rows[header + 1] == "now")
    }

    /// The overview panel sits inside the list's scroll reader, so its lines' ids never equal a list marker or
    /// row id: a jump in the list has one target.
    @Test func overviewLinesHaveIdsOfTheirOwn() {
        let layout = NewCoursePlansTrackerTests.layout(ShapedPlans.large)
        let listIDs = Set(NewCoursePlansList.rows(layout, folded: [], cardBleed: 18).map(\.id))
            .union(layout.entriesInOrder.map { NewCoursePlansTracker.planMarker($0.id) })
            .union(layout.sections.map { "section-\($0.id)" })
        let lineIDs = layout.entriesInOrder.map { NewCourseOverview.lineID(forPlan: $0.id) }
        #expect(listIDs.isDisjoint(with: lineIDs))
    }
}

/// A small deterministic generator, so a shuffled report order is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Headless: the rail at the far left of the content keeps clear of the topic chevrons hung left of the plans.
@MainActor
struct NewCourseRailClearanceTests {
    /// At every width below the full one, the widest a tick grows (the current plan's under the pointer) ends
    /// before the chevrons' column begins.
    @Test(arguments: [CGFloat(420), 599, 600, 760, 959])
    func aFullyGrownTickStaysClearOfTheChevrons(width: CGFloat) {
        let tickEnd = NewCourseMetrics.railInset + NewCourseRailGeometry.widest
        let chevrons = NewCourseMetrics.plansLeading(for: width) - NewCourseTopicHeading.chevronWidth
        #expect(tickEnd <= chevrons, "a grown tick ends at \(tickEnd), the chevrons start at \(chevrons)")
    }

    /// A search with no rail has nothing to keep clear of: below half screen the text starts where it ends, so the
    /// card sits on the head's edge both sides. From half screen on the card stays centred as before.
    @Test(arguments: [CGFloat(340), 420, 599])
    func aRaillessSearchGivesTheGutterBackBelowHalfScreen(width: CGFloat) {
        #expect(NewCourseMetrics.plansLeading(for: width, railless: true) == NewCourseMetrics.plansTrailing(for: width))
        #expect(NewCourseMetrics.plansLeading(for: width, railless: true) < NewCourseMetrics.plansLeading(for: width))
    }

    @Test(arguments: [CGFloat(600), 760, 959])
    func aRaillessSearchKeepsTheCentredCardFromHalfScreen(width: CGFloat) {
        #expect(NewCourseMetrics.plansLeading(for: width, railless: true) == NewCourseMetrics.plansLeading(for: width))
    }
}
