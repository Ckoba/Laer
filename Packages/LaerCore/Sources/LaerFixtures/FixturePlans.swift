#if DEBUG
import Foundation
import LaerCore

/// One record of the plans route, written the route's way: camelCase keys, times as the
/// profile's wall clock labelled `+00:00`, and course ID 0 unless a test names another.
public enum FixturePlans {
    public static func plan(
        id: Int, title: String? = nil, start: Date?, stop: Date?, courseId: Int = 0, url: String? = nil,
        description: String? = nil, topic: (id: Int?, name: String?)? = nil, resources: [(id: Int, title: String)] = [],
        in zone: TimeZone = FixtureResponses.profileTimeZone
    ) -> String {
        var record: [String: Any] = ["id": id, "courseId": courseId]
        // An undated plan leaves the keys out, so decoding must cope with missing dates, not only nulls.
        if let start { record["start"] = FixtureResponses.planDate(start, in: zone) }
        if let stop { record["stop"] = FixtureResponses.planDate(stop, in: zone) }
        if let title { record["title"] = title }
        if let url { record["url"] = url }
        if let description { record["displayDescription"] = description }
        if let topic {
            var fields: [String: Any] = [:]
            if let id = topic.id { fields["id"] = id }
            if let name = topic.name { fields["name"] = name }
            record["topic"] = fields
        }
        if !resources.isEmpty {
            record["elements"] = resources.map { ["id": $0.id, "title": $0.title, "isResource": true] as [String: Any] }
        }
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// The plans read of `records` for one course, through the route as Laer reads it.
    package static func read(_ records: [String], courseId: Int, timeZone: TimeZone) async throws -> [PlanPreview] {
        let transport = RecordingTransport(routes: ["course/{id}/plans/all/v1": FixtureResponses.plansPage(records)])
        return try await ItslearningClient(transport: transport, profileTimeZone: timeZone).plans(courseId: courseId).items
    }
}

#endif
