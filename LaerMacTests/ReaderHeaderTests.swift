import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct ReaderHeaderTests {
    @Test func openingReaderKeepsPlanTitleClearOfMetadataAndTabs() async throws {
        let plans = FixtureResponses.plansPage([
            FixturePlans.plan(
                id: 1, title: "Field research methods and observations from the spring survey",
                start: nil, stop: nil, topic: (1, "Field research")
            )
        ])
        let transport = RecordingTransport(fallback: FixtureTransport()) { request in
            request.routeTemplate == "course/{id}/plans/all/v1" ? .json(plans) : nil
        }
        let model = await AppModel.forTesting(transport: transport)
        do {
            try await checkHeader(model: model)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    private func checkHeader(model: AppModel) async throws {
        let course = Course(courseId: 11, title: "Field methods", url: "/Course/11")
        await model.loadPlans(courseId: course.courseId)
        let plan = try #require(model.plans[course.courseId]?.first)
        model.navigation.open(plan, courseId: course.courseId)

        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let host = NSHostingView(rootView:
            ReaderOpening(course: course)
                .environment(model)
                .environment(model.navigation)
                .environment(\.colorScheme, .light)
                .background(Color.stage)
                .frame(width: bounds.width, height: bounds.height)
        )
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.contentView = nil }

        func headerPixels() throws -> Data {
            host.layoutSubtreeIfNeeded()
            // The leading strip contains the title and metadata, plus the first tab at its
            // pre-wrap position. It stays clear of the trailing action and sliding reader.
            let header = CGRect(x: 24, y: 0, width: 96, height: 120)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: header))
            host.cacheDisplay(in: header, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let wide = try headerPixels()
        model.viewerItem = ViewerItem(id: "example", title: "Example.pdf", fileURL: nil)
        var openingFrames: [Data] = []
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(16))
            openingFrames.append(try headerPixels())
        }
        try await Task.sleep(for: .seconds(1))
        let split = try headerPixels()

        try #require(wide != split, "The fixture must exercise the header reflow")
        #expect(openingFrames.contains(split), "The header should finish reflowing while the reader is still opening")
        #expect(openingFrames.allSatisfy { $0 == wide || $0 == split },
                "The title, metadata, and tabs should reflow together")
        #expect(!window.isVisible)
    }
}

private struct ReaderOpening: View {
    @Environment(AppModel.self) private var model
    let course: Course

    var body: some View {
        let layout = ReaderSweepLayout(
            windowWidth: 1000, sidebarWidth: 0,
            preferredReaderWidth: model.viewerWidth, progress: 0
        )
        ViewerSplit(sweep: layout, dragStartWidth: .constant(nil), onToggleFull: {}) {
            CourseDetailView(course: course)
        }
            // Slow the same transition so offscreen renders can sample the overlap.
            .animation(Motion.base.speed(0.25), value: model.viewerItem == nil)
    }
}
