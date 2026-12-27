import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: the course head's tabs show whole labels or fall back to the one menu, at the same width on
/// every tab, and a label never truncates.
@MainActor
struct NewCourseHeadFitTests {
    private struct Probe: View {
        let tab: CourseTab
        @State private var query = ""

        var body: some View {
            NewCourseHead(
                title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: tab, select: { _ in }, query: $query,
                searchLabel: tab == .plans ? "Search Plans" : tab == .materials ? "Search Resources" : nil,
                showsToday: tab == .plans, today: {}, hasWebsite: true, openWebsite: {}, edge: 28,
                searchInMenu: tab == .plans
            )
        }
    }

    private struct Reading {
        var segmented: Bool
        /// Each tab's button width against the width its label needs.
        var tabs: [(have: CGFloat, need: CGFloat)]
    }

    private func read(_ tab: CourseTab, width: CGFloat) async throws -> Reading {
        let size = CGSize(width: width, height: 60)
        let host = NSHostingView(rootView: Probe(tab: tab).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        // Wait for the head itself (its tabs or its menu), not just any element: the search field can come first.
        let ids = Set(CourseTab.redesigned.map(\.identifier))
        for _ in 0..<100 where AccessibilityTree.first(in: host, where: {
            ids.contains($0.accessibilityIdentifier?() ?? "") || Self.isTabMenu($0)
        }) == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let elements = AccessibilityTree.elements(in: host)
        let font = NewUITokens.nativeFont(.content)
        var tabs: [(CGFloat, CGFloat)] = []
        for tab in CourseTab.redesigned {
            guard let button = elements.first(where: { $0.accessibilityIdentifier?() == tab.identifier }) else { continue }
            let text = tab.redesignedTitle as NSString
            // The label's own width plus the 11 pt of padding each side.
            tabs.append((button.accessibilityFrame?().width ?? 0, ceil(text.size(withAttributes: [.font: font]).width) + 22))
        }
        let hasMenu = elements.contains(where: Self.isTabMenu)
        #expect(hasMenu != !tabs.isEmpty, "exactly one of the tab bar and the menu shows at \(width)")
        return Reading(segmented: !tabs.isEmpty, tabs: tabs)
    }

    @Test(arguments: [CGFloat(440), 520, 600, 680, 740, 800, 860, 920, 980, 1040, 1100, 1200])
    func tabsFallBackAtTheSameWidthOnEveryTabAndNeverTruncate(width: CGFloat) async throws {
        var styles: [Bool] = []
        for tab in CourseTab.redesigned {
            let reading = try await read(tab, width: width)
            styles.append(reading.segmented)
            for (have, need) in reading.tabs {
                #expect(have >= need - 1, "a tab label is cut at \(width) on \(tab): \(have) of \(need)")
            }
        }
        #expect(Set(styles).count == 1, "the tabs differ between tabs at \(width): \(styles)")
    }

    @Test func narrowHeadsUseTheMenuAndWideOnesUseWholeLabels() async throws {
        #expect(try await read(.plans, width: 600).segmented == false)
        #expect(try await read(.materials, width: 1200).segmented)
    }

    /// Owner, 9 Dec 2026 ("move the course tab switch to the right"): the course name holds the left of the head
    /// alone and the tabs sit on the right, beside Today and ⋯, at the same place on every course tab, so the
    /// tab under the pointer never moves as it is clicked.
    @Test(arguments: [CGFloat(980), 1_200])
    func theTabsSitOnTheRightAtTheSamePlaceOnEveryTab(width: CGFloat) async throws {
        var places: [CGFloat] = []
        for tab in CourseTab.redesigned {
            let size = CGSize(width: width, height: 60)
            let host = NSHostingView(rootView: Probe(tab: tab).frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            for _ in 0..<100 where AccessibilityTree.first(in: host, where: { $0.accessibilityIdentifier?() == CourseTab.plans.identifier }) == nil {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let elements = AccessibilityTree.elements(in: host)
            func frame(_ id: String) throws -> CGRect {
                try #require(elements.first { $0.accessibilityIdentifier?() == id }?.accessibilityFrame?(), "\(id) on \(tab)")
            }
            let first = try frame(CourseTab.plans.identifier)
            let last = try frame(CourseTab.calendar.identifier)
            let more = try frame("course.more")
            let windowX = window.frame.minX
            #expect(try frame("course.title").minX - windowX < 60, "the name left its place on \(tab)")
            // Only Today's room (and its 8 pt gaps) lies between the last tab and ⋯.
            #expect(more.minX - last.maxX < 110, "the tabs end \(more.minX - last.maxX) pt before ⋯ on \(tab)")
            places.append(first.minX - windowX)
        }
        #expect(Set(places).count == 1, "the tabs moved between course tabs at \(width): \(places)")
        #expect((places.first ?? 0) > width / 2, "the tabs start at \(places.first ?? 0) of \(width)")
    }

    /// A menu with nothing in it is no control: a tab without search, in a course the website has no address for.
    @Test(arguments: [CGFloat(180), 220, 1_200])
    func theHeadHasNoEmptyMenu(width: CGFloat) async throws {
        for hasWebsite in [false, true] {
            let head = NewCourseHead(
                title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: .calendar, select: { _ in }, query: .constant(""),
                searchLabel: nil, showsToday: false, today: {}, hasWebsite: hasWebsite, openWebsite: {}, edge: 28, searchInMenu: false
            )
            let host = NSHostingView(rootView: head.frame(width: width, height: 60))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 60), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            let ids = Set(CourseTab.redesigned.map(\.identifier))
            for _ in 0..<100 where AccessibilityTree.first(in: host, where: {
                ids.contains($0.accessibilityIdentifier?() ?? "") || Self.isTabMenu($0)
            }) == nil {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let more = AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.more" }
            #expect((more != nil) == hasWebsite, "at \(width), website \(hasWebsite)")
        }
    }

    /// The tab menu, read by role: macOS 27 drops the menu's "Course tab" label. The ⋯ menu is the head's other one.
    private static func isTabMenu(_ element: AnyObject) -> Bool {
        element.accessibilityRole?() == .menuButton && AccessibilityTree.label(of: element) != "More"
            && element.accessibilityIdentifier?() != "course.more"
    }

    /// Owner-visible bug, 8 Dec 2026: typing the first character in Plans search hides Today, and its room moved to
    /// the other side of the field, so the field jumped about 74 pt while being typed in. Fields never jump.
    @Test(arguments: [CGFloat(740), 1_180])
    func typingInPlansSearchNeverMovesTheField(width: CGFloat) async throws {
        struct Typed: View {
            let showsToday: Bool
            @State private var query = "a"
            var body: some View {
                NewCourseHead(
                    title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: .plans, select: { _ in },
                    query: $query, searchLabel: "Search Plans", showsToday: showsToday, today: {}, hasWebsite: true,
                    openWebsite: {}, edge: 28, searchInMenu: true
                )
            }
        }
        func fieldFrame(showsToday: Bool) async throws -> CGRect {
            let size = CGSize(width: width, height: 60)
            let host = NSHostingView(rootView: Typed(showsToday: showsToday).frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            var field: AnyObject?
            for _ in 0..<100 where field == nil {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                field = AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.search" }
            }
            return try #require(field?.accessibilityFrame?(), "no search field at \(width)")
        }
        // Before typing Today shows; once the query has text it hides.
        let before = try await fieldFrame(showsToday: true)
        let typing = try await fieldFrame(showsToday: false)
        #expect(abs(before.minX - typing.minX) <= 0.5, "the field moved from \(before.minX) to \(typing.minX) at \(width)")
    }

    /// Beside an open reader the course pane can be very narrow; the ⋯ menu, which holds Search Plans and Open on the
    /// website, must stay whole on screen at every width. The course's name shows enough to read, or not at all:
    /// never a stub of a letter or two; and on every tab alike, so it never comes and goes with the tab.
    @Test(arguments: [CGFloat(180), 200, 240, 260, 300, 340, 380])
    func theMoreMenuStaysReachableAndTheNameReadableAtEveryWidth(width: CGFloat) async throws {
        var namesShown: [Bool] = []
        for tab in CourseTab.redesigned {
            struct Narrow: View {
                let tab: CourseTab
                let width: CGFloat
                @State private var query = ""
                var body: some View {
                    NewCourseHead(
                        title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: tab, select: { _ in },
                        query: $query, searchLabel: tab == .plans ? "Search Plans" : tab == .materials ? "Search Resources" : nil,
                        showsToday: tab == .plans, today: {}, hasWebsite: true, openWebsite: {},
                        edge: NewCourseMetrics.edge(for: width), searchInMenu: tab == .plans
                    )
                }
            }
            let size = CGSize(width: width, height: 60)
            let host = NSHostingView(rootView: Narrow(tab: tab, width: width).frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            var more: AnyObject?
            for _ in 0..<100 where more == nil {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                more = AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.more" }
            }
            let frame = window.convertFromScreen(try #require(more?.accessibilityFrame?(), "no ⋯ menu on \(tab) at \(width)"))
            #expect(frame.minX >= 0 && frame.maxX <= width + 0.5, "the ⋯ menu sits at \(frame) on \(tab) at \(width)")
            let name = AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.title" }
            if let name = name?.accessibilityFrame?() {
                #expect(name.width >= NewCourseHead.compactTitleFloor - 0.5, "the name is cut to \(name.width) pt on \(tab) at \(width)")
            }
            namesShown.append(name != nil)
        }
        #expect(Set(namesShown).count == 1, "the name shows on some tabs only at \(width): \(namesShown)")
        #expect(width < 300 || namesShown.first == true, "no name at \(width)")
    }

    /// The course name stays in the head while searching too (owner, 9 Dec 2026: the name "never changes"): in the
    /// narrow head, where it shows at all, an open search field sits beside it rather than in its place.
    @Test(arguments: [CGFloat(300), 340, 380])
    func theNameStaysBesideAnOpenSearchInTheNarrowHead(width: CGFloat) async throws {
        struct Searching: View {
            let width: CGFloat
            @State private var query = "example"
            var body: some View {
                NewCourseHead(
                    title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: .plans, select: { _ in },
                    query: $query, searchLabel: "Search Plans", showsToday: true, today: {}, hasWebsite: true,
                    openWebsite: {}, edge: NewCourseMetrics.edge(for: width), searchInMenu: true
                )
            }
        }
        let size = CGSize(width: width, height: 60)
        let host = NSHostingView(rootView: Searching(width: width).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<100 where AccessibilityTree.first(in: host, where: { $0.accessibilityIdentifier?() == "course.search" }) == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let elements = AccessibilityTree.elements(in: host)
        var frames: [String: CGRect] = [:]
        for element in elements {
            if let id = element.accessibilityIdentifier?(), let frame = element.accessibilityFrame?() {
                frames[id] = window.convertFromScreen(frame)
            }
        }
        let name = try #require(frames["course.title"], "no name at \(width)")
        let field = try #require(frames["course.search"], "no field at \(width)")
        let more = try #require(frames["course.more"], "no ⋯ menu at \(width)")
        // The name's text may end short of its room (a few letters and an ellipsis); its room reaches the field.
        #expect(field.minX - name.minX >= NewCourseHead.compactTitleFloor, "the name has \(field.minX - name.minX) pt at \(width)")
        #expect(name.maxX <= field.minX, "the field overlaps the name at \(width)")
        // The text field inside the search capsule, past its glass icon and clear button.
        #expect(field.width >= NewCourseHead.compactSearchFloor - 50, "the field is squeezed to \(field.width) pt at \(width)")
        #expect(more.maxX <= width + 0.5, "the ⋯ menu sits at \(more) at \(width)")
    }

    /// The Plans search field waits in the ⋯ menu until opened: before that it is not built at all, so tabbing
    /// through the head can never put the caret in an invisible field. A test window is never key, so Tab itself
    /// cannot be driven here; with text typed the field is built, which shows the check sees it.
    @Test(.serializedCourseRenders) func theHiddenPlansSearchFieldIsNoTabStop() async throws {
        struct Searching: View {
            @State var query: String
            var body: some View {
                NewCourseHead(
                    title: "Marine Ecology and Policy", tabs: CourseTab.redesigned, selection: .plans, select: { _ in },
                    query: $query, searchLabel: "Search Plans", showsToday: query.isEmpty, today: {}, hasWebsite: true,
                    openWebsite: {}, edge: 28, searchInMenu: true
                )
            }
        }
        /// How many search fields the head builds, once it is built: waits for its ⋯ menu, which every head has.
        func fieldsBuilt(query: String) async throws -> Int {
            NewCourseRenders.reset()
            let size = CGSize(width: 1_180, height: 60)
            let host = NSHostingView(rootView: Searching(query: query).frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            func built() -> Bool { AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.more" } != nil }
            for _ in 0..<100 where !built() {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(built())
            return NewCourseRenders.counts[.searchField] ?? 0
        }
        #expect(try await fieldsBuilt(query: "example") > 0, "the open field was not seen")
        #expect(try await fieldsBuilt(query: "") == 0, "the search field is built while hidden")
    }
}
