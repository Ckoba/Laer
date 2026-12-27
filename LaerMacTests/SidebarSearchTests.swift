import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct SidebarSearchTests {
    @Test(arguments: [true, false], [true, false])
    func globalSearchOpensThePalette(usesNewUI: Bool, showsSidebar: Bool) async throws {
        let suite = "SidebarSearch-\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(usesNewUI, forKey: HomeInterface.preferenceKey)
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

            let search = try await element(usesNewUI ? "rail.search" : "topbar.search", in: host)
            let home = try await element("rail.home", in: host)
            let searchFrame = try #require(search.accessibilityFrame?())
            let homeFrame = try #require(home.accessibilityFrame?())
            let compactRowWidth = Size.sidebarIconSlot + 2 * Space.s8
            #expect((homeFrame.width > compactRowWidth) == showsSidebar)
            #expect(AccessibilityTree.label(of: search) == "Search")
            #expect(search.accessibilityRole?() == .button)
            if usesNewUI {
                #expect(searchFrame.minX == homeFrame.minX)
                #expect(searchFrame.height == homeFrame.height)
                #expect(searchFrame.minY > homeFrame.maxY)
                #expect(find("topbar.search", in: host) == nil)
                #expect(find("rail.upcoming", in: host) == nil)
            } else {
                let assignments = try await element("rail.upcoming", in: host)
                let assignmentsFrame = try #require(assignments.accessibilityFrame?())
                #expect(homeFrame.minY > assignmentsFrame.maxY)
                #expect(find("rail.search", in: host) == nil)
            }

            #expect(!model.navigation.isPaletteOpen)
            #expect(search.accessibilityPerformPress?() == true)
            #expect(model.navigation.isPaletteOpen)
            _ = try await element("palette", in: host)
            #expect(!window.isVisible)
        }
    }

    /// The same card as the button in Resources, which says what will be saved, and nothing is saved before Save.
    @Test func aCoursesMenuOffersToSaveItAndAsksFirst() async throws {
        let suite = "SidebarSave-\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(true, forKey: HomeInterface.preferenceKey)
        preferences.set(true, forKey: "showsSidebar")
        try await withTestModel { model in
            await model.refreshCourses()
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences))
            window.contentView = host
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
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(menu(in: host, for: event))
            let item = try #require(menu.items.firstIndex { $0.title == "Save course" }, "\(menu.items.map(\.title))")
            menu.performActionForItem(at: item)
            @MainActor func card() -> [String] {
                (window.childWindows ?? []).compactMap(\.contentView).flatMap { AccessibilityTree.texts(in: $0) }
            }
            await waitUntil { card().contains { $0.contains("file") } }
            #expect(card().contains("Save course") && card().contains { $0.contains("file") }, "\(card())")
            #expect(model.offlineFileSaves.progress == nil && model.savedAssets.values.isEmpty)
        }
    }

    private func menu(in view: NSView, for event: NSEvent) -> NSMenu? {
        if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
        return view.subviews.reversed().lazy.compactMap { menu(in: $0, for: event) }.first
    }

    private func element(_ identifier: String, in host: NSView) async throws -> AnyObject {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            if let element = find(identifier, in: host) { return element }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(find(identifier, in: host), "\(identifier)")
    }

    private func find(_ identifier: String, in view: NSView) -> AnyObject? {
        AccessibilityTree.first(in: view) { $0.accessibilityIdentifier?() == identifier }
    }
}
