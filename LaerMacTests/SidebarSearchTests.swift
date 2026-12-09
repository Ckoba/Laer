import AppKit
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
        defer { preferences.removePersistentDomain(forName: suite) }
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

    private func element(_ identifier: String, in host: NSView) async throws -> AnyObject {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            if let element = find(identifier, in: host) { return element }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(find(identifier, in: host), "\(identifier)")
    }

    private func find(_ identifier: String, in view: NSView) -> AnyObject? {
        func search(_ element: AnyObject) -> AnyObject? {
            if element.accessibilityIdentifier?() == identifier { return element }
            return element.accessibilityChildren?()?.lazy.compactMap { search($0 as AnyObject) }.first
        }
        return search(view) ?? view.subviews.lazy.compactMap { find(identifier, in: $0) }.first
    }
}
