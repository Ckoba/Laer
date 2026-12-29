import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// Headless: a Plans list with long topics whose plans change under it.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlansRefreshTests {
    enum Change: CaseIterable { case added, removed, moved, pinned, folded, searched }

    @MainActor @Observable final class Search { var query = "" }

    private struct Plans: View {
        static let size = CGSize(width: 1180, height: 760)
        let course: Course
        let search: Search
        var body: some View {
            NewCoursePlansView(course: course, query: search.query, width: Self.size.width, height: Self.size.height,
                               todayRequests: 0, endSearch: { search.query = "" })
        }
    }

    /// One plan more, less or elsewhere in a long topic is that plan's change alone. Every other row stays the view it was,
    /// so what is open, hovered or focused in it stays, and the list knows where each row sits, so a jump lands on it.
    @Test(arguments: Change.allCases) func aChangeInALongTopicLeavesTheOtherPlansAsTheyWere(change: Change) async throws {
        let isChanged = OSAllocatedUnfairLock(initialState: false)
        let transport = LongTopics.transport { isChanged.withLock { $0 } ? change : nil }
        try await withTestModel(transport: transport) { model in
            let pins = CoursePreference.pinnedPlans.key(courseId: LongTopics.courseId, account: model.accountKey)
            let folds = CoursePreference.foldedTopics.key(courseId: LongTopics.courseId, account: model.accountKey)
            defer { [pins, folds].forEach(UserDefaults.standard.removeObject) }
            let search = Search()
            let course = try await loadedCourse(model)
            let (host, window, positions) = try await host(Plans(course: course, search: search), model: model)
            defer { window.contentView = nil }
            #expect(Set(positions.tops.keys) == Set(LongTopics.order(after: nil)))
            let rows = Self.rows(in: host), drawn = Set(rows.compactMap { $0.drawnBlock?.entry.id })
            try #require(rows.count == LongTopics.order(after: nil).count && drawn.count > 3)
            let read = try #require(positions.current), top = try #require(positions.top(of: read))

            NewCourseRenders.reset()
            // On a busy Mac the list's pass over what changed can come before the rows are laid out again: nothing here
            // lays them out until it has.
            var hasSettled = false
            NewCoursePlanPositions.willSettle = { hasSettled = true }
            defer { NewCoursePlanPositions.willSettle = nil }
            switch change {
            case .added, .removed, .moved:
                isChanged.withLock { $0 = true }
                await model.content.loadPlans(courseId: course.courseId, force: true)
            case .pinned: UserDefaults.standard.set(NewCoursePins.encode([LongTopics.changing]), forKey: pins)
            case .folded: UserDefaults.standard.set(NewCourseCollapsedTopics.encode(["t701"]), forKey: folds)
            case .searched: search.query = LongTopics.word
            }
            let order = LongTopics.order(after: change)
            await waitUntil { hasSettled }
            for _ in 0..<400 where Self.rows(in: host).count != order.count || positions.tops.count != order.count {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            try await settle(host, positions)

            let without = order.filter { positions.tops[$0] == nil }
            #expect(without.isEmpty, "plans the list has no place for: \(without)")
            #expect(Set(positions.tops.keys) == Set(order))
            let tops = order.compactMap { positions.tops[$0] }
            #expect(zip(tops, tops.dropFirst()).allSatisfy { $0 < $1 }, "the places are not in the plans' order")
            // Plans that were there and still are: their views are the same objects.
            let kept = Set(order).intersection(LongTopics.order(after: nil)).count
            let after = Set(Self.rows(in: host).map(ObjectIdentifier.init))
            #expect(after.intersection(rows.map(ObjectIdentifier.init)).count == kept, "of \(kept) plans that stayed, some were made anew")
            let redrawn = drawn.subtracting([LongTopics.changing]).filter { NewCourseRenders.itemCounts[.plan]?[String($0)] != nil }
            // A search changes what every plan shows.
            #expect(change == .searched || redrawn.isEmpty, "drawn again: \(redrawn.sorted())")
            if [.added, .removed, .moved, .pinned].contains(change) {
                #expect(positions.current == read)
                #expect(abs(try #require(positions.top(of: read)) - top) <= 1)
            }

            // Not the first of a topic, which brings its heading along, nor the last ones, which cannot reach the top.
            let targets = change == .searched ? [LongTopics.id(1, 4)] : [LongTopics.id(1, 2), LongTopics.id(1, 11), LongTopics.id(1, 24), LongTopics.id(2, 12)]
            for id in targets {
                positions.jump(to: NewCoursePlansTracker.planMarker(id), isRow: true, plan: id)
                try await settle(host, positions)
                let marker = try #require(positions.tracker.planMarkerOffsets[id], "no place for \(id)")
                #expect(abs(marker - positions.tracker.scrollOffset - positions.planLine) <= 1, "the jump to \(id) missed")
            }
        }
    }

    private final class Wheel: NSEvent {
        private let target: NSWindow, point: CGPoint
        init(at point: CGPoint, in window: NSWindow) {
            (target, self.point) = (window, point)
            super.init()
        }
        required init?(coder: NSCoder) { nil }
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { target }
        override var locationInWindow: CGPoint { point }
    }

    /// Behind another tab of the course Plans is kept as it was, still under the pointer: a wheel meant for the tab in
    /// front leaves its place alone.
    @Test func aWheelOverAnotherTabLeavesThePlanBeingReadInPlace() async throws {
        let isChanged = OSAllocatedUnfairLock(initialState: false)
        try await withTestModel(transport: LongTopics.transport { isChanged.withLock { $0 } ? .added : nil }) { model in
            let course = try await loadedCourse(model)
            let (host, window, positions) = try await host(NewCourseView(course: course), model: model)
            defer { window.contentView = nil }
            let list = try #require(positions.scrollView)
            let read = try #require(positions.current), top = try #require(positions.top(of: read))
            let middle = list.convert(CGPoint(x: list.bounds.midX, y: list.bounds.midY), to: nil)
            @MainActor func scrollerUnderPointer() -> NSScrollView? { host.hitTest(host.convert(middle, from: nil))?.enclosingScrollView }
            try #require(scrollerUnderPointer() === list)
            model.navigation.selectCourseTab(.materials, courseId: course.courseId)
            for _ in 0..<400 where scrollerUnderPointer() == nil || scrollerUnderPointer() === list {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(scrollerUnderPointer() != nil && scrollerUnderPointer() !== list, "Resources is not in front")
            try await quietRenders(in: host)

            // The wheel turns when the list has heard of the change and is about to put the plan back.
            var turns = 0
            NewCoursePlanPositions.willSettle = {
                turns += 1
                NSApp.sendEvent(Wheel(at: middle, in: window))
            }
            defer { NewCoursePlanPositions.willSettle = nil }
            isChanged.withLock { $0 = true }
            await model.content.loadPlans(courseId: course.courseId, force: true)
            await waitUntil { turns > 0 }
            try await settle(host, positions)
            #expect(turns > 0 && positions.tops[LongTopics.added] != nil)
            #expect(abs(try #require(positions.top(of: read)) - top) <= 1)

            // The same wheel reaches the list once it is in front again.
            NewCoursePlanPositions.willSettle = nil
            model.navigation.selectCourseTab(.plans, courseId: course.courseId)
            for _ in 0..<400 where scrollerUnderPointer() !== list || positions.isScrolling {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(scrollerUnderPointer() === list, "Plans is not in front again")
            try #require(!positions.isScrolling)
            NSApp.sendEvent(Wheel(at: middle, in: window))
            #expect(positions.isScrolling)
        }
    }

    enum Departure: CaseIterable { case scrolledAway, ontoAnotherPlan, ontoTheHead, outOfTheList, ontoAnotherTab }

    /// AppKit does not always tell a plan's own view that the pointer has left it: not after a scroll, nor after a fast move
    /// over the head or out of the window. What the pointer had lit in it goes all the same.
    @Test(arguments: Departure.allCases) func aPlanThePointerHasLeftIsNotLit(departure: Departure) async throws {
        try await withTestModel(transport: LongTopics.transport { nil }) { model in
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            let course = try await loadedCourse(model)
            let (host, window, positions) = try await host(NewCourseView(course: course), model: model)
            defer { window.contentView = nil }
            // Away from every screen, and so from the Mac's own pointer.
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            let list = try #require(positions.scrollView)
            let plans = Self.rows(in: host).filter {
                let frame = $0.convert($0.bounds, to: nil)
                return $0.drawnBlock?.entry.elements.isEmpty == false && frame.minY > 0 && frame.maxY < host.bounds.height - 140
            }
            try #require(plans.count > 1)
            /// On the first file's row, under the title.
            @MainActor func enter(_ plan: NewCoursePlanHostView) async throws {
                let place = plan.convert(CGPoint(x: 300, y: plan.bounds.height - 24), to: nil)
                plan.subviews.first?.enterPointer(at: place)
                try await host.layOut(3)
            }
            @MainActor func lit() -> Int { flags.filter { $0.isOn }.count }
            try await enter(plans[0])
            let onOne = lit()
            try #require(onOne > 0, "the pointer lit nothing")
            switch departure {
            case .scrolledAway:
                positions.liveScroll(true)
                list.contentView.scroll(to: CGPoint(x: 0, y: list.contentView.bounds.minY + 400))
                list.reflectScrolledClipView(list.contentView)
                positions.liveScroll(false)
            case .ontoAnotherPlan:
                try await enter(plans[1])
                #expect(lit() > 0)
                plans[1].subviews.first?.leavePointer(to: .zero)
            case .ontoTheHead:
                // The plan reaches up under the head, where the pointer is still over it.
                list.contentView.scroll(to: CGPoint(x: 0, y: plans[0].convert(CGPoint.zero, to: list.documentView).y - 10))
                list.reflectScrolledClipView(list.contentView)
                let place = plans[0].convert(CGPoint(x: 300, y: 25), to: nil)
                plans[0].subviews.first?.mouseMoved(with: try .mouse(.mouseMoved, at: place, in: window))
            case .outOfTheList:
                for case let owner as NSResponder in list.trackingAreas.compactMap(\.owner) where owner !== list {
                    owner.mouseExited(with: try .mouse(.mouseMoved, at: CGPoint(x: 400, y: host.bounds.height + 8), in: window))
                }
            case .ontoAnotherTab:
                model.navigation.selectCourseTab(.materials, courseId: course.courseId)
                try await quietRenders(in: host)
            }
            try await host.layOut(5)
            #expect(lit() == 0, "\(lit()) still lit")
        }
    }

    /// Behind another tab Plans is kept as it was, still under the pointer: its rows name no file there.
    @Test func plansBehindAnotherTabShowsNoTooltip() async throws {
        try await withTestModel(transport: LongTopics.transport { nil }) { model in
            let course = try await loadedCourse(model)
            let (host, window, positions) = try await host(NewCourseView(course: course), model: model)
            defer { window.contentView = nil }
            let list = try #require(positions.scrollView)
            let plan = try #require(Self.rows(in: host).first {
                let frame = $0.convert($0.bounds, to: nil)
                return $0.drawnBlock?.entry.elements.isEmpty == false && frame.minY > 0 && frame.maxY < host.bounds.height - 140
            })
            /// What AppKit is told to show at any height of the plan. It asks no view that is hidden.
            @MainActor func tooltips() -> Set<String> {
                guard let view = plan.subviews.first, !view.isHiddenOrHasHiddenAncestor else { return [] }
                return Set(stride(from: 2, to: view.bounds.height, by: 4).compactMap { Self.tooltip(of: view, at: CGPoint(x: 200, y: $0)) })
            }
            try #require(tooltips().contains { $0.hasPrefix("Example reading") }, "the plan's file has no tooltip: \(tooltips())")
            model.navigation.selectCourseTab(.materials, courseId: course.courseId)
            try await quietRenders(in: host)
            try await host.layOut(5)
            #expect(tooltips() == [])
            #expect(list.visibleRect.isEmpty)
            model.navigation.selectCourseTab(.plans, courseId: course.courseId)
            try await quietRenders(in: host)
            try await host.layOut(5)
            #expect(!tooltips().isEmpty && !list.isHiddenOrHasHiddenAncestor, "Plans came back without its tooltips")
        }
    }

    /// The words SwiftUI hands AppKit for a tooltip at a place in one of its views.
    private static func tooltip(of view: NSView, at place: CGPoint) -> String? {
        let manager = NSSelectorFromString("_dynamicToolTipManager"), ask = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:")
        guard view.responds(to: manager), let source = view.perform(manager)?.takeUnretainedValue() as? NSObject, source.responds(to: ask) else { return nil }
        typealias Ask = @convention(c) (NSObject, Selector, CGPoint, UnsafeMutablePointer<CGRect>) -> Unmanaged<AnyObject>?
        var rect = CGRect.zero
        let answer = unsafeBitCast(source.method(for: ask), to: Ask.self)(source, ask, place, &rect)?.takeUnretainedValue()
        return answer as? String ?? (answer as? NSAttributedString)?.string
    }

    private func loadedCourse(_ model: AppModel) async throws -> Course {
        await model.courses.refresh()
        let course = try #require(model.courses.all.first { $0.courseId == LongTopics.courseId })
        await model.content.loadPlans(courseId: course.courseId)
        await model.content.loadTopics(courseId: course.courseId)
        model.navigation.openPlans(courseId: course.courseId)
        return course
    }

    private func host(_ plans: some View, model: AppModel) async throws -> (NSView, NSWindow, NewCoursePlanPositions) {
        let host = NSHostingView(rootView: plans
            .environment(model).environment(model.navigation)
            .transaction { $0.disablesAnimations = true }
            .frame(width: Plans.size.width, height: Plans.size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Plans.size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        let positions = try #require(try await landedPlans(in: host), "the list did not land")
        try await quietRenders(in: host)
        return (host, window, positions)
    }

    private func settle(_ host: NSView, _ positions: NewCoursePlanPositions) async throws {
        host.layoutSubtreeIfNeeded()
        for _ in 0..<2_000 {
            try await Task.sleep(for: .milliseconds(5))
            host.layoutSubtreeIfNeeded()
            if positions.pendingJump == nil { break }
        }
        try #require(positions.pendingJump == nil, "the jump never ended")
        try await quietRenders(in: host)
    }

    private static func rows(in view: NSView) -> [NewCoursePlanHostView] {
        ((view as? NewCoursePlanHostView).map { [$0] } ?? []) + view.subviews.flatMap { rows(in: $0) }
    }
}

/// Three topics of twenty-six plans, today in the middle of the second. Synthetic text, host `example.itslearning.com`.
private enum LongTopics {
    static let courseId = 46
    static let perTopic = 26
    /// The plan that goes, moves or is pinned: the second of the second topic.
    static let changing = id(1, 1)
    static let added = 9_999
    /// In every other plan's title.
    static let word = "workshop"

    static func id(_ topic: Int, _ index: Int) -> Int { 4_000 + topic * 100 + index }

    static func order(after change: NewCoursePlansRefreshTests.Change?) -> [Int] {
        var topics = (0..<3).map { topic in (0..<perTopic).map { id(topic, $0) } }
        switch change {
        case .added: topics[1].insert(added, at: 1)
        case .removed: topics[1].remove(at: 1)
        case .moved: topics[1].insert(topics[1].remove(at: 1), at: 20)
        case .folded: topics[0] = []
        case .searched: topics = topics.map { $0.filter { $0.isMultiple(of: 2) } }
        case .pinned, nil: break
        }
        return topics.flatMap { $0 }
    }

    static func transport(change: @escaping @Sendable () -> NewCoursePlansRefreshTests.Change?) -> RecordingTransport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: Date())
        @Sendable func plan(_ id: Int, topic: Int, day: Double) -> String {
            let start = today.addingTimeInterval(day * 86_400 + 10.25 * 3600)
            return FixturePlans.plan(
                id: id, title: "Example \(id.isMultiple(of: 2) ? word : "lecture") \(id)", start: start, stop: start.addingTimeInterval(3600),
                courseId: courseId, description: id.isMultiple(of: 3) ? "<p>Read the example chapter before class.</p>" : nil,
                topic: (id: 701 + topic, name: "Example topic \(topic + 1)"),
                resources: (0..<(id % 4)).map { (id * 10 + $0, "Example reading \(id)-\($0).pdf") }
            )
        }
        let topics = (1...3).map { #"{"TopicId": \#(700 + $0), "TopicName": "Example topic \#($0)", "FolderId": \#(7_700 + $0)}"# }
            .joined(separator: ",")
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 46, "Title": "Example course", "Url": "/main.aspx?CourseID=46"}"#, count: 1))
            case "course/{id}/plans/all/v1":
                let change = change()
                var plans: [String] = []
                for topic in 0..<3 {
                    for index in 0..<perTopic {
                        let id = id(topic, index)
                        if change == .removed, id == changing { continue }
                        // Where it moves to is between the twenty-first plan and the one after it.
                        let place = change == .moved && id == changing ? 20.5 : Double(index)
                        plans.append(plan(id, topic: topic, day: (Double((topic - 1) * perTopic - perTopic / 2) + place) * 2))
                    }
                }
                if change == .added { plans.append(plan(added, topic: 1, day: (0.5 - Double(perTopic / 2)) * 2)) }
                return .json(FixtureResponses.plansPage(plans))
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page(topics, count: 3))
            default:
                return nil
            }
        }
    }
}
