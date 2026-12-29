import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct SceneContentTests {
    @Test func sceneContentRendersLecturesAndSettlesAfterUpdates() async throws {
        let renamedCourse = OSAllocatedUnfairLock(initialState: false)
        let now = Date()
        let plans = ["Map reading", "Field notes"].enumerated().map { index, title in
            let start = now.addingTimeInterval(Double(index + 1) * 86_400)
            return FixturePlans.plan(id: 601 + index, title: title, start: start, stop: start.addingTimeInterval(3600))
        }
        let transport = RecordingTransport(fallback: FixtureWorld()) { request in
            switch request.routeTemplate {
            case "course/{id}/plans/all/v1":
                .json(FixtureResponses.plansPage(request.path.contains("/12/") ? plans : []))
            case "courses/v4" where renamedCourse.withLock({ $0 }):
                .json(FixtureResponses.page(#"{"CourseId":12,"Title":"Updated example course"}"#, count: 1))
            default:
                nil
            }
        }
        try await withTestModel(transport: transport) { model in
            try await checkSceneContent(model: model, renameCourse: { renamedCourse.withLock { $0 = true } })
        }
    }

    @Test func refreshesOncePerActivationAndWake() async throws {
        var calls = 0
        let host = NSHostingView(rootView: Color.clear.modifier(RefreshOnActivation { calls += 1 }))
        let window = offscreenWindow(host)
        defer { window.contentView = nil }
        try await update(host)
        #expect(calls == 0)

        for activation in 1...2 {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            try await update(host)
            #expect(calls == activation)
        }

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        try await update(host)
        #expect(calls == 3)
        try await update(host)
        #expect(calls == 3)
        #expect(!window.isVisible)
    }

    /// A closed window's views have cleaned up after themselves, so one that opens again never shows the same ones.
    @Test func aWindowOpenedAgainMakesItsContentAnew() async throws {
        final class Views: ObservableObject {}
        final class Shown { var views: [Views] = [] }
        struct Content: View {
            let shown: Shown
            // Made once for each time SwiftUI makes the view.
            @StateObject private var views = Views()
            var body: some View { Color.clear.onAppear { shown.views.append(views) } }
        }
        let shown = Shown()
        let host = NSHostingView(rootView: MadeForEachOpening { Content(shown: shown) })
        let window = offscreenWindow(host)
        defer { window.contentView = nil }
        try await update(host)
        try await update(host)
        #expect(shown.views.count == 1, "the first opening made its views twice")
        window.contentView = nil
        try await update(host)
        window.contentView = host
        for _ in 0..<50 where shown.views.last === shown.views.first { try await update(host) }
        #expect(shown.views.last !== shown.views.first, "the window still shows the views it closed with")
    }

    /// A click in the Dock opens the closed window where it was (owner, 29 Dec 2026), also where something was opened
    /// from the menu bar meanwhile. SwiftUI shows the new views before it is done with the old ones.
    @Test(arguments: [false, true])
    func aWindowOpenedAgainIsWhereItWas(openedMeanwhile: Bool) async throws {
        try await withTestModel(transport: specTransport { _ in nil }) { model in
            await model.courses.refresh()
            let (defaults, suite) = try makeTestDefaults("LaerWindowReopened")
            defer { discardTestDefaults(defaults, suite: suite) }
            let day = Date(timeIntervalSince1970: 1_800_000_000)
            model.navigation.calendarPosition.date = day
            if !openedMeanwhile { model.navigation.openThread(77) }
            let host = NSHostingView(rootView: MadeForEachOpening { MainView() }
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            for _ in 0..<3 { try await update(host) }

            window.contentView = nil
            try await update(host)
            if openedMeanwhile { model.navigation.openThread(77) }
            window.contentView = host
            for _ in 0..<10 { try await update(host) }
            #expect(model.navigation.selectedThread == 77)
            #expect(model.navigation.calendarPosition.date == day)

            model.navigation.show(.home)
            try await update(host)
            window.contentView = nil
            try await update(host)
            window.contentView = host
            for _ in 0..<10 { try await update(host) }
            #expect(model.reader.keyFocusForOpen != nil, "a file opened now does not take the keyboard")
        }
    }

    /// The window owns what Updates shows, so a page made anew on each visit has the posts of the last one.
    @Test func updatesFillsTheLoaderTheWindowKeeps() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let (defaults, suite) = try makeTestDefaults("LaerUpdatesLoader")
            defer { discardTestDefaults(defaults, suite: suite) }
            model.navigation.show(.updates)
            let feed = UpdatesFeedLoader()
            let host = NSHostingView(rootView: MainView(updatesLoader: feed)
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return !feed.content(in: model, courseID: nil).posts.isEmpty
            }
            #expect(!feed.content(in: model, courseID: nil).posts.isEmpty)
        }
    }

    /// Each visit to Updates starts from the saved posts: a failure of the last visit does not come along.
    @Test(arguments: [AppModel.Selection.home, .course(12)])
    func updatesStartsAVisitWithoutTheLastOnesFailure(leavingFor other: AppModel.Selection) async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if failing.withLock({ $0 }), request.path.contains("/11/") { return .json("{}", status: 503) }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let (defaults, suite) = try makeTestDefaults("LaerUpdatesVisit")
            defer { discardTestDefaults(defaults, suite: suite) }
            model.navigation.show(.updates)
            let feed = UpdatesFeedLoader()
            let host = NSHostingView(rootView: MainView(updatesLoader: feed)
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            @MainActor func pageIsOpen() -> Bool {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.identified("updates.redesigned", in: host) != nil
            }
            @MainActor func status() -> UpdatesFeed.Status { feed.content(in: model, courseID: nil).status }
            await waitUntil { pageIsOpen() && status() == .current }
            try #require(pageIsOpen() && status() == .current)

            failing.withLock { $0 = true }
            await feed.load(using: model, refreshing: true)
            try #require(status() == .failed)
            model.navigation.show(other)
            await waitUntil { !pageIsOpen() }
            try #require(!pageIsOpen())

            model.navigation.show(.updates)
            await waitUntil { pageIsOpen() && status() == .current }
            #expect(status() == .current)
            #expect(feed.content(in: model, courseID: 11).posts.map(\.bulletin.id) == [7])
        }
    }

    @Test func calendarLoadsTheSharedNotificationsBeforeTheBellOpens() async throws {
        let transport = specTransport { _ in nil }
        try await withTestModel(transport: transport) { model in
            let (defaults, suite) = try makeTestDefaults("LaerCalendarBell")
            defer { discardTestDefaults(defaults, suite: suite) }
            model.navigation.show(.calendar)
            let previousReads = transport.requests.count { $0.routeTemplate == "instantmessages/messagethreads/v4" }
            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            try await update(host)

            for _ in 0..<50 where transport.requests.count(where: {
                $0.routeTemplate == "instantmessages/messagethreads/v4"
            }) == previousReads {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(transport.requests.count { $0.routeTemplate == "instantmessages/messagethreads/v4" } > previousReads)
            #expect(!window.isVisible)
        }
    }

    /// An empty list looks the same whether it was just read or could not be read again, so Refresh says which.
    @Test(arguments: [CourseTab.plans, .materials]) func aFailedRefreshOfAnEmptyListIsSaid(tab: CourseTab) async throws {
        let fails = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.path.contains("/13/") else { return nil }
            switch request.routeTemplate {
            case "course/{id}/plans/all/v1", "courses/{id}/resources/v1":
                if fails.withLock({ $0 }) { return .json("{}", status: 403) }
                return tab == .plans ? .json(#"{"entityArray":[],"total":0,"currentPageIndex":0,"pageSize":100}"#) : nil
            default: return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            let (defaults, suite) = try makeTestDefaults("LaerStaleEmpty")
            defer { discardTestDefaults(defaults, suite: suite) }
            func read() async {
                if tab == .plans { await model.content.loadPlans(courseId: 13, force: true) }
                else { await model.content.refreshFolder(courseId: 13, folderId: nil) }
            }
            await read()
            if tab == .plans { model.navigation.openPlans(courseId: 13) } else { model.navigation.openResources(courseId: 13) }
            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            try await update(host)
            @MainActor func help() -> String? {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.elements(in: host)
                    .first { $0.accessibilityIdentifier?() == "topbar.refresh" }?.accessibilityHelp?()
            }
            await waitUntil { help() == "Refresh" }
            try #require(help() == "Refresh")

            fails.withLock { $0 = true }
            await read()
            let words = tab == .plans ? "Plans couldn’t be refreshed" : "Resources couldn’t be refreshed"
            await waitUntil { help()?.hasPrefix(words) == true }
            #expect(help()?.hasPrefix(words) == true, "\(help() ?? "none")")
        }
    }

    @Test func returningToHomeRefreshesNotificationsOnceAndKeepsCachedRowsOnFailure() async throws {
        let firstRead = OSAllocatedUnfairLock(initialState: true)
        let transport = specTransport { request in
            guard request.routeTemplate == "notifications/v2" else { return nil }
            return firstRead.withLock { first in
                defer { first = false }
                if first {
                    return .json(FixtureResponses.page(#"{"NotificationId":71,"Text":"Reading posted"}"#, count: 1))
                }
                return .json("{}", status: 400)
            }
        }
        try await withTestModel(transport: transport) { model in
            let (defaults, suite) = try makeTestDefaults("LaerHomeBell")
            defer { discardTestDefaults(defaults, suite: suite) }
            let activity = NewHomeActivity()
            let host = NSHostingView(rootView: MainView(homeActivity: activity)
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            try await update(host)
            for _ in 0..<50 where !activity.hasLoaded { try await Task.sleep(for: .milliseconds(20)) }
            try #require(activity.hasLoaded)
            let cached = activity.items(in: model).map(\.id)
            try #require(cached.contains("notification/71"))

            for _ in 0..<3 {
                NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            }
            for _ in 0..<50 where activity.isLoading || activity.loadProblem(in: model) == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(!activity.isLoading)
            try #require(activity.loadProblem(in: model) != nil)
            #expect(activity.items(in: model).map(\.id) == cached)

            await activity.refreshOnActivation(using: model)
            let reads = transport.requests.count { $0.routeTemplate == "notifications/v2" }
            #expect(reads == 2)
        }
    }

    @Test func missingCourseOffersAHomeButtonInTheNewInterface() async throws {
        try await withTestModel { model in
            let (defaults, suite) = try makeTestDefaults("LaerMissingCourse")
            defer { discardTestDefaults(defaults, suite: suite) }
            model.navigation.show(.course(9001))

            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = unshownWindow(host, 900, 600)
            defer { window.contentView = nil }
            try await update(host)

            func homeButton(in element: AnyObject) -> AnyObject? {
                if element.accessibilityIdentifier?() == "missing-course.home" { return element }
                return (element.accessibilityChildren?() ?? []).lazy.compactMap { homeButton(in: $0 as AnyObject) }.first
            }
            let button = try #require(homeButton(in: host), "The missing-course page has no Home action")
            #expect(button.accessibilityPerformPress?() == true)
            #expect(model.selection == .home)
            #expect(!window.isVisible)
        }
    }

    private func checkSceneContent(model: AppModel, renameCourse: () -> Void) async throws {
        await model.courses.refresh()
        await model.courses.refreshStarred()
        await model.content.loadActivePlans()
        await model.waitForSearchReadyForTesting()
        model.account?.school.links = []
        model.navigation.show(.course(12))

        let (defaults, suite) = try makeTestDefaults("LaerSceneContent")
        defer { discardTestDefaults(defaults, suite: suite) }

        let renders = SceneRenders()
        let updater = Updater()
        let host = NSHostingView(rootView:
            HStack {
                LaerWindowContent(model: model, updater: updater)
                CommandReader(content: LaerCommandContent(model: model, updater: updater), renders: renders)
            }
            .defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true }
        )
        let window = offscreenWindow(host)
        defer { window.contentView = nil }
        try await settle(host, renders: renders)

        #expect(renders.commands > 0)
        let beforeUpdate = renders.commands
        renameCourse()
        await model.courses.refresh()
        try await settle(host, renders: renders)
        #expect((1...6).contains(renders.commands - beforeUpdate))

        let beforeNoise = renders.commands
        for step in 1...4 {
            defaults.set(step, forKey: "unrelatedPreference")
            try await settle(host, renders: renders)
        }
        #expect(renders.commands == beforeNoise, "Unrelated preference writes must not redraw the commands")
        #expect(!window.isVisible)
        #expect(!window.isKeyWindow)
    }

    private func offscreenWindow(_ host: NSView, size: NSSize = NSSize(width: 1280, height: 760)) -> NSWindow {
        let frame = NSRect(origin: .zero, size: size)
        let window = unshownWindow(host, frame.width, frame.height, .borderless, deferred: true)
        window.setContentSize(size)
        return window
    }

    private func update(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        // Allow scheduled SwiftUI, KVO and RunLoop.main delivery to complete between writes.
        try await Task.sleep(for: .milliseconds(15))
        host.layoutSubtreeIfNeeded()
    }

    private func settle(_ host: NSView, renders: SceneRenders) async throws {
        let maximumPasses = 8
        for pass in 1...maximumPasses {
            let previous = renders.total
            try await update(host)
            if renders.total == previous { return }
            try #require(pass < maximumPasses, "Hosted scene content did not settle within \(maximumPasses) layout passes")
        }
    }
}

@MainActor
private final class SceneRenders {
    var commands = 0 { didSet { checkRenderBudget() } }
    var total: Int { commands }

    private func checkRenderBudget() {
        // SwiftUI can re-enter a body without returning from layout. Check inside the body probes.
        guard total > 128 else { return }
        let message = "Hosted scene exceeded 128 renders. Check for preference writes from a view body."
        Issue.record("\(message)")
        preconditionFailure(message)
    }
}

private struct CommandReader: View {
    var content: LaerCommandContent
    let renders: SceneRenders

    var body: some View {
        let _ = renders.commands += 1
        ScrollView {
            VStack {
                content.newItem
                content.closeItem
                content.windowArrangement
                content.toolbar
                content.go
                content.appSettings
                content.updates
            }
        }
    }
}
