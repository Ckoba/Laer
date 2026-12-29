import AppKit
import SwiftUI
import Testing
@testable import Laer

/// A topic's heading in a narrow column: it steps down only as far as its whole name needs, wider columns keep the full
/// size, and a smaller title keeps the header's height.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlanTypeTests {
    private func size(_ title: String, room: CGFloat) -> CGFloat { NewCoursePlanType.size(title: title, tracking: 0, room: room) }

    @Test func aTopicTakesTheLargestStepAtWhichItsWholeNameFits() {
        let title = "Photosynthesis and productivity"
        let full = NewCoursePlanType.need(title, size: NewCourseMetrics.topicSize, tracking: 0)
        #expect(size(title, room: 660) == NewCourseMetrics.topicSize)
        #expect(size(title, room: full + 2) == NewCourseMetrics.topicSize)
        #expect(size(title, room: full) < NewCourseMetrics.topicSize)
        #expect(size(title, room: 20) == NewCoursePlanType.steps.last)
        var previous = CGFloat.infinity
        for room in stride(from: 330.0, through: 90, by: -10) {
            #expect(size(title, room: room) <= previous, "a narrower column never takes a larger size")
            previous = size(title, room: room)
        }
    }

    @Test func aSmallerTopicTitleKeepsTheHeadersHeight() async throws {
        let tokens = NewUITokens(scheme: .dark)
        var heights: [CGFloat: CGFloat] = [:]
        for textWidth in [CGFloat?.none, 420, 150, 100] {
            let host = NSHostingView(rootView: NewCourseTopicHeading(
                tokens: tokens, title: "Photosynthesis and productivity", range: "Nov 19 – Dec 3", past: false,
                fold: (isOpen: true, foldKey: "t1"), toggle: { _ in }, textWidth: textWidth
            ).frame(width: (textWidth ?? 600) + 60, alignment: .leading))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 200), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            heights[textWidth ?? 0] = host.fittingSize.height
        }
        let full = try #require(heights[0])
        for (width, height) in heights { #expect(height == full, "\(width): \(height) is not \(full)") }
    }
}
