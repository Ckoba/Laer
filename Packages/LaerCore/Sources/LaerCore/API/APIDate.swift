import Foundation

/// Parses the instants the API returns, with or without fractional seconds or a zone.
/// `parse` is public so the debug shape report can tell dates it accepts from ones it would reject.
public enum APIDate {
    /// How a route's times become instants. Every read route names its rule where it reads, so the
    /// routes that still read in this Mac's zone are visible.
    enum Rule: Sendable {
        /// `Z` and offsets are instants; a time without a zone is wall clock in this Mac's zone.
        /// AGENTS.md forbids assuming the Mac's zone. These routes keep it until saved data shows
        /// whether they ever send zoneless times.
        case macZone
        /// `Z` and offsets are instants; a time without a zone is wall clock in the profile's zone.
        case profileZone(TimeZone?)
        /// Wall clock in the profile's zone, labelled `+00:00` or with no zone (`parseWallClock`).
        case profileWallClock(TimeZone)

        var decoding: JSONDecoder.DateDecodingStrategy {
            switch self {
            case .macZone: APIDate.decoding(zonelessIn: .current)
            case .profileZone(let zone): APIDate.decoding(zonelessIn: zone)
            case .profileWallClock(let zone): APIDate.wallClockDecoding(in: zone)
            }
        }
    }

    /// `Z` and offsets are instants; a time without a zone is read as wall clock in `zonelessIn`.
    public static func parse(_ string: String, zonelessIn timeZone: TimeZone) -> Date? {
        parseInstant(string) ?? parseLocalWallClock(string, timeZone: timeZone)
    }

    private static func parseInstant(_ string: String) -> Date? {
        (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle()))
    }

    /// Wall-clock time in `timeZone`, for strings without a zone.
    static func parseLocalWallClock(_ string: String, timeZone: TimeZone) -> Date? {
        let base: String
        let nanoseconds: Int
        if let dot = string.firstIndex(of: ".") {
            base = String(string[..<dot])
            let frac = String(string[string.index(after: dot)...])
            guard !frac.isEmpty, frac.allSatisfy(\.isNumber) else { return nil }
            let padded = String(frac.prefix(9)).padding(toLength: 9, withPad: "0", startingAt: 0)
            guard let ns = Int(padded) else { return nil }
            nanoseconds = ns
        } else {
            base = string
            nanoseconds = 0
        }
        let parts = base.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let dateParts = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        let timeParts = parts[1].split(separator: ":", omittingEmptySubsequences: false)
        guard dateParts.count == 3, timeParts.count == 3,
              let year = Int(dateParts[0]), let month = Int(dateParts[1]), let day = Int(dateParts[2]),
              let hour = Int(timeParts[0]), let minute = Int(timeParts[1]), let second = Int(timeParts[2]) else {
            return nil
        }
        // Reject impossible dates (Feb 30, 25:00) on a calendar without daylight saving, so a real time that
        // falls in a spring-forward gap in `timeZone` is still accepted; `date(from:)` then moves it forward.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let fields = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second, nanosecond: nanoseconds
        )
        guard fields.isValidDate(in: utc) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: fields)
    }

    static func decoding(zonelessIn timeZone: TimeZone?) -> JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = parseInstant(string) ?? timeZone.flatMap({ parseLocalWallClock(string, timeZone: $0) }) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized date format")
            }
            return date
        }
    }
}
