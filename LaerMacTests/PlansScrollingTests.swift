import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct PlansScrollingTests {
    @Test func keepsPlansScrollWhenSwitchingCourseTabs() async throws {
        try await withTestModel(transport: LongPlans.transport()) { try await checkTabSwitch(model: $0) }
    }

    /// Without somebody asking for them, AppKit keeps all but the first event of a sideways gesture over the list, and the
    /// swipe for Back is missed. Events made in a test all reach the app, so this checks what AppKit asks, not a swipe.
    @Test func theListAsksForSidewaysGesturesAndLeavesScrollingToAppKit() {
        let page = NSView(), list = NewCoursePlansScrollView(positions: NewCoursePlanPositions())
        page.addSubview(list)
        let chain = Array(sequence(first: list as NSResponder, next: \.nextResponder).dropFirst().prefix(20))
        #expect(chain.contains { $0.wantsScrollEventsForSwipeTracking(on: .horizontal) } == NSEvent.isSwipeTrackingFromScrollEventsEnabled)
        #expect(!chain.contains { $0.wantsScrollEventsForSwipeTracking(on: .vertical) })
        #expect(chain.contains { $0 === page }, "keys and actions no longer reach the page")
        #expect(NewCoursePlansScrollView.isCompatibleWithResponsiveScrolling)
        list.removeFromSuperview()
        #expect(list.nextResponder == nil)
    }

    @Test func focusedActionsKeepIdentityAcrossUpdatesAndRunLatestClosure() async {
        var calls: [String] = []
        let refreshHandler = RefreshAction.Handler { calls.append("first") }
        let refresh = RefreshAction(availability: .init(), handler: refreshHandler)
        let refreshCopy = refresh
        refreshHandler.actions = { calls.append("second") }
        #expect(refresh == refreshCopy)
        await refreshCopy.actions()
        #expect(calls == ["second"])

        let paletteHandler = PaletteAction.Handler { calls.append("p1") }
        let palette = PaletteAction(availability: .init(), handler: paletteHandler)
        let paletteCopy = palette
        paletteHandler.actions = { calls.append("p2") }
        #expect(palette == paletteCopy)
        paletteCopy.actions()
        #expect(calls == ["second", "p2"])

        let historyHandler = HistoryActions.Handler((back: { calls.append("b1") }, forward: { calls.append("f1") }))
        let h1 = HistoryActions(availability: .init(canGoBack: true, canGoForward: false), handler: historyHandler)
        historyHandler.actions.back = { calls.append("b2") }
        let h2 = HistoryActions(availability: .init(canGoBack: true, canGoForward: false), handler: historyHandler)
        let h3 = HistoryActions(availability: .init(canGoBack: true, canGoForward: true), handler: historyHandler)
        #expect(h1 == h2)
        #expect(h2 != h3)
        h1.actions.back()
        #expect(calls.last == "b2")

        let tabHandler = FileTabActions.Handler((close: { calls.append("c1") }, previous: {}, next: {}, show: { _ in }))
        let t1 = FileTabActions(availability: false, handler: tabHandler)
        tabHandler.actions.close = { calls.append("c2") }
        let t2 = FileTabActions(availability: false, handler: tabHandler)
        let t3 = FileTabActions(availability: true, handler: tabHandler)
        #expect(t1 == t2)
        #expect(t2 != t3)
        t1.actions.close()
        #expect(calls.last == "c2")

        let courseTabHandler = CourseTabAction.Handler { calls.append("tab1-\($0)") }
        let courseTab = CourseTabAction(availability: .init(), handler: courseTabHandler)
        let courseTabCopy = courseTab
        courseTabHandler.actions = { calls.append("tab2-\($0)") }
        #expect(courseTab == courseTabCopy)
        courseTabCopy.actions(.materials)
        #expect(calls.last == "tab2-materials")
    }

    private func checkTabSwitch(model: AppModel) async throws {
        let course = Course(courseId: 11, title: "Example course")
        await model.content.loadPlans(courseId: course.courseId)
        let navigation = model.navigation
        navigation.show(.course(course.courseId))
        let frame = NSRect(x: 0, y: 0, width: 1_000, height: 650)
        let host = NSHostingView(rootView:
            CourseDetailView(course: course)
                .environment(model)
                .environment(navigation)
                .transaction { $0.disablesAnimations = true }
        )
        let window = unshownWindow(host, frame.width, frame.height, .borderless, deferred: true)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(findScrollView(in: host))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 4_200))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.minY >= 4_000)

        navigation.selectCourseTab(.materials, courseId: course.courseId)
        host.layoutSubtreeIfNeeded()
        #expect(findScrollView(in: host, excluding: scroll) != nil)
        #expect(scroll.isDescendant(of: host))

        navigation.selectCourseTab(.plans, courseId: course.courseId)
        host.layoutSubtreeIfNeeded()
        #expect(scroll.isDescendant(of: host))
        #expect(scroll.contentView.bounds.minY >= 4_000)
        #expect(!window.isVisible)
    }

    private func findScrollView(in view: NSView, excluding excluded: NSScrollView? = nil) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll !== excluded { return scroll }
        return view.subviews.lazy.compactMap { findScrollView(in: $0, excluding: excluded) }.first
    }
}

/// The fixture app's routes, with a long plan history for every course.
private enum LongPlans {
    static let count = 250
    static let description = "<p>Read the <b>example</b> and discuss it in class.</p>"

    static func transport() -> RecordingTransport {
        let now = Date.now
        let plans = (1...count).map { id in
            let start = now.addingTimeInterval(Double(id - 101) * 86_400 - 3_600)
            return FixturePlans.plan(
                id: id, title: "Example plan \(id): weekly reading and discussion",
                start: start, stop: start.addingTimeInterval(7_200),
                description: description, topic: (1, "Example topic"), resources: [(id + 1_000, "Reading.pdf")])
        }
        let body = FixtureResponses.plansPage(plans)
        return RecordingTransport(fallback: FixtureTransport()) { request in
            request.routeTemplate == "course/{id}/plans/all/v1" ? .json(body) : nil
        }
    }
}
