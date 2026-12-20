import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// The 52-plan real-shape course (18 topics, 7 undated, uneven notes and files) served as the app reads it.
enum ShapedHostedCourse {
    static let courseId = 44

    static func transport() -> RecordingTransport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: Date())
        let shapes = ShapedPlans.shapes(dated: 45, topics: 18, undated: 7, seed: 1, today: today)
        let plans = shapes.map { shape in
            FixturePlans.plan(
                id: shape.id, title: shape.title, start: shape.start, stop: shape.start?.addingTimeInterval(7_200),
                courseId: courseId, description: shape.note.map { "<p>\($0)</p>" },
                topic: shape.topic.map { (id: $0.id, name: $0.name) },
                resources: shape.files.enumerated().map { (shape.id * 100 + $0.offset, $0.element) }
            )
        }
        let topics = (0..<18).map { #"{"TopicId": \#(700 + $0), "TopicName": "Example topic \#($0 + 1)", "FolderId": \#(7_700 + $0)}"# }
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 44, "Title": "Example course", "Url": "/main.aspx?CourseID=44"}"#, count: 1))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage(plans))
            case "course/{id}/plans/{planId}/v2":
                // Uneven reading lists in about two thirds of the plans, alongside notes and files.
                let id = Int(request.path.split(separator: "/").dropLast().last ?? "") ?? 0
                guard !id.isMultiple(of: 3) else { return .json(#"{"fields":[]}"#) }
                let lines = Array(repeating: "Example author. Example chapter, pages 30–58.", count: id % 13 + 1)
                let reading = lines.joined(separator: #"\n"#)
                return .json(#"{"fields":[{"headingText":"Readings","text":"\#(reading)","isPlainText":true,"type":0}]}"#)
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page(topics.joined(separator: ","), count: topics.count))
            default:
                return nil
            }
        }
    }
}

/// Headless: what opening and scrolling a long course's Plans list costs. Prints the numbers for a before and
/// after comparison; run on demand with `TEST_RUNNER_LAER_PLANS_MEASURE=1`.
@MainActor
@Suite(.serialized, .serializedCourseRenders,
       .enabled(if: ProcessInfo.processInfo.environment["LAER_PLANS_MEASURE"] == "1"))
struct NewCoursePlansOpenCostTests {
    struct Cost: CustomStringConvertible {
        var firstPass: Double = 0
        var landed: Double = 0
        var plans = 0
        var files = 0
        var scroll: Double = 0
        var scrollPlans = 0
        var scrollFiles = 0
        var positions = 0
        var settles = 0
        var description: String {
            String(format: "first pass %.0f ms, landed %.0f ms, %d plan and %d file bodies; scroll 3,000 pt %.0f ms, %d plan and %d file bodies, %d position reports, %d settles",
                   firstPass, landed, plans, files, scroll, scrollPlans, scrollFiles, positions, settles)
        }
    }

    @Test(arguments: ["long", "shaped"]) func measure(course name: String) async throws {
        var runs: [Cost] = []
        for _ in 0..<5 {
            let transport = name == "long" ? LongCourse.transport() : ShapedHostedCourse.transport()
            let id = name == "long" ? LongCourse.courseId : ShapedHostedCourse.courseId
            let model = await AppModel.forTesting(transport: transport)
            runs.append(try await cost(model: model, courseId: id))
            await model.cleanupForTesting()
        }
        for run in runs { print("PLANSCOST \(name): \(run)") }
        let sorted = runs.map(\.landed).sorted()
        print("PLANSCOST \(name) median landed \(sorted[sorted.count / 2]) ms")
    }

    private func cost(model: AppModel, courseId: Int) async throws -> Cost {
        await model.refreshCourses()
        let course = try #require(model.courses.first { $0.courseId == courseId })
        await model.loadPlans(courseId: courseId)
        await model.loadTopics(courseId: courseId)
        model.navigation.openPlans(courseId: courseId)
        let size = CGSize(width: 1180, height: 760)
        NewCourseRenders.reset()
        var cost = Cost()
        let start = ContinuousClock.now
        let host = NSHostingView(rootView: NewCourseView(course: course, initialDescriptionsExpanded: true)
            .environment(model).environment(model.navigation)
            .transaction { $0.disablesAnimations = true }
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        cost.firstPass = Self.ms(ContinuousClock.now - start)
        let layout = NewCoursePlansLayout.make(
            plans: model.plans[courseId] ?? [], topics: model.topics[courseId] ?? [], now: Date(), timeZone: model.profileTimeZone ?? .current
        )
        if courseId == ShapedHostedCourse.courseId {
            try #require(layout.entriesInOrder.filter { $0.plan.columns?.isEmpty == false }.count > 30)
        }
        let landing = try #require(layout.landingPlanID)
        // Landed: the landing plan has stood still for three passes after the list landed.
        var last: CGFloat?
        var still = 0
        for _ in 0..<2_000 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            try await Task.sleep(for: .microseconds(200))
            let top = NewCourseRenders.positions?.top(of: landing)
            if let top, top == last, NewCourseRenders.positions?.hasLanded == true, top < size.height { still += 1 } else { still = 0 }
            last = top
            if still == 3 { break }
        }
        cost.landed = Self.ms(ContinuousClock.now - start)
        cost.plans = NewCourseRenders.counts[.plan, default: 0]
        cost.files = NewCourseRenders.counts[.file, default: 0]

        let scroll = try #require(NewCourseRenders.positions?.scrollView)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let from = scroll.contentView.bounds.minY
        let bottom = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        let direction: CGFloat = from + 3_000 <= bottom ? 1 : -1
        NewCourseRenders.reset()
        let scrollStart = ContinuousClock.now
        for step in 1...150 {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: max(from + direction * CGFloat(step) * 20, 0)))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        host.layoutSubtreeIfNeeded()
        cost.scroll = Self.ms(ContinuousClock.now - scrollStart)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        cost.scrollPlans = NewCourseRenders.counts[.plan, default: 0]
        cost.scrollFiles = NewCourseRenders.counts[.file, default: 0]
        cost.positions = NewCourseRenders.counts[.planPosition, default: 0]
        cost.settles = NewCourseRenders.counts[.settle, default: 0]
        return cost
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }
}
