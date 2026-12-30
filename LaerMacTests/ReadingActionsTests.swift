import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: what a right-click on a reading with no file offers. Its text can be selected too, and AppKit's own
/// menu for selected text must not take the place of this one.
@MainActor
struct ReadingActionsTests {
    @Test(arguments: [true, false]) func aReadingOffersItsReferenceAndTheLibraryOnlyWhenThereIsOne(hasLibrary: Bool) async throws {
        let (defaults, suite) = try makeTestDefaults("LaerReading")
        defer { discardTestDefaults(defaults, suite: suite) }
        try await withTestModel { model in
            if hasLibrary {
                defaults.set("https://library.example/find?q=gravity", forKey: LibrarySearchAddress.preferenceKey(account: model.accountKey))
            }
            var opened: [URL] = []
            let reading = NewCourseReading(title: "Skua, R. (2014). Who owns the beach? Shore Review, 3", link: nil)
            let shownReading = try #require(NewCoursePlanMaterials.make(readings: [reading], files: [], title: "", note: "").readings.first)
            let row = NewHomeLectureReading(reading: shownReading)
                .environment(model)
                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
                .defaultAppStorage(defaults)
            let size = CGSize(width: 520, height: 60)
            let host = NSHostingView(rootView: row.frame(width: size.width, height: size.height))
            let window = unshownWindow(host, size.width, size.height)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            let shown = try #require(Self.menu(at: CGPoint(x: 80, y: 30), in: host))
            #expect(shown.items.map(\.title) == (hasLibrary ? ["Copy Reference", "Search Library"] : ["Copy Reference"]))
            #expect(opened.isEmpty)

            // Words selected in it keep AppKit's menu, which can copy just them.
            func text(in view: NSView) -> NSView? {
                view.acceptsFirstResponder && view !== host ? view : view.subviews.lazy.compactMap { text(in: $0) }.first
            }
            let selectable = try #require(text(in: host))
            try #require(window.makeFirstResponder(selectable))
            _ = selectable.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
            let selected = Self.menu(at: CGPoint(x: 80, y: 30), in: host)?.items.map(\.title) ?? []
            #expect(selected.contains("Copy") && !selected.contains("Copy Reference"), "\(type(of: selectable)): \(selected)")
            guard hasLibrary, let index = shown.items.firstIndex(where: { $0.title == "Search Library" }) else { return }
            shown.performActionForItem(at: index)
            #expect(opened.map(\.absoluteString) == ["https://library.example/find?q=Skua%20Who%20owns%20the%20beach"])
        }
    }

    /// In Plans a reading's text becomes selectable once the pointer has been over its plan; its menu stays.
    @Test(.serializedCourseRenders) func aReadingInPlansKeepsItsMenuUnderThePointer() async throws {
        try await withTestModel { model in
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            await model.courses.refresh()
            let course = try #require(model.courses.all.first { $0.courseId == 11 })
            await model.content.loadPlans(courseId: 11)
            model.navigation.openPlans(courseId: 11)
            let size = CGSize(width: 1000, height: 700)
            let host = NSHostingView(rootView: NewCoursePlansView(
                course: course, query: "", width: size.width, height: size.height, todayRequests: 0, endSearch: {}
            ).environment(model).environment(model.navigation).frame(width: size.width, height: size.height))
            let window = unshownWindow(host, size.width, size.height, .borderless)
            defer { window.contentView = nil }
            _ = try #require(try await landedPlans(in: host))
            @MainActor func reading() -> AnyObject? {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.first(in: host) { element in
                    [AccessibilityTree.text(of: element), AccessibilityTree.label(of: element)].contains { $0?.hasPrefix("Author, A. (2020)") == true }
                }
            }
            await waitUntil { reading() != nil }
            try await quietRenders(in: host)
            let frame = window.convertFromScreen(try #require(reading()?.accessibilityFrame?()))
            // On its words: beside them the row answers, whatever lies over the text.
            let place = CGPoint(x: frame.minX + 60, y: frame.midY)
            #expect(Self.menu(at: place, in: host)?.items.first?.title == "Copy Reference")
            @MainActor func isSelectable() -> Bool {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.first(in: host) { $0 is RightClickPastText.Shield } != nil
            }
            try #require(!isSelectable())
            flags.forEach { $0.holdsText = true }
            await waitUntil { isSelectable() }
            try #require(isSelectable())
            #expect(Self.menu(at: place, in: host)?.items.first?.title == "Copy Reference")
        }
    }

    /// The menu of the view under the pointer. Only that view is asked: when it has none, macOS 15 gives the click to
    /// the text, which selects itself and opens AppKit's menu.
    private static func menu(at place: CGPoint, in host: NSView) -> NSMenu? {
        guard let window = host.window, let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return nil }
        // The queue makes it the application's current event, as a real click is.
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .rightMouseDown, until: Date(timeIntervalSinceNow: 1), inMode: .default, dequeue: true)
        return host.hitTest(place)?.menu(for: event)
    }
}
