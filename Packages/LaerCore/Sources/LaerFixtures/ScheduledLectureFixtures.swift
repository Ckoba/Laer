#if DEBUG
import Foundation
import LaerCore

/// Two lectures of the same course on different days of the app's default schedule week, with enough plans between them
/// that a window shows only one of the two.
enum ScheduledLectureFixtures {
    private static let lectures = {
        let calendar = Calendar.current
        let week = WeekSchedule.defaultWeek(calendar: calendar)
        let firstWeekday = calendar.component(.weekday, from: week)
        return [(2, "Monday", 71, 611), (5, "Thursday", 72, 612)].map { weekday, name, eventId, planId in
            let offset = (weekday - firstWeekday + 7) % 7
            let day = calendar.date(byAdding: .day, value: offset, to: week)!
            func at(_ hour: Int, _ minute: Int = 0) -> Date {
                calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
            }
            let event = #"""
            {"EventId": \#(eventId), "EventTitle": "\#(name) lecture", "CourseId": 11, "EventType": "Course",
             "LocationFriendlyName": "Room \#(eventId)", "FromDate": "\#(at(12).ISO8601Format())", "ToDate": "\#(at(14).ISO8601Format())"}
            """#
            var plans = [
                FixturePlans.plan(id: planId, title: "\(name) plan", start: at(11, 45), stop: at(14)),
                FixturePlans.plan(id: planId + 100, title: "\(name) overview", start: at(0), stop: at(23, 59)),
            ]
            if name == "Monday" {
                let next = calendar.date(byAdding: .day, value: 1, to: day)!
                plans += (1...14).map { number in
                    let start = calendar.date(bySettingHour: 7 + number, minute: 0, second: 0, of: next)!
                    return FixturePlans.plan(id: 800 + number, title: "Seminar \(number)", start: start, stop: start.addingTimeInterval(1800))
                }
            }
            return (event: event, plans: plans)
        }
    }()

    static func body(for request: ReadRequest) -> String? {
        switch request.routeTemplate {
        case "calendar/events/v1":
            return FixtureResponses.page(lectures.map(\.event).joined(separator: ","), count: lectures.count)
        case "course/{id}/plans/all/v1":
            return FixtureResponses.plansPage(request.path.contains("/11/") ? lectures.flatMap(\.plans) : [])
        default:
            return nil
        }
    }
}

#endif
