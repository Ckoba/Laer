import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// A student's launch at realistic size: 20 courses, 3 starred with 50, 36 and 16 plans.
@Suite(.serialized)
@MainActor
struct LaunchNetworkLoadTests {
    nonisolated static let planCounts = [101: 50, 102: 36, 103: 16]

    nonisolated static func site(
        delay: Duration, hold: @escaping @Sendable (ReadRequest) -> Bool = { _ in false }
    ) -> NetworkLoadTransport {
        let courses = (101...120).map { #"{"CourseId":\#($0),"Title":"Course \#($0)","Url":"/Course/\#($0)"}"# }
        let empty = FixtureResponses.page("", count: 0)
        let base = specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(courses.joined(separator: ","), count: courses.count))
            case "course/{id}/plans/all/v1":
                let courseId = planCounts.keys.first { request.path.contains("/course/\($0)/") }
                let plans = (0..<(courseId.flatMap { planCounts[$0] } ?? 0)).map { index in
                    FixturePlans.plan(id: (courseId ?? 0) * 1000 + index, title: "Plan \(index)", start: nil, stop: nil,
                                      courseId: courseId ?? 0)
                }
                return .json(FixtureResponses.plansPage(plans))
            case "course/{id}/plans/{planId}/v2":
                return .json(#"{"fields":[]}"#)
            case "courses/{id}/resources/v1":
                return .json(#"{"Resources":{"EntityArray":[],"Total":0,"CurrentPageIndex":0,"PageSize":100}}"#)
            case "courses/{id}/topics/v1", "courses/{id}/stream/v1", "tasks/v1":
                return .json(empty)
            default:
                return nil
            }
        }
        return NetworkLoadTransport(base: base, delay: delay, hold: hold)
    }

    /// Home's plans, the launch prefetch and the refresh all go at once; the site never sees more than the
    /// shared limit in flight, so a launch can't draw the throttling that pauses every refresh.
    @Test func launchNeverExceedsTheSharedRequestLimit() async throws {
        let delay = Duration.milliseconds(Int(ProcessInfo.processInfo.environment["LAER_LAUNCH_DELAY_MS"] ?? "") ?? 20)
        let network = Self.site(delay: delay)
        try await withTestModel(transport: network) { model in
            await model.refreshCourses()
            model.starredIds = Set(Self.planCounts.keys)
            model.navigation.show(.course(101))
            let clock = ContinuousClock()
            let start = clock.now
            async let plans: Duration = {
                await model.loadActivePlans()
                return clock.now - start
            }()
            async let prefetch: Void = model.prefetchActiveCourses()
            async let refresh: Void = model.refreshIfStale()
            let plansReady = await plans
            _ = await (prefetch, refresh)
            let total = clock.now - start

            for (id, count) in Self.planCounts { #expect(model.plans[id]?.count == count) }
            #expect(network.peakInFlight <= RequestLimitTransport.defaultLimit)
            #expect(network.backgroundPeak <= RequestLimitTransport.defaultLimit / 2)
            print("launch-load delay=\(delay) plansReady=\(plansReady) total=\(total) peak=\(network.peakInFlight) reads=\(network.routes.count)")
        }
    }

    /// Fetching ahead reads several starred courses at once, as background work that waits behind
    /// anything the person opens.
    @Test func prefetchReadsSeveralCoursesAtOnceInTheBackground() async throws {
        let network = Self.site(delay: .zero) { $0.routeTemplate == "courses/{id}/topics/v1" }
        try await withTestModel(transport: network) { model in
            await model.refreshCourses()
            model.starredIds = Set(Self.planCounts.keys)
            let prefetch = Task { await model.prefetchActiveCourses() }
            await network.waitUntilHeld(Self.planCounts.count)
            #expect(network.heldCount == Self.planCounts.count)
            #expect(network.heldBackground == network.heldCount)
            network.releaseHeld()
            await prefetch.value
        }
    }
}
