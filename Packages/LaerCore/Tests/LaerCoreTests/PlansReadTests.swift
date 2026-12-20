import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

/// The course plans route as Laer reads and saves it, against the synthetic route bodies, which
/// carry the route's quirks: the profile's wall clock labelled `+00:00`, course ID 0 and a
/// far-future placeholder date.
@Suite struct PlansReadTests {
    private static func client(stress: Bool = false) -> ItslearningClient {
        ItslearningClient(transport: FixtureWorld(FixtureResponses(stress: stress)))
    }

    private static func profileZone(_ client: ItslearningClient) async throws -> TimeZone {
        try #require(try await client.person().timeZone)
    }

    /// The client once the profile, and so its zone, is known.
    private static func signedIn(_ client: ItslearningClient) async throws -> ItslearningClient {
        ItslearningClient(transport: client.transport, profileTimeZone: try await profileZone(client))
    }

    /// The fixture lecture as the calendar route sends it, in true UTC.
    private static func lecture(_ client: ItslearningClient) async throws -> CalendarEvent {
        try #require(try await client.calendarEvents(from: .distantPast).items.first { $0.eventId == 41 })
    }

    /// The route's records as they were saved before the plans read owned its shape.
    private static func wirePlans(courseId: Int, stress: Bool = false, timeZone: TimeZone) throws -> [PlanPreview] {
        struct CamelPage: Decodable { let entityArray: [PlanPreview] }
        let request = ReadRequest(path: "/restapi/personal/course/\(courseId)/plans/all/v1", routeTemplate: "course/{id}/plans/all/v1")
        let body = try #require(FixtureResponses(stress: stress).readBody(for: request))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = APIDate.wallClockDecoding(in: timeZone)
        return try decoder.decode(CamelPage.self, from: Data(body.utf8)).entityArray
    }

    private static func store() throws -> SnapshotStore {
        SnapshotStore(rootDirectory: try makeTemporaryRoot(), accountKey: "1-1001")
    }

    @Test func lectureTimesAreTheProfileZonesWallClock() async throws {
        let client = Self.client()
        let zone = try await Self.profileZone(client)
        let event = try await Self.lecture(client)
        let start = try #require(event.fromDate)
        try #require(zone.secondsFromGMT(for: start) != TimeZone.current.secondsFromGMT(for: start))

        let plans = try await Self.signedIn(client).plans(courseId: 11).items
        let plan = try #require(plans.first { $0.planId == 602 })
        #expect(plan.start == start)
        #expect(plan.stop == event.toDate)
    }

    @Test func planTextColumnsJoinTheDescription() async throws {
        let plans = try await Self.signedIn(Self.client()).plans(courseId: 11).items
        let week = try #require(plans.first { $0.planId == 601 })
        // The list leaves the columns out; the plan's own route adds the teacher's text column only.
        #expect(week.columns?.map(\.heading) == ["Readings"])
        #expect(week.notePlainText == """
            Introduction and reading.

            Readings
            Author, A. (2020), Example Book, pp. 1-10
            Author, B. & C. (2021), Example Article (text uploaded)
            """)
        #expect(plans.first { $0.planId == 602 }?.columns == [])

        // Saved and restored, the columns stay.
        let store = try Self.store()
        try await store.save(plans, collection: "plans-11", coverage: .complete, checkpoint: nil, at: Date())
        let saved = try #require(await store.saved(.plans(courseId: 11)))
        #expect(saved.records.first { $0.planId == 601 }?.notePlainText == week.notePlainText)
    }

    @Test func failedPlanRouteFailsTheRead() async throws {
        let list = #"{"entityArray":[{"id":1,"title":"One"},{"id":2,"title":"Two"}],"total":2}"#
        func client(detail status: Int) -> ItslearningClient {
            ItslearningClient(transport: RecordingTransport(fallback: nil) { request in
                switch request.routeTemplate {
                case "course/{id}/plans/all/v1": .json(list)
                case "course/{id}/plans/{planId}/v2" where request.path.hasSuffix("/2/v2"):
                    ReadResponse(status: status, contentType: "application/json", body: Data("{}".utf8))
                default: .json(#"{"fields":null}"#)
                }
            })
        }
        // A plan the route does not find has no columns; the others still show.
        let plans = try await client(detail: 404).plans(courseId: 11).items
        #expect(plans.map(\.planId) == [1, 2])
        // A server failure fails the whole read, so saved plans keep their columns.
        await #expect(throws: APIError.server(status: 500)) { try await client(detail: 500).plans(courseId: 11) }
    }

    @Test func springForwardCannotInvertPlanTimes() async throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let transport = RecordingTransport(routes: ["course/{id}/plans/all/v1": """
            {"entityArray":[{"id":1,"start":"2026-03-29T02:50:00+00:00","stop":"2026-03-29T03:15:00+00:00"}]}
            """])
        let client = ItslearningClient(transport: transport, profileTimeZone: zone)
        let plan = try #require(try await client.plans(courseId: 11).items.first)
        let start = try #require(plan.start)
        let stop = try #require(plan.stop)
        #expect(start <= stop)
    }

    @Test func placeholderYearIsNoDate() async throws {
        let client = Self.client(stress: true)
        let plans = try await Self.signedIn(client).plans(courseId: 14).items
        try #require(plans.contains { $0.planId == 643 })

        let sections = PlanOrder.sections(plans, now: Date())
        #expect(sections.undated.map(\.planId) == [643])
        let groups = try #require(PlanTopics.groups(plans, topics: [], now: Date()))
        #expect(groups.flatMap(\.plans).last?.planId == 643)
        let placeholder = try #require(plans.first { $0.planId == 643 })
        #expect(placeholder.start == nil && placeholder.stop == nil)
    }

    @Test func savedPlaceholderYearIsNoDate() async throws {
        let zone = try await Self.profileZone(Self.client(stress: true))
        let wire = try Self.wirePlans(courseId: 14, stress: true, timeZone: zone)
        try #require(wire.contains { $0.planId == 643 && $0.start != nil })
        let store = try Self.store()
        try await store.save(wire, collection: "plans-14", coverage: .complete, checkpoint: nil, at: Date())

        let saved = try #require(await store.saved(.plans(courseId: 14)))
        #expect(PlanOrder.sections(saved.records, now: Date()).undated.map(\.planId) == [643])
        #expect(saved.records.first { $0.planId == 643 }?.start == nil)
    }

    @Test func placeholderAtMidnightInTheProfileZoneHasNoDate() async throws {
        // A profile zone east of UTC and unlike the Mac's, so midnight there is the year before in UTC
        // and the Mac's own zone can't hide the bug.
        let candidates = ["Pacific/Kiritimati", "Asia/Tokyo"].compactMap(TimeZone.init(identifier:))
        let zone = try #require(candidates.first { $0.secondsFromGMT() != TimeZone.current.secondsFromGMT() })
        let body = #"""
        {"entityArray":[{"id":1,"start":"9000-01-01T00:00:00+00:00","stop":"9000-01-01T00:00:00+00:00"}],"total":1}
        """#
        let transport = RecordingTransport(routes: ["course/{id}/plans/all/v1": body])
        let plans = try await ItslearningClient(transport: transport, profileTimeZone: zone).plans(courseId: 11).items
        let plan = try #require(plans.first)
        #expect(plan.start == nil)
        #expect(plan.stop == nil)

        let store = try Self.store()
        var original = plan
        original.start = APIDate.parseWallClock("9000-01-01T00:00:00+00:00", timeZone: zone)
        original.stop = original.start
        try await store.save([original], collection: "plans-11", coverage: .complete, checkpoint: nil, at: Date())
        let saved = try #require(await store.saved(.plans(courseId: 11)))
        #expect(saved.records == [plan])
    }

    @Test(arguments: ["Pacific/Kiritimati", "Asia/Kolkata", "UTC", "America/St_Johns", "Pacific/Pago_Pago"])
    func placeholderHasNoDateInEveryProfileZone(zoneID: String) async throws {
        let zone = try #require(TimeZone(identifier: zoneID))
        for placeholder in ["9000-01-01T00:00:00+00:00", "9000-01-01T00:00:00Z", "9000-01-01T00:00:00"] {
            let body = #"{"entityArray":[{"id":1,"start":"\#(placeholder)","stop":"\#(placeholder)"}],"total":1}"#
            let transport = RecordingTransport(routes: ["course/{id}/plans/all/v1": body])
            let plan = try #require(try await ItslearningClient(transport: transport, profileTimeZone: zone).plans(courseId: 11).items.first)
            #expect(plan.start == nil, "\(zoneID) \(placeholder)")
            #expect(plan.stop == nil, "\(zoneID) \(placeholder)")
        }
        let real = #"{"entityArray":[{"id":1,"start":"8999-12-30T12:00:00+00:00"}],"total":1}"#
        let transport = RecordingTransport(routes: ["course/{id}/plans/all/v1": real])
        #expect(try await ItslearningClient(transport: transport, profileTimeZone: zone).plans(courseId: 11).items.first?.start != nil)
    }

    @Test func courseZeroIsTheRoutesCourse() async throws {
        let client = Self.client()
        let event = try await Self.lecture(client)
        let signedIn = try await Self.signedIn(client)
        let plans = try await signedIn.plans(courseId: 11).items
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(signedIn.profileTimeZone)

        guard case .plan(let plan) = PlanOrder.match(for: event, in: plans, courseId: 11, calendar: calendar) else {
            Issue.record("the lecture found no plan")
            return
        }
        #expect(plan.planId == 602)
        #expect(plans.allSatisfy { $0.courseId == 11 })
    }

    @Test func savedCourseZeroIsTheSavedCourse() async throws {
        let client = Self.client()
        let zone = try await Self.profileZone(client)
        let wire = try Self.wirePlans(courseId: 11, timeZone: zone)
        try #require(wire.allSatisfy { $0.courseId == 0 })
        let store = try Self.store()
        try await store.save(wire, collection: "plans-11", coverage: .complete, checkpoint: nil, at: Date())

        let saved = try #require(await store.saved(.plans(courseId: 11)))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let event = try await Self.lecture(client)
        guard case .plan(let plan) = PlanOrder.match(for: event, in: saved.records, courseId: 11, calendar: calendar) else {
            Issue.record("the lecture found no saved plan")
            return
        }
        #expect(plan.planId == 602)
        #expect(saved.records.allSatisfy { $0.courseId == 11 })
    }

    @Test func savedPlansCarryTheirFormat() async throws {
        let client = Self.client()
        let result = try await Self.signedIn(client).plans(courseId: 11)
        let store = try Self.store()
        let now = Date()

        _ = try #require(await store.commit(result, to: .plans(courseId: 11), at: now))
        let saved = try #require(await store.saved(.plans(courseId: 11)))
        #expect(saved.lastSuccess == now)
        #expect(saved.coverage == .complete)
        #expect(saved.records == result.items)

        // Plans saved before the format had a version read in the wrong zone: they show, but need a read.
        try await store.save(result.items, collection: "plans-12", coverage: .complete, checkpoint: nil, at: now)
        let old = try #require(await store.saved(.plans(courseId: 12)))
        #expect(old.lastSuccess == nil)
        #expect(old.records.map(\.planId) == result.items.map(\.planId))
    }
}
