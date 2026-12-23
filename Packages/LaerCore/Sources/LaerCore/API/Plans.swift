import Foundation

// The course plans route (`course/{id}/plans/all/v1`) and the plans Laer saves from it. The route's
// wire quirks are read here and nowhere else, so every plan the rest of Laer sees, fresh or saved,
// holds real instants, no placeholder dates and its own course:
// - times are the profile zone's wall clock labelled `+00:00` (`APIDate.parseWallClock`);
// - a far-future year means no date (`realDate`);
// - course ID 0, or none, means the course the route was read for;
// - the list leaves out the plan's own text columns (a reading list kept in a column such as
//   "Læringselementer"), so each plan's own route (`course/{id}/plans/{planId}/v2`) adds them.
// Saved plans carry `PlanPreview.recordVersion`; plans saved in an older format still show but are
// due for a read (`SnapshotCollection.plans`).

extension ItslearningClient {
    /// The full plan history for a course. `planner/v1` refuses website sessions.
    public func plans(courseId: Int) async throws -> PagedResult<PlanPreview> {
        var result = try await planList(courseId: courseId)
        let columns = try await planColumns(courseId: courseId, planIds: result.items.map(\.planId))
        for index in result.items.indices {
            result.items[index].columns = columns[result.items[index].planId] ?? []
        }
        return result
    }

    /// The plans without their own text columns: one read, where the columns take one for each plan. Enough to show
    /// a course for the first time, never saved.
    /// The route writes its times in the profile's zone (`profileWallClock`).
    public func planList(courseId: Int) async throws -> PagedResult<PlanPreview> {
        struct CamelPage: Decodable, Sendable {
            let entityArray: [PlanPreview]
            let total: Int?
            let currentPageIndex: Int?
            let pageSize: Int?
        }
        // One zone for every page, even if the Mac's zone changes mid-read.
        let dates = profileWallClock
        return try await collect { index in
            let page: CamelPage = try await get(ReadRequest(
                path: "/restapi/personal/course/\(courseId)/plans/all/v1",
                query: pageQuery(index: index, size: Self.maxPageSize),
                routeTemplate: "course/{id}/plans/all/v1"
            ), dates: dates)
            return Page(
                items: page.entityArray.map {
                    var plan = $0.read(inCourse: courseId)
                    plan.columns = nil
                    return plan
                },
                total: page.total, pageIndex: page.currentPageIndex, pageSize: page.pageSize)
        }
    }

    /// Each plan's own text columns, read a few plans at a time. A plan the route no longer finds or
    /// refuses has none; any other failure fails the read, so saved plans keep theirs.
    func planColumns(courseId: Int, planIds: [Int]) async throws -> [Int: [PlanPreview.Column]] {
        struct Detail: Decodable, Sendable { let fields: [PlanPreview.Column]? }
        let width = 8
        return try await withThrowingTaskGroup(of: (Int, [PlanPreview.Column]).self) { group in
            var pending = planIds[...]
            func start() {
                guard let planId = pending.popFirst() else { return }
                group.addTask {
                    do {
                        let detail: Detail = try await get(ReadRequest(
                            path: "/restapi/personal/course/\(courseId)/plans/\(planId)/v2",
                            routeTemplate: "course/{id}/plans/{planId}/v2"
                        ), dates: profileWallClock)
                        return (planId, (detail.fields ?? []).filter(\.isShown))
                    } catch APIError.notFound, APIError.forbidden {
                        return (planId, [])
                    }
                }
            }
            for _ in 0..<width { start() }
            var columns: [Int: [PlanPreview.Column]] = [:]
            while let (planId, planColumns) = try await group.next() {
                columns[planId] = planColumns
                start()
            }
            return columns
        }
    }
}

extension SnapshotCollection where Record == PlanPreview {
    /// A course's plans, read and saved the route's way.
    public static func plans(courseId: Int) -> Self {
        Self(key: "plans-\(courseId)", recordVersion: PlanPreview.recordVersion, usesProfileTimeZone: true,
             restore: { $0.read(inCourse: courseId) }) {
            try await $0.plans(courseId: courseId)
        }
    }
}

extension PlanPreview {
    /// Saved plans' format. 1: `start` and `stop` read in the profile's zone; earlier saves are an hour or two off.
    /// 2: with the plan's own text columns; earlier saves lack them.
    public static let recordVersion = 2

    /// The plan as the route means it, for a plan read from `courseId`'s plans.
    func read(inCourse courseId: Int) -> PlanPreview {
        var plan = self
        plan.start = realDate(start)
        plan.stop = realDate(stop)
        // A wall-clock time in a daylight-saving gap can move past the other endpoint.
        if let start = plan.start, let stop = plan.stop, stop < start {
            plan.stop = start
        }
        if plan.courseId == nil || plan.courseId == 0 { plan.courseId = courseId }
        return plan
    }
}

extension APIDate {
    /// The plans route writes wall-clock time in the profile's zone and labels it `+00:00`: the same
    /// lecture the calendar routes send as `13:00:00Z` comes back as `14:00:00+00:00` for a profile in
    /// Central European time, in winter and summer alike. A true UTC `+00:00` cannot be told apart
    /// from the string, so on this route `+00:00` and no zone mean wall clock, while `Z` and any
    /// non-zero offset stay real instants.
    static func parseWallClock(_ string: String, timeZone: TimeZone) -> Date? {
        let suffix = "+00:00"
        if string.hasSuffix(suffix) {
            return parseLocalWallClock(String(string.dropLast(suffix.count)), timeZone: timeZone)
        }
        return parse(string, zonelessIn: timeZone)
    }

    static func wallClockDecoding(in timeZone: TimeZone) -> JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = parseWallClock(string, timeZone: timeZone) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized date format")
            }
            return date
        }
    }
}
