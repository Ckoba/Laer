import Foundation
import LaerCore

func date(_ text: String) -> Date { APIDate.parse(text, zonelessIn: .current)! }

var utc: Calendar {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

func scheduleCalendar(_ timeZone: String, firstWeekday: Int) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone)!
    calendar.firstWeekday = firstWeekday
    return calendar
}
