import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

/// One plans-route record with times given in UTC, for course 42's plans unless it names another course.
func plan(
    _ id: Int, start: String?, stop: String?, course: Int = 0, title: String? = nil, url: String? = nil,
    topic: (id: Int?, name: String?)? = nil
) -> String {
    FixturePlans.plan(
        id: id, title: title, start: start.map(date), stop: stop.map(date), courseId: course, url: url, topic: topic, in: .gmt)
}

/// Course 42's plans as the plans read returns `records`, keyed by plan ID.
func readPlans(_ records: [String]) async throws -> [Int: PlanPreview] {
    let plans = try await FixturePlans.read(records, courseId: 42, timeZone: .gmt)
    try #require(plans.count == records.count)
    return Dictionary(uniqueKeysWithValues: plans.map { ($0.planId, $0) })
}

/// Course 42's plans as the plans read returns `records`, in route order.
func planList(_ records: [String]) async throws -> [PlanPreview] {
    let plans = try await FixturePlans.read(records, courseId: 42, timeZone: .gmt)
    try #require(plans.count == records.count)
    return plans
}
