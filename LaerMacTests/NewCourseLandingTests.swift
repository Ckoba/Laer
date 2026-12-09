import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// Headless: the redesigned Plans list opens scrolled to the plan before the next one, not at the top.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCourseLandingTests {
    @Test func plansOpenScrolledToThePlanBeforeTheNextOne() async throws {
        let model = await AppModel.forTesting(transport: NewCourseSnapshotFixtures.transport())
        do {
            await model.refreshCourses()
            let course = try #require(model.courses.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            await model.loadPlans(courseId: course.courseId)
            await model.loadTopics(courseId: course.courseId)
            model.navigation.selectCourseTab(.plans, courseId: course.courseId)
            let host = NSHostingView(rootView: NewCourseView(course: course)
                .environment(model).environment(model.navigation)
                .frame(width: 1180, height: 760))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            var scroll: NSScrollView?
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                scroll = Self.scrollView(in: host)
                if let scroll, scroll.contentView.bounds.minY > 400 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let offset = try #require(scroll).contentView.bounds.minY
            // Eight earlier plans sit above the landing point: well below the top, well short of the end.
            #expect(offset > 400, "landed at \(offset)")
            #expect(!window.isVisible)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView.map({ $0.frame.height > 1_000 }) == true { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
