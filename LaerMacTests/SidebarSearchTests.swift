import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct SidebarSearchTests {
    @Test(arguments: [true, false])
    func globalSearchOpensThePalette(showsSidebar: Bool) async throws {
        let (preferences, suite) = try makeTestDefaults("SidebarSearch")
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(showsSidebar, forKey: "showsSidebar")

        try await withTestModel { model in
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(preferences))
            let container = NSView(frame: try #require(window.contentView).bounds)
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            window.contentView = container
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            let search = try await element("rail.search", in: host)
            let home = try await element("rail.home", in: host)
            let searchFrame = try #require(search.accessibilityFrame?())
            let homeFrame = try #require(home.accessibilityFrame?())
            let compactRowWidth = Size.sidebarIconSlot + 2 * Space.s8
            #expect((homeFrame.width > compactRowWidth) == showsSidebar)
            #expect(AccessibilityTree.label(of: search) == "Search")
            #expect(search.accessibilityRole?() == .button)
            #expect(searchFrame.minX == homeFrame.minX)
            #expect(searchFrame.height == homeFrame.height)
            #expect(searchFrame.minY > homeFrame.maxY)
            #expect(AccessibilityTree.identified("topbar.search", in: host) == nil)
            #expect(AccessibilityTree.identified("rail.upcoming", in: host) == nil)

            #expect(!model.navigation.isPaletteOpen)
            #expect(search.accessibilityPerformPress?() == true)
            #expect(model.navigation.isPaletteOpen)
            _ = try await element("palette", in: host)
            #expect(!window.isVisible)
        }
    }

    /// An archived course has no row of its own in the sidebar, so the row that leads to it is marked while it is open.
    @Test func theArchiveRowIsMarkedWhileAnArchivedCourseIsOpen() async throws {
        let (preferences, suite) = try makeTestDefaults("SidebarArchive")
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(true, forKey: "showsSidebar")
        try await withTestModel(transport: NewArchiveSpecTests.transport()) { model in
            await model.courses.refresh()
            model.courses.starred = [11]
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences))
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            for (course, isMarked) in [(11, false), (12, true), (11, false)] {
                model.navigation.show(.course(course))
                await waitUntil {
                    host.layoutSubtreeIfNeeded()
                    return (try? await element("rail.archive", in: host))?.isAccessibilitySelected?() == isMarked
                }
                let row = try await element("rail.archive", in: host)
                #expect(row.isAccessibilitySelected?() == isMarked, "course \(course)")
            }
        }
    }

    /// The same card as the button in Resources, which says what will be saved, and nothing is saved before Save.
    @Test func aCoursesMenuOffersToSaveItAndAsksFirst() async throws {
        let (preferences, suite) = try makeTestDefaults("SidebarSave")
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(true, forKey: "showsSidebar")
        try await withTestModel { model in
            await model.courses.refresh()
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences))
            let window = unshownWindow(host, 1180, 760)
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            defer {
                for child in window.childWindows ?? [] { child.close() }
                window.orderOut(nil)
                window.contentView = nil
            }
            let row = try await element("sidebar.course.11", in: host)
            let frame = window.convertFromScreen(try #require(row.accessibilityFrame?()))
            let event = try NSEvent.mouse(.rightMouseDown, at: CGPoint(x: frame.midX, y: frame.midY), in: window)
            let menu = try #require(menu(in: host, for: event))
            let item = try #require(menu.items.firstIndex { $0.title == "Save course" }, "\(menu.items.map(\.title))")
            menu.performActionForItem(at: item)
            @MainActor func card() -> [String] {
                (window.childWindows ?? []).compactMap(\.contentView).flatMap { AccessibilityTree.texts(in: $0) }
            }
            await waitUntil { card().contains { $0.contains("file") } }
            #expect(card().contains("Save course") && card().contains { $0.contains("file") }, "\(card())")
            #expect(model.files.offline.progress == nil && model.files.saved.values.isEmpty)
        }
    }

    private func menu(in view: NSView, for event: NSEvent) -> NSMenu? {
        if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
        return view.subviews.reversed().lazy.compactMap { menu(in: $0, for: event) }.first
    }

    private func element(_ identifier: String, in host: NSView) async throws -> AnyObject {
        try await host.layOut(20, every: 50, until: AccessibilityTree.identified(identifier, in: host) != nil)
        return try #require(AccessibilityTree.identified(identifier, in: host), "\(identifier)")
    }
}
