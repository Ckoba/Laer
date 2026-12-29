import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// What a hover fills, and which openings of the reader slide. One case at a time: there is one pointer.
@MainActor
@Suite(.serialized) struct HoverAndPaneMotionTests {
    private static let red = Color(red: 1, green: 0, blue: 0)

    /// Whether the middle of `view`, in a white 200 by 80 window, changes with the pointer on `place`.
    private func changes(_ view: some View, pointerAt place: CGPoint) async throws -> Bool {
        let host = NSHostingView(rootView: view.frame(width: 200, height: 80).background(Color.white).environment(\.colorScheme, .light))
        let window = unshownWindow(host, 200, 80)
        defer { window.contentView = nil }
        // SwiftUI starts to follow the pointer a moment after the first layout.
        try #require(await host.layOut(50, until: !host.trackingAreas.isEmpty))
        func middle() throws -> NSColor {
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        let rest = try middle()
        // Entered again each time: SwiftUI also looks for the real pointer, and that one is elsewhere.
        for _ in 0..<10 {
            host.enterPointer(at: place)
            try await Task.sleep(for: .milliseconds(10))
            if try middle() != rest { return true }
        }
        return false
    }

    /// The label is 100 wide in the middle, from 50; its fill begins at 40.
    @Test(arguments: [(70.0, true), (44.0, true), (30.0, false)])
    func aFillPastItsLabelTakesThePointerThereToo(x: Double, isOver: Bool) async throws {
        let button = NewHomeButton(hoverFill: Self.red, chromeInset: -10, action: {}) { Color.clear.frame(width: 100, height: 40) }
        #expect(try await changes(button, pointerAt: CGPoint(x: x, y: 40)) == isOver)
    }

    /// A push button is seen without the pointer, so only a bare one gets a hover fill.
    @Test(arguments: [false, true])
    func onlyASettingsButtonWithoutAFillShowsHover(isFilled: Bool) async throws {
        let button = SettingsButton(fill: isFilled ? Self.red : .clear, action: {}) { Color.clear.frame(width: 100, height: 40) }
        #expect(try await changes(button, pointerAt: CGPoint(x: 100, y: 40)) == !isFilled)
    }

    @Test func onlyAClickSlidesTheReaderInAndOut() async throws {
        try await withTestModel { model in
            let window = unshownWindow(NSView(), 200, 80)
            let file = ViewerItem(id: "file", title: "Week 1.pdf", fileURL: nil)
            let reader = model.reader
            // The file a key asked for arrives after the key, whatever happened since.
            try NSEvent.makeKeyCurrent(in: window)
            _ = reader.beginChoice()
            try NSEvent.makeClickCurrent(in: window)
            reader.item = file
            #expect(reader.paneSlideCount == 0)
            try NSEvent.makeKeyCurrent(in: window)
            reader.close()
            #expect(reader.item == nil && reader.paneSlideCount == 0)
            try NSEvent.makeSpaceReleaseCurrent(in: window)
            _ = reader.beginChoice()
            reader.item = file
            reader.close()
            #expect(reader.paneSlideCount == 0)

            try NSEvent.makeClickCurrent(in: window)
            _ = reader.beginChoice()
            reader.item = file
            #expect(reader.paneSlideCount == 1)
            reader.close()
            #expect(reader.paneSlideCount == 2)
        }
    }

    private func picture(of place: CGRect, in host: NSView) throws -> Data {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: place))
        host.cacheDisplay(in: place, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }

    /// The pinned heading is drawn by a layer of its own over the list, whose view let no animation through: the fill came
    /// at once and never faded.
    @Test(.serializedCourseRenders) func aPinnedTopicsHoverFillLeavesWithThePointer() async throws {
        try await withTestModel(transport: LongCourse.transport(allFuture: true, longNotes: true)) { model in
            await model.courses.refresh()
            let course = try #require(model.courses.all.first { $0.courseId == LongCourse.courseId })
            await model.content.loadPlans(courseId: course.courseId)
            await model.content.loadTopics(courseId: course.courseId)
            model.navigation.openPlans(courseId: course.courseId)
            let size = CGSize(width: 1180, height: 760)
            let host = NSHostingView(rootView: NewCourseView(course: course)
                .environment(model).environment(model.navigation).frame(width: size.width, height: size.height))
            let window = unshownWindow(host, size.width, size.height, .borderless)
            defer { window.contentView = nil }
            try #require(await host.layOut(200, until: NewCourseRenders.positions?.pinned.places.isEmpty == false), "no topic pinned")
            try await quietRenders(in: host)
            let positions = try #require(NewCourseRenders.positions)
            let place = try #require(positions.pinned.places.first)
            let heading = try #require(AccessibilityTree.first(in: host) {
                $0.accessibilityIdentifier?().hasPrefix("course.topic.") == true
                    && abs(size.height - window.convertFromScreen($0.accessibilityFrame?() ?? .zero).maxY - place.top) < 8
            }, "no heading where the topic pins")
            let frame = window.convertFromScreen(try #require(heading.accessibilityFrame?()))
            let row = frame.offsetBy(dx: 0, dy: size.height - frame.minY - frame.maxY)
            let rest = try picture(of: row, in: host)
            host.enterPointer(at: CGPoint(x: frame.midX, y: frame.midY))
            try await host.layOut(2)
            #expect(try picture(of: row, in: host) != rest, "the heading shows no hover")
            host.leavePointer(to: CGPoint(x: frame.maxX + 60, y: frame.midY))
            var left = false
            for _ in 0..<50 where !left {
                try await Task.sleep(for: .milliseconds(20))
                left = try picture(of: row, in: host) == rest
            }
            #expect(left, "the fill stayed after the pointer had left")
        }
    }
}
