import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct PlansScrollingTests {
    @Test(arguments: [true, false])
    func scrollsLongPlansBesideReader(showsTopics: Bool) async throws {
        let model = await AppModel.forTesting(transport: LongPlans.transport())
        do {
            try await checkScrolling(model: model, showsTopics: showsTopics)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    @Test func keepsPlansScrollWhenSwitchingCourseTabs() async throws {
        let model = await AppModel.forTesting(transport: LongPlans.transport())
        do {
            try await checkTabSwitch(model: model)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    @Test func showsTopicsKeyIsDotlessAndMigratesLegacyPreference() throws {
        #expect(!PlansView.showsTopicsKey.contains("."))
        let suite = "LaerPlansPreference.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: PlansView.legacyShowsTopicsKey)
        LaerScenePreferences.migrate(in: defaults)
        #expect(defaults.object(forKey: PlansView.showsTopicsKey) as? Bool == false)
        #expect(defaults.object(forKey: PlansView.legacyShowsTopicsKey) == nil)

        // Already-migrated values are never overwritten by a stale legacy entry.
        defaults.set(true, forKey: PlansView.legacyShowsTopicsKey)
        LaerScenePreferences.migrate(in: defaults)
        #expect(defaults.object(forKey: PlansView.showsTopicsKey) as? Bool == false)
    }

    @Test func unrelatedDefaultsWritesDoNotInvalidateShowsTopicsStorage() async throws {
        let suite = "LaerPlansStorageProbe.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacyRedraws = 0
        var topicsRedraws = 0
        var renderedTopics: Bool?
        let host = NSHostingView(rootView:
            HStack {
                AppStorageProbe(key: PlansView.legacyShowsTopicsKey) { _ in legacyRedraws += 1 }
                AppStorageProbe(key: PlansView.showsTopicsKey) { value in
                    renderedTopics = value
                    topicsRedraws += 1
                }
            }
            .defaultAppStorage(defaults)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.contentView = host
        defer { window.contentView = nil }

        func waitForRedraw(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(5))
            } while ContinuousClock.now < deadline
            try #require(condition(), "Timed out waiting for AppStorage to redraw")
        }

        host.layoutSubtreeIfNeeded()
        defaults.set(false, forKey: PlansView.showsTopicsKey)
        try await waitForRedraw { renderedTopics == false }
        let topicsBaseline = topicsRedraws
        for value in 1...10 {
            // The dotted key observes all writes. Wait for each delivery before sending the
            // next write so SwiftUI cannot coalesce them into one redraw.
            let legacyBaseline = legacyRedraws
            defaults.set(value, forKey: "unrelatedPreference")
            try await waitForRedraw { legacyRedraws > legacyBaseline }
        }
        #expect(topicsRedraws == topicsBaseline)

        defaults.set(true, forKey: PlansView.showsTopicsKey)
        try await waitForRedraw { renderedTopics == true }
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

        let tabHandler = FileTabActions.Handler((close: { calls.append("c1") }, previous: {}, next: {}))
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

        let navigation = Navigation()
        let bindingA = navigation.tabBinding(for: 42)
        let bindingB = navigation.tabBinding(for: 42)
        bindingA.wrappedValue = .materials
        #expect(bindingB.wrappedValue == .materials)
        #expect(navigation.tab(for: 42) == .materials)
    }

    private func checkTabSwitch(model: AppModel) async throws {
        let course = Course(courseId: 11, title: "Example course")
        await model.loadPlans(courseId: course.courseId)
        let navigation = model.navigation
        navigation.show(.course(course.courseId))
        let frame = NSRect(x: 0, y: 0, width: 1_000, height: 650)
        let host = NSHostingView(rootView:
            CourseDetailView(course: course)
                .environment(model)
                .environment(navigation)
                .transaction { $0.disablesAnimations = true }
        )
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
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

    private func checkScrolling(model: AppModel, showsTopics: Bool) async throws {
        let course = Course(courseId: 11, title: "Example course")
        await model.loadPlans(courseId: course.courseId)
        try #require(model.plans[course.courseId]?.count == LongPlans.count)
        let html = LongPlans.description
        _ = await RichTextCache.loadBlocks(html, key: RichTextCache.key(for: html))
        let navigation = model.navigation

        let suite = "LaerPlansScrolling.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(showsTopics, forKey: PlansView.showsTopicsKey)

        let frame = NSRect(x: 0, y: 0, width: 1000, height: 650)
        let host = NSHostingView(rootView:
            ViewerSplit { PlansView(course: course) }
                .environment(model)
                .environment(navigation)
                .transaction { $0.disablesAnimations = true }
                .defaultAppStorage(defaults)
        )
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        window.setContentSize(frame.size)
        let clock = ContinuousClock()
        let layoutStart = clock.now
        host.layoutSubtreeIfNeeded()
        let initialLayout = layoutStart.duration(to: clock.now)

        let scroll = try #require(findScrollView(in: host))
        let document = try #require(scroll.documentView)
        try #require(document.frame.height > 4_200 + frame.height)
        #expect((document.frame.height > 9_000) == showsTopics)
        let viewport = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: viewport)
        let scrollStart = clock.now
        for offset in stride(from: 350, through: 4_200, by: 350) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: viewport)
        }
        #expect(scroll.contentView.bounds.minY >= 4_000)
        let scrolling = scrollStart.duration(to: clock.now)
        model.viewerItem = ViewerItem(id: "example", title: "Example reading.pdf", fileURL: nil)
        let splitStart = clock.now
        host.layoutSubtreeIfNeeded()
        let splitLayout = splitStart.duration(to: clock.now)
        #expect(scroll.contentView.bounds.minY >= 4_000)
        #expect(document.frame.width < 600)
        #expect(!window.isVisible)

        // Offscreen layout and bitmap drawing measure synchronous work. Trackpad events and
        // compositor frame delivery need a visible window. Allow 25 ms per draw for shared CI.
        // The release workflow skips these budgets: its shared runners time too unevenly to gate a release.
        guard ProcessInfo.processInfo.environment["LAER_SKIP_TIMING_BUDGETS"] != "1" else { return }
        #expect(initialLayout < .milliseconds(200))
        #expect(scrolling < .milliseconds(300))
        #expect(splitLayout < .milliseconds(200))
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

private struct AppStorageProbe: View {
    @AppStorage private var value: Bool
    let onBody: (Bool) -> Void

    init(key: String, onBody: @escaping (Bool) -> Void) {
        _value = AppStorage(wrappedValue: true, key)
        self.onBody = onBody
    }

    var body: some View {
        onBody(value)
        return Text(value ? "topics" : "plans")
    }
}
