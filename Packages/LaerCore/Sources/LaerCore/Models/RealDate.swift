import Foundation

/// A far-future placeholder year is not a real date. Plans arrive without them (see `Plans.swift`).
public func realDate(_ date: Date?) -> Date? {
    guard let date else { return nil }
    return date >= placeholderFloor ? nil : date
}

/// The site writes "no date" as the start of the year 9000 in some zone. Every zone is within 14 hours
/// of UTC, so the placeholder never falls before this instant, whichever zone it was written in.
private let placeholderFloor = Date(timeIntervalSince1970: 221_845_305_600) // 8999-12-31T00:00:00Z
