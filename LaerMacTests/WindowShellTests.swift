import AppKit
import SwiftUI
import Testing
@testable import Laer

/// The main window around the open page: what a resize costs, and which sidebar a narrow window shows.
@MainActor
@Suite(.serialized)
struct WindowShellTests {
    #if DEBUG
    /// The page is given a new frame at each step. Making it again would build all of it again.
    @Test func aWindowResizeDoesNotMakeTheOpenPageAgain() async throws {
        var layouts = 0, pages = 0
        var main = MainView()
        main.onWindowLayout = { layouts += 1 }
        main.onPageBuild = { pages += 1 }
        try await withWindow(main, width: 1300) { model, host in
            for screen in [AppModel.Selection.course(11), .messages, .calendar] {
                model.navigation.show(screen)
                try await host.layOut(10)
                try #require(pages > 0)
                (layouts, pages) = (0, 0)
                for step in 1...4 {
                    host.window?.setContentSize(CGSize(width: 1300 - step * 20, height: 760))
                    try await host.layOut(2)
                }
                #expect(layouts >= 4)
                #expect(pages == 0, "\(screen) was made \(pages) times in 4 steps")
            }
        }
    }
    #endif

    /// Every screen starts a narrow window without the sidebar and keeps its own choice; the courses share one. The
    /// choice for a wide window is another.
    @Test func eachScreenKeepsItsOwnSidebarInANarrowWindow() async throws {
        try await withWindow(MainView(), width: 760) { model, host in
            @MainActor func isShown() async throws -> Bool {
                try await host.layOut(10)
                let button = try toggle(in: host)
                return AccessibilityTree.label(of: button) == "Hide sidebar"
            }
            @MainActor func press() throws {
                let pressed = try toggle(in: host).accessibilityPerformPress?()
                try #require(pressed == true)
            }
            #expect(try await isShown() == false)
            try press()
            #expect(try await isShown())
            for screen in [AppModel.Selection.messages, .calendar, .updates, .upcoming, .course(11)] {
                model.navigation.show(screen)
                #expect(try await isShown() == false, "\(screen) took over another screen's sidebar")
            }
            try press()
            #expect(try await isShown())
            model.navigation.show(.course(12))
            #expect(try await isShown())
            model.navigation.show(.home)
            try press()
            #expect(try await isShown() == false)
            host.window?.setContentSize(CGSize(width: 1300, height: 760))
            #expect(try await isShown())
        }
    }

    /// Once opened in the smallest window, the sidebar came along each time the window went narrow again, and beside a file
    /// left the course some 100 pt. It folds however the window gets there: in one step, as Move & Resize does, or by the edge.
    @Test(arguments: [[CGFloat(735)], [1000, 900, 830, 815, 735]]) func theSidebarFoldsEachTimeTheWindowGetsNarrow(_ steps: [CGFloat]) async throws {
        try await withWindow(MainView(), width: 640) { model, host in
            @MainActor func resize(_ width: CGFloat) async throws -> String? {
                host.window?.setContentSize(CGSize(width: width, height: 760))
                try await host.layOut(10)
                return AccessibilityTree.label(of: try toggle(in: host))
            }
            model.navigation.show(.course(11))
            #expect(try await resize(640) == "Show sidebar")
            try #require(try toggle(in: host).accessibilityPerformPress?() == true)
            #expect(try await resize(640) == "Hide sidebar")
            #expect(try await resize(1300) == "Hide sidebar", "the wide window has a choice of its own")
            var label: String?
            for width in steps { label = try await resize(width) }
            #expect(label == "Show sidebar", "the sidebar stayed open at \(steps.last ?? 0) pt")
            #expect(try await resize(1300) == "Hide sidebar")
        }
    }

    private func toggle(in host: NSView) throws -> AnyObject {
        try #require(AccessibilityTree.identified("topbar.sidebar", in: host))
    }

    private func withWindow(_ main: MainView, width: CGFloat, _ body: (AppModel, NSView) async throws -> Void) async throws {
        let (preferences, suite) = try makeTestDefaults("LaerWindowShell")
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(true, forKey: "showsSidebar")
        try await withTestModel { model in
            await model.courses.refresh()
            let host = NSHostingView(rootView: main.environment(model).environment(Updater()).defaultAppStorage(preferences))
            let window = unshownWindow(host, width, 760, .borderless)
            defer { window.contentView = nil }
            try await host.layOut(10)
            try await body(model, host)
        }
    }
}
