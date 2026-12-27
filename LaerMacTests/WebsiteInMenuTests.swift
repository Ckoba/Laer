import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// The website is a fallback (owner, 8 Dec 2026): where a screen offers it, it sits in a ⋯ menu, never a button of its own.
@MainActor
struct WebsiteInMenuTests {
    static let website = URL(string: "https://example.itslearning.com/Page/841")!
    static let websiteLabel = String(localized: "Open on the website")

    /// The menu item opens the address it is given, through the environment's `openURL`.
    @Test func theMenuItemOpensItsAddress() throws {
        guard #available(macOS 14.4, *) else { return }
        var opened: [URL] = []
        let item = OpenOnWebsiteItem(url: Self.website)
            .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
        let menu = NSHostingMenu(rootView: item)
        menu.update()
        let index = try #require(menu.items.firstIndex { $0.title == Self.websiteLabel }, "\(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
        #expect(opened == [Self.website])
    }

    /// What a hosted screen exposes: the buttons and ⋯ menus by label.
    static func controls(in view: some View, expectsMenu: Bool, size: CGSize = CGSize(width: 720, height: 480)) async throws
        -> (buttons: [String], menus: [String]) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        var elements: [AnyObject] = []
        // Wait for the screen to draw: its buttons, and its menu where the caller expects one.
        func drawn() -> Bool {
            let roles = elements.compactMap { $0.accessibilityRole?() }
            return roles.contains(.button) && (!expectsMenu || roles.contains { [.menuButton, .popUpButton].contains($0) })
        }
        for _ in 0..<80 where !drawn() {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            elements = AccessibilityTree.elements(in: host)
        }
        // SwiftUI can hand back an attributed string as a label, which must not be bridged straight to String.
        func text(_ element: AnyObject, _ selector: Selector) -> String? {
            guard let object = element as? NSObject, object.responds(to: selector) else { return nil }
            switch object.perform(selector)?.takeUnretainedValue() {
            case let string as String where !string.isEmpty: return string
            case let attributed as NSAttributedString where !attributed.string.isEmpty: return attributed.string
            default: return nil
            }
        }
        func label(of element: AnyObject) -> String? {
            text(element, #selector(NSAccessibilityProtocol.accessibilityLabel))
                ?? text(element, #selector(NSAccessibilityProtocol.accessibilityTitle))
                ?? text(element, #selector(NSAccessibilityProtocol.accessibilityHelp))
        }
        func labels(_ roles: [NSAccessibility.Role]) -> [String] {
            elements.filter { roles.contains($0.accessibilityRole?() ?? .unknown) }.compactMap(label(of:))
        }
        return (labels([.button]), labels([.menuButton, .popUpButton]))
    }

    /// The reader's floating row holds Back and one ⋯ menu; the website has no button there.
    @Test func theMaterialReaderKeepsTheWebsiteInItsMenu() async throws {
        let reader = NewMaterialReader(title: "Week 3", headingID: "reader.heading", website: Self.website, onBack: {}) {
            Text("Body")
        }
        let shown = try await Self.controls(in: reader, expectsMenu: true)
        #expect(shown.buttons.contains("Back"), "\(shown)")
        #expect(!shown.buttons.contains(Self.websiteLabel), "\(shown)")
        #expect(shown.menus == ["More"], "\(shown)")
    }

    /// Material Laer can't show keeps its one Open on the website button as its content.
    @Test func websiteOnlyMaterialStillShowsItsOneButton() async throws {
        let reader = NewMaterialReader(title: "Survey map", headingID: "reader.heading", website: Self.website,
                                       websiteOnly: true, onBack: {}) { Text("Body") }
        let shown = try await Self.controls(in: reader, expectsMenu: false)
        #expect(shown.buttons.filter { $0 == Self.websiteLabel }.count == 1, "\(shown)")
        #expect(shown.menus.isEmpty, "\(shown)")
    }

    private static func calendarController(personal: Bool, model: AppModel) -> (block: ScheduleBlock, inspector: (Bool) -> NewCalendarInspector)? {
        let start = CalendarDetailsFixture.start
        var event = CalendarEvent(eventId: 7, title: "Marine Ecology", fromDate: start, toDate: start.addingTimeInterval(5400),
                                  courseId: personal ? nil : CalendarDetailsFixture.courseID)
        if personal { event.eventType = "Personal" }
        guard let block = WeekSchedule.days(events: [event], weekContaining: start, calendar: CalendarDetailsFixture.calendar)
            .flatMap(\.blocks).first else { return nil }
        return (block, { narrow in
            NewCalendarInspector(event: block, task: nil, now: start, findTask: { _ in }, showsEventActions: narrow)
        })
    }

    /// A personal event has no plan or course; its inspector offered a prominent "Open website" button.
    /// The website is now a ⋯ menu item there, and no button of its own.
    @Test func aPersonalEventKeepsTheWebsiteInItsMenu() async throws {
        try await withTestModel(transport: CalendarDetailsFixture.transport()) { model in
            await model.refreshCourses()
            let made = try #require(Self.calendarController(personal: true, model: model))
            let inspector = made.inspector(false).environment(model).environment(model.navigation)
            let shown = try await Self.controls(in: inspector, expectsMenu: true)
            #expect(!shown.buttons.contains { $0.localizedCaseInsensitiveContains("website") }, "\(shown)")
            #expect(shown.menus == ["More event actions"], "\(shown)")
        }
    }

    /// The narrow event details keep their one menu, and the website is not repeated as a button beside it.
    @Test func theNarrowEventDetailsKeepTheWebsiteInTheirMenu() async throws {
        try await withTestModel(transport: CalendarDetailsFixture.transport()) { model in
            await model.refreshCourses()
            await model.loadPlans(courseId: CalendarDetailsFixture.courseID)
            let made = try #require(Self.calendarController(personal: false, model: model))
            let inspector = made.inspector(true).environment(model).environment(model.navigation)
            let shown = try await Self.controls(in: inspector, expectsMenu: true)
            #expect(!shown.buttons.contains { $0.localizedCaseInsensitiveContains("website") }, "\(shown)")
            #expect(shown.menus == ["More event actions"], "\(shown)")

            guard #available(macOS 14.4, *) else { return }
            let menu = NSHostingMenu(rootView: NewCalendarInspector.EventMenuItems(
                presentation: NewCalendarEventPresentation(made.block, model: model), copyTitle: "Copy time", copyTime: {}
            ).environment(model).environment(model.navigation))
            menu.update()
            #expect(menu.items.map(\.title) == ["Open course", "Copy time", Self.websiteLabel])
        }
    }
}
