import Foundation

extension Date.FormatStyle {
    /// Names the year of `date` only outside this one, as every date and month title in the new interface does.
    func namingYear(of date: Date, now: Date, calendar: Calendar) -> Date.FormatStyle {
        calendar.isDate(date, equalTo: now, toGranularity: .year) ? self : year()
    }
}
