import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

/// How each read route turns the times it sends into instants, pinned per route with synthetic
/// bodies. Expectations follow the process zone, so run the suite under several `TZ` values:
/// `for tz in UTC America/Los_Angeles Europe/Oslo Pacific/Chatham; do TZ=$tz swift test --filter RouteDateRuleTests; done`
@Suite struct RouteDateRuleTests {
    /// The profile's zone: no daylight saving and a quarter-hour offset, which few Macs share. A Mac that does gets another.
    static let profileZone: TimeZone = {
        let nepal = TimeZone(identifier: "Asia/Kathmandu")!
        return TimeZone.current.secondsFromGMT() == nepal.secondsFromGMT() ? TimeZone(identifier: "Australia/Eucla")! : nepal
    }()

    // MARK: How a route is given the profile zone

    static func client(_ transport: any ReadTransport) -> ItslearningClient {
        ItslearningClient(transport: transport, profileTimeZone: profileZone)
    }

    static func plans(_ client: ItslearningClient) async throws -> [PlanPreview] {
        try await client.plans(courseId: 11).items
    }

    static func savedPlans(_ client: ItslearningClient) async throws -> [PlanPreview] {
        try await SnapshotCollection.plans(courseId: 11).read(client).items
    }

    // MARK: Rules

    enum Rule {
        /// Offsets and `Z` are instants; a time without a zone is wall clock in this Mac's zone.
        case zonelessInMacZone
        /// Offsets and `Z` are instants; a time without a zone is wall clock in the profile's zone.
        case zonelessInProfileZone
        /// Offsets other than `+00:00` and `Z` are instants; `+00:00` and no zone are wall clock in the profile's zone.
        case profileWallClock
    }

    enum Form: String, CaseIterable {
        case zoneless = ""
        case zonelessFraction = ".250"
        case z = "Z"
        case zFraction = ".250Z"
        case utcOffset = "+00:00"
        case positiveOffset = "+02:00"
        case negativeOffset = "-05:30"

        var fraction: TimeInterval { rawValue.hasPrefix(".") ? 0.25 : 0 }
    }

    /// Winter and summer, so a zone's daylight saving shows.
    static let wallClocks = ["2030-01-15T14:30:00", "2030-07-15T14:30:00"]

    static func wallClock(_ text: String, in zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = text.split(whereSeparator: { "-T:".contains($0) }).map { Int($0)! }
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5]))!
    }

    static func expected(_ text: String, _ form: Form, _ rule: Rule) -> Date {
        let utc = TimeZone(identifier: "UTC")!
        let zoneless: TimeZone = rule == .zonelessInMacZone ? .current : profileZone
        let date: Date = switch form {
        case .zoneless, .zonelessFraction: wallClock(text, in: zoneless)
        case .z, .zFraction: wallClock(text, in: utc)
        case .utcOffset: rule == .profileWallClock ? wallClock(text, in: profileZone) : wallClock(text, in: utc)
        case .positiveOffset: wallClock(text, in: utc).addingTimeInterval(-2 * 3600)
        case .negativeOffset: wallClock(text, in: utc).addingTimeInterval(5.5 * 3600)
        }
        return date.addingTimeInterval(form.fraction)
    }

    // MARK: Routes

    struct Route: CustomTestStringConvertible, Sendable {
        let template: String
        let rule: Rule
        /// The route's body, with `@D` where each time goes.
        let body: String
        let read: @Sendable (ItslearningClient) async throws -> [Date?]

        var testDescription: String { template }
    }

    static let routes: [Route] = [
        Route(template: "courses/v4", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"CourseId":1,"Title":"Course","LastUpdatedUtc":@D}],"Total":1}"#) {
            try await $0.allCourses().items.map(\.lastUpdated)
        },
        Route(template: "courses/{id}/stream/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"NotificationId":1,"PublishedDate":@D}],"Total":1}"#) {
            try await $0.updates(courseId: 11).map(\.published)
        },
        Route(template: "tasks/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"TaskId":1,"Title":"Task","Deadline":@D}],"Total":1}"#) {
            try await $0.tasks().items.map(\.deadline)
        },
        Route(template: "course/{id}/plans/all/v1", rule: .profileWallClock,
              body: #"{"entityArray":[{"id":1,"start":@D,"stop":@D}],"total":1,"currentPageIndex":0}"#) {
            try await plans($0).flatMap { [$0.start, $0.stop] }
        },
        Route(template: "course/{id}/plans/all/v1", rule: .profileWallClock,
              body: #"{"entityArray":[{"id":1,"start":@D,"stop":@D}],"total":1,"currentPageIndex":0}"#) {
            try await savedPlans($0).flatMap { [$0.start, $0.stop] }
        },
        Route(template: "calendar/events/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"EventId":1,"FromDate":@D,"ToDate":@D}],"Total":1}"#) {
            try await $0.calendarEvents(from: .distantPast).items.flatMap { [$0.fromDate, $0.toDate] }
        },
        Route(template: "courses/{id}/calendarevents/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"EventId":1,"FromDate":@D,"ToDate":@D}],"Total":1}"#) {
            try await $0.courseCalendarEvents(courseId: 11, from: .distantPast, to: .distantFuture).items
                .flatMap { [$0.fromDate, $0.toDate] }
        },
        Route(template: "assignments/{id}/v1", rule: .zonelessInProfileZone,
              body: #"{"ElementId":1,"Deadline":@D,"ActiveFrom":@D,"ActiveTo":@D,"Files":[{"FileId":2,"LastModified":@D}]}"#) {
            let assignment = try await $0.assignment(elementId: 1)
            return [assignment.deadline, assignment.activeFrom, assignment.activeTo] + (assignment.files ?? []).map(\.lastModified)
        },
        Route(template: "assignments/{id}/answers/persons/{id}/v1", rule: .zonelessInMacZone,
              body: #"{"AnswerId":1,"Submitted":@D,"Files":[{"FileId":2,"LastModified":@D}]}"#) {
            let answer = try await $0.assignmentAnswer(elementId: 1, personId: 2)
            return [answer.submitted] + (answer.files ?? []).map(\.lastModified)
        },
        Route(template: "courses/{id}/participants/v3", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"PersonId":1,"LastVisited":@D}],"Total":1}"#) {
            try await $0.participants(courseId: 11).items.map(\.lastVisited)
        },
        Route(template: "instantmessages/messagethreads/v4", rule: .zonelessInMacZone,
              body: #"{"Threads":{"EntityArray":[{"InstantMessageThreadId":1,"Created":@D,"LastMessage":{"MessageId":2,"Created":@D},"Messages":{"EntityArray":[{"MessageId":3,"Created":@D}]}}],"Total":1},"HasMore":false}"#) {
            try await $0.messageThreads().threads.flatMap {
                [$0.created, $0.lastMessage?.created] + ($0.recentMessages?.items ?? []).map(\.created)
            }
        },
        Route(template: "instantmessages/messagethreads/{id}/messages/v3", rule: .zonelessInMacZone,
              body: #"{"Messages":{"EntityArray":[{"MessageId":3,"Created":@D}]},"HasMore":false}"#) {
            try await $0.messages(threadId: 1).messages.map(\.created)
        },
        Route(template: "notifications/v2", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"NotificationId":1,"PublishedDate":@D}],"Total":1}"#) {
            try await $0.notifications().map(\.published)
        },
        Route(template: "courses/{id}/bulletins/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"LightBulletinId":1,"ActiveFromDate":@D,"ActiveToDate":@D,"PublishedDate":@D}],"Total":1}"#) {
            try await $0.bulletins(courseId: 11).items.flatMap { [$0.activeFrom, $0.activeTo, $0.published] }
        },
        Route(template: "lightbulletins/{id}/comments/v1", rule: .zonelessInMacZone,
              body: #"{"EntityArray":[{"Id":1,"CreatedDateTime":@D}],"Total":1}"#) {
            try await $0.bulletinComments(bulletinId: 1).items.map(\.created)
        },
        Route(template: "course/{id}/assessmentrecord/assessmentrecordelements/v1", rule: .zonelessInMacZone,
              body: #"{"AssessmentRecordItems":[{"GradeBookItemId":1,"Deadline":@D}],"FinalAssessmentRecordItems":[{"GradeBookItemId":2,"Deadline":@D}]}"#) {
            let record = try await $0.assessmentRecord(courseId: 11)
            return ((record.items ?? []) + (record.finalItems ?? [])).map(\.deadline)
        },
    ]

    @Test(arguments: routes)
    func routeReadsEachTimeFormItsWay(_ route: Route) async throws {
        for text in Self.wallClocks {
            for form in Form.allCases {
                let body = route.body.replacingOccurrences(of: "@D", with: "\"\(text)\(form.rawValue)\"")
                let client = Self.client(RecordingTransport(routes: [route.template: body]))
                let dates = try await route.read(client)
                try #require(!dates.isEmpty, "\(route.template) read no times")
                let want = Self.expected(text, form, route.rule)
                for date in dates {
                    #expect(date == want, "\(route.template) \(text)\(form.rawValue)")
                }
            }
        }
    }

    /// The pins above only tell the rules apart when this Mac's zone is not the profile's.
    @Test func macZoneDiffersFromProfileZone() {
        for text in Self.wallClocks {
            #expect(Self.wallClock(text, in: .current) != Self.wallClock(text, in: Self.profileZone))
        }
    }
}
