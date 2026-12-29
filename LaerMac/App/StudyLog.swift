import Foundation
import LaerCore

/// What this student opened, where they stopped reading and when their exams are. Home in the exams works out
/// from it what they most likely want next. It stays on this Mac, in the account's own folder.
struct StudyLog: Codable, Equatable {
    struct Position: Codable, Hashable {
        /// Zero-based.
        var page: Int
        var pageCount: Int
        var at: Date

        var isPossible: Bool { page >= 0 && page < pageCount }
    }

    /// A Gregorian day with no time zone, so an exam stays on its date wherever the Mac is and however it counts years.
    struct Day: Codable, Hashable {
        var year: Int
        var month: Int
        var day: Int

        init(_ date: Date, calendar: Calendar) {
            let parts = Self.gregorian(in: calendar).dateComponents([.year, .month, .day], from: date)
            (year, month, day) = (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }

        func date(in calendar: Calendar) -> Date? {
            Self.gregorian(in: calendar).date(from: DateComponents(year: year, month: month, day: day))
        }

        private static func gregorian(in calendar: Calendar) -> Calendar {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            return gregorian
        }
    }

    /// Oldest first.
    var opens: [RecentFile] = []
    /// By resource ID.
    var positions: [String: Position] = [:]
    /// Set by the student, by course ID.
    var examDays: [Int: Day] = [:]

    init() {}

    /// A part an earlier version did not write is empty; a damaged one throws, so the file is kept aside.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        opens = try saved.decodeIfPresent([RecentFile].self, forKey: .opens) ?? []
        positions = try saved.decodeIfPresent([String: Position].self, forKey: .positions) ?? [:]
        examDays = try saved.decodeIfPresent([Int: Day].self, forKey: .examDays) ?? [:]
        positions = positions.filter(\.value.isPossible)
    }

    /// What can still be read of a damaged log, entry by entry: the exam dates were set by hand.
    static func salvaged(from data: Data) -> StudyLog {
        struct Entry<Value: Decodable>: Decodable {
            var value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }
        struct Damaged: Decodable {
            var opens: [Entry<RecentFile>]?
            var positions: [String: Entry<Position>]?
            var examDays: [String: Entry<Day>]?
            enum CodingKeys: String, CodingKey { case opens, positions, examDays }
            init(from decoder: Decoder) throws {
                let saved = try decoder.container(keyedBy: CodingKeys.self)
                opens = try? saved.decode([Entry<RecentFile>].self, forKey: .opens)
                positions = try? saved.decode([String: Entry<Position>].self, forKey: .positions)
                examDays = try? saved.decode([String: Entry<Day>].self, forKey: .examDays)
            }
        }
        var log = StudyLog()
        guard let damaged = try? JSONDecoder().decode(Damaged.self, from: data) else { return log }
        log.opens = (damaged.opens ?? []).compactMap(\.value)
        log.positions = (damaged.positions ?? [:]).compactMapValues(\.value).filter(\.value.isPossible)
        for (key, entry) in damaged.examDays ?? [:] {
            if let course = Int(key), let day = entry.value { log.examDays[course] = day }
        }
        return log
    }

    static let openLimit = 200
    private static let sitting: TimeInterval = 6 * 3600
    static let positionLimit = 200

    mutating func opened(_ resource: Resource, at date: Date) {
        // Coming back to the file already in front is the same sitting, unless hours have gone by.
        if let last = opens.last, last.id == resource.id, date.timeIntervalSince(last.openedAt) < Self.sitting { opens.removeLast() }
        opens.append(RecentFile(resource: resource, openedAt: date))
        if opens.count > Self.openLimit { opens.removeFirst(opens.count - Self.openLimit) }
    }

    mutating func read(_ id: String, page: Int, of pageCount: Int, at date: Date) {
        positions[id] = Position(page: page, pageCount: pageCount, at: date)
        if positions.count > Self.positionLimit, let oldest = positions.min(by: { $0.value.at < $1.value.at })?.key {
            positions[oldest] = nil
        }
    }
}
