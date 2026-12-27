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

    /// The window owns what Updates shows, so a page made anew on each visit has the posts of the last one.
    @Test func updatesFillsTheLoaderTheWindowKeeps() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let suite = "LaerUpdatesLoader-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            defaults.set(true, forKey: HomeInterface.preferenceKey)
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
            await model.refreshCourses()
            let suite = "LaerUpdatesVisit-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            defaults.set(true, forKey: HomeInterface.preferenceKey)
            model.navigation.show(.updates)
            let feed = UpdatesFeedLoader()
            let host = NSHostingView(rootView: MainView(updatesLoader: feed)
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = offscreenWindow(host)
            defer { window.contentView = nil }
            @MainActor func pageIsOpen() -> Bool {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "updates.redesigned" } != nil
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
            let suite = "LaerCalendarBell-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            defaults.set(true, forKey: HomeInterface.preferenceKey)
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
            let suite = "LaerHomeBell-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            defaults.set(true, forKey: HomeInterface.preferenceKey)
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
            let suite = "LaerMissingCourse-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            defaults.set(true, forKey: HomeInterface.preferenceKey)
            model.navigation.show(.course(9001))

            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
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
        await model.refreshCourses()
        await model.refreshStarred()
        await model.loadActivePlans()
        await model.waitForSearchReadyForTesting()
        model.studyLinks = []
        model.navigation.show(.course(12))

        let suite = "LaerSceneContent.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        // The menu bar item checked below is the classic interface's.
        defaults.set(false, forKey: HomeInterface.preferenceKey)
        defaults.set(true, forKey: LaerScenePreferences.showsMenuBarKey)
        defer { discardTestDefaults(defaults, suite: suite) }

        let renders = SceneRenders()
        let menuBarObserver = MenuBarBodyObserver { renders.menuBar += 1 }
        let updater = Updater()
        let host = NSHostingView(rootView:
            HStack {
                LaerWindowContent(model: model, updater: updater)
                VStack {
                    MenuBarView(model: model)
                        .environment(\.menuBarBodyEvaluated, menuBarObserver)
                    CommandReader(content: LaerCommandContent(model: model, updater: updater), renders: renders)
                }
            }
            .background(MenuBarWriteBack(renders: renders))
            .defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true }
        )
        let window = offscreenWindow(host)
        defer { window.contentView = nil }
        try await settle(host, renders: renders)

        try await checkRenderedLectures(model: model)
        #expect(renders.menuBar > 0)
        #expect(renders.commands > 0)

        let insertion = try #require(renders.insertion)
        insertion.wrappedValue = false
        #expect(!defaults.bool(forKey: LaerScenePreferences.showsMenuBarKey))
        try await settle(host, renders: renders)
        let beforeUpdate = (menuBar: renders.menuBar, commands: renders.commands)
        renameCourse()
        await model.refreshCourses()
        try await settle(host, renders: renders)
        let menuUpdates = renders.menuBar - beforeUpdate.menuBar
        let commandUpdates = renders.commands - beforeUpdate.commands
        #expect((1...6).contains(menuUpdates))
        #expect((1...6).contains(commandUpdates))

        let beforeNoise = (menuBar: renders.menuBar, commands: renders.commands, writeBacks: renders.writeBacks)
        for step in 1...4 {
            defaults.set(step, forKey: "unrelatedPreference")
            try await settle(host, renders: renders)
        }

        // AppKit echoes the current insertion value after scene updates. Replay that boundary
        // in bounded steps so a feedback loop fails an assertion instead of hanging the host.
        var previous = beforeNoise.writeBacks
        for _ in 0..<8 {
            guard renders.writeBacks > previous, let insertion = renders.insertion else { break }
            previous = renders.writeBacks
            insertion.wrappedValue = insertion.wrappedValue
            try await settle(host, renders: renders)
        }
        let writeBackRedraws = renders.writeBacks - beforeNoise.writeBacks
        #expect(writeBackRedraws == 0, "Unrelated preference writes must not redraw the menu bar content")
        #expect(renders.menuBar - beforeNoise.menuBar == 0)
        #expect(renders.commands - beforeNoise.commands == 0)

        defaults.set(true, forKey: LaerScenePreferences.showsMenuBarKey)
        defaults.set(true, forKey: HomeInterface.preferenceKey)
        try await settle(host, renders: renders)
        let hiddenClassic = try #require(renders.insertion)
        #expect(!hiddenClassic.wrappedValue)
        hiddenClassic.wrappedValue = false
        #expect(defaults.bool(forKey: LaerScenePreferences.showsMenuBarKey))

        defaults.set(false, forKey: HomeInterface.preferenceKey)
        try await settle(host, renders: renders)
        #expect(renders.insertion?.wrappedValue == true)
        #expect(!window.isVisible)
        #expect(!window.isKeyWindow)
    }

    private func checkRenderedLectures(model: AppModel) async throws {
        try #require(model.upcomingLectures().compactMap(\.plan.name) == ["Map reading", "Field notes"])
        let renders = SceneRenders()
        let menuBarObserver = MenuBarBodyObserver { renders.menuBar += 1 }
        let host = NSHostingView(rootView:
            MenuBarView(model: model)
                .environment(\.menuBarBodyEvaluated, menuBarObserver)
        )
        let window = offscreenWindow(host, size: NSSize(width: 340, height: 300))
        defer { window.contentView = nil }
        try await settle(host, renders: renders)
        let labels = AccessibilityTree.texts(in: host)
        for lecture in ["Map reading", "Field notes"] {
            #expect(labels.contains { $0.localizedCaseInsensitiveContains(lecture) },
                    "Missing lecture in the menu bar panel: \(lecture)")
        }
    }

    private func offscreenWindow(_ host: NSView, size: NSSize = NSSize(width: 1280, height: 760)) -> NSWindow {
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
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
    var menuBar = 0 { didSet { checkRenderBudget() } }
    var commands = 0 { didSet { checkRenderBudget() } }
    var writeBacks = 0 { didSet { checkRenderBudget() } }
    var insertion: Binding<Bool>?
    var total: Int { menuBar + commands + writeBacks }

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

private struct MenuBarWriteBack: View {
    @AppStorage(PlansView.showsTopicsKey) private var showsTopics = true
    private var insertion = MenuBarInsertion()
    let renders: SceneRenders

    // Explicit, because Xcode 26's memberwise initializer is private when a stored property is.
    init(renders: SceneRenders) {
        self.renders = renders
    }

    var body: some View {
        let _ = renders.writeBacks += 1
        let _ = renders.insertion = insertion.binding
        Color.clear.accessibilityHidden(showsTopics)
    }
}
