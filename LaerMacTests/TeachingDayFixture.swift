import Foundation
import LaerCore
import LaerFixtures
@testable import Laer

/// The fixture app plus a synthetic teaching day on every weekday around now: a 08:00 class and a
/// 16:00–18:00 lecture, so the schedule's day runs from 08:00 through the end of the last lecture.
struct TeachingDayTransport: ReadTransport {
    /// Weekends teach too, so Home has a next lecture at any hour: from Friday evening until Home moves on to
    /// next week, at Saturday noon, a weekday-only week has none left.
    var weekends = false
    var now = Date()

    static func events(around now: Date, calendar: Calendar = .current, weekends: Bool = false) -> String {
        let today = calendar.startOfDay(for: now)
        var rows: [String] = []
        for offset in -21...21 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  weekends || !calendar.isDateInWeekend(day) else { continue }
            func row(_ id: Int, _ title: String, _ from: Int, _ to: Int) -> String {
                let start = calendar.date(byAdding: .hour, value: from, to: day)!
                let end = calendar.date(byAdding: .hour, value: to, to: day)!
                return #"{"EventId":\#(id),"EventTitle":"\#(title)","FromDate":"\#(start.ISO8601Format())","ToDate":"\#(end.ISO8601Format())","CourseId":21,"LocationTitle":"204"}"#
            }
            rows.append(row(10_000 + (offset + 21) * 10, "Morning class", 8, 10))
            rows.append(row(10_001 + (offset + 21) * 10, "Afternoon lecture", 16, 18))
        }
        return FixtureResponses.page(rows.joined(separator: ","), count: rows.count)
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        guard request.routeTemplate == "calendar/events/v1" else { return try await FixtureTransport().send(request) }
        return ReadResponse(status: 200, contentType: "application/json", body: Data(Self.events(around: now, weekends: weekends).utf8))
    }
}
