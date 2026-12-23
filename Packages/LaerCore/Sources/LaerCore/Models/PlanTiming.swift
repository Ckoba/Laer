import Foundation

public struct PlanSections: Sendable, Equatable {
    /// The current lecture, or the next one if none is running.
    public var next: PlanPreview?
    public var upcoming: [PlanPreview]
    /// Newest first.
    public var previous: [PlanPreview]
    /// Plans without dates, such as course information, in their source order.
    public var undated: [PlanPreview]

    public init(next: PlanPreview? = nil, upcoming: [PlanPreview] = [], previous: [PlanPreview] = [], undated: [PlanPreview] = []) {
        self.next = next
        self.upcoming = upcoming
        self.previous = previous
        self.undated = undated
    }
}

/// A coming lecture and the course whose plans it came from.
public struct UpcomingLecture: Identifiable, Sendable, Equatable {
    public var course: Course
    public var plan: PlanPreview

    public var id: Int { plan.planId }
    public var start: Date? { plan.timingAnchor }

    public init(course: Course, plan: PlanPreview) {
        self.course = course
        self.plan = plan
    }
}

private extension PlanPreview {
    /// A stop-only plan is placed at its stop time.
    var timingAnchor: Date? { start ?? stop }
    var timingEnd: Date? { stop ?? timingAnchor }
}

public enum PlanOrder {
    /// False once every dated plan has ended, as at the end of a semester.
    public static func hasPlanAhead(_ plans: [PlanPreview], now: Date) -> Bool {
        plans.contains { ($0.timingEnd ?? .distantPast) >= now }
    }

    public static func sections(_ plans: [PlanPreview], now: Date) -> PlanSections {
        var result = PlanSections()
        var current: [(plan: PlanPreview, start: Date)] = []
        var ended: [(plan: PlanPreview, end: Date)] = []
        for plan in plans {
            guard let anchor = plan.timingAnchor, let end = plan.timingEnd else {
                result.undated.append(plan)
                continue
            }
            if end >= now {
                current.append((plan, anchor))
            } else {
                ended.append((plan, end))
            }
        }
        let ordered = current.sorted { $0.start < $1.start }.map(\.plan)
        result.next = ordered.first
        result.upcoming = Array(ordered.dropFirst())
        result.previous = ended.sorted { $0.end > $1.end }.map(\.plan)
        return result
    }

    /// The next lectures across the supplied courses, soonest first. Ties keep course and plan order.
    public static func upcomingLectures(
        courses: [Course], plansByCourse: [Int: [PlanPreview]], now: Date, limit: Int
    ) -> [UpcomingLecture] {
        let coming = courses.flatMap { course in
            let courseSections = sections(plansByCourse[course.courseId] ?? [], now: now)
            let plans = ([courseSections.next].compactMap { $0 } + courseSections.upcoming).prefix(limit)
            return plans.map { UpcomingLecture(course: course, plan: $0) }
        }
        return Array(coming.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }.prefix(limit))
    }

    public enum LectureTiming: Sendable, Equatable {
        case ended
        case range(start: Date, stop: Date)
        case ongoing
        case starts(Date)
    }

    /// Time to show on a lecture row. A start-only plan keeps its start label even after that time passes.
    public static func lectureTiming(_ plan: PlanPreview, now: Date) -> LectureTiming? {
        guard let start = plan.timingAnchor else { return nil }
        guard let stop = plan.stop else { return .starts(start) }
        if stop < now { return .ended }
        if stop.timeIntervalSince(start) > 24 * 3600 { return .range(start: start, stop: stop) }
        if start <= now { return .ongoing }
        return .starts(start)
    }

    /// Teaching weeks without a plan that still count as teaching: a holiday break, or a course that
    /// posts its plans a week or two ahead.
    static let longestTeachingGap: TimeInterval = 21 * 24 * 3600

    /// Whether `event` starts so long after the course's last dated plan that teaching is over, as a room
    /// that stays booked into the exams does. A course with no dated plans never says when teaching ended.
    public static func isAfterTeaching(_ event: CalendarEvent, plans: [PlanPreview]) -> Bool {
        guard let start = realDate(event.fromDate),
              let last = plans.compactMap({ realDate($0.stop) ?? realDate($0.start) }).max() else { return false }
        return start.timeIntervalSince(last) > longestTeachingGap
    }

    /// Whether `event` is over and started after the course's last dated plan ended.
    public static func isOverAfterLastPlan(_ event: CalendarEvent, plans: [PlanPreview], now: Date) -> Bool {
        guard let start = realDate(event.fromDate),
              let last = plans.compactMap({ realDate($0.stop) ?? realDate($0.start) }).max() else { return false }
        return start > last && max(realDate(event.toDate) ?? start, start) < now
    }

    public enum Match {
        case plan(PlanPreview)
        case ambiguous
        case none
    }

    public static func plan(
        for event: CalendarEvent, in plans: [PlanPreview], courseId: Int? = nil, calendar: Calendar
    ) -> PlanPreview? {
        guard case .plan(let plan) = match(for: event, in: plans, courseId: courseId, calendar: calendar) else { return nil }
        return plan
    }

    /// Match by date and time in the calendar of the zone the plans were read in.
    /// A lone plan on the lecture's day wins even when its times don't overlap; a tie in the best
    /// rank calls for the course's Plans list.
    public static func match(
        for event: CalendarEvent, in plans: [PlanPreview], courseId: Int? = nil, calendar: Calendar
    ) -> Match {
        guard let targetCourse = courseId ?? event.courseId,
              event.courseId == nil || event.courseId == targetCourse,
              let eventStart = realDate(event.fromDate) else { return .none }
        let eventEnd = max(realDate(event.toDate) ?? eventStart, eventStart)
        var bestRank = Int.max
        var best: Match = .none
        for plan in plans {
            if let planCourse = plan.courseId, planCourse != targetCourse { continue }
            guard let anchor = plan.timingAnchor, let stop = plan.timingEnd else { continue }
            let end = max(stop, anchor)
            let sameDay = calendar.isDate(anchor, inSameDayAs: eventStart)
            let isDateOnly = anchor == calendar.startOfDay(for: anchor)
                && (end == anchor || end == calendar.startOfDay(for: end))
            let overlaps = (anchor <= eventStart && eventStart < end)
                || (eventStart <= anchor && anchor < eventEnd)
            let covers = anchor <= eventStart && eventStart < end && eventEnd <= end
            let day = calendar.dateInterval(of: .day, for: anchor)
            let spansDays = day.map { end > $0.end } ?? false
            // Whole-day plans may end at 23:59 or at the next midnight.
            let wholeDay = day.map { anchor == $0.start && end >= $0.end.addingTimeInterval(-60) } ?? false
            let broad = spansDays || wholeDay

            guard sameDay || (spansDays && covers) else { continue }
            let rank = if anchor == eventStart && !broad { 0 }
                else if sameDay && overlaps && !isDateOnly && !broad { 1 }
                else if broad && overlaps { 2 }
                else if isDateOnly && !spansDays { 3 }
                else { 4 }
            if rank < bestRank {
                bestRank = rank
                best = .plan(plan)
            } else if rank == bestRank {
                best = .ambiguous
            }
        }
        return best
    }
}

/// One topic of a course with the plans filed under it. `topicId` is nil for the closing group of
/// plans that have no topic.
public struct PlanTopicGroup: Identifiable, Sendable, Equatable {
    public var id: String
    public var topicId: Int?
    /// The topic's name, or nil for the group of plans without a topic.
    public var name: String?
    /// In date order, earliest first; plans without dates follow in their source order.
    public var plans: [PlanPreview]
    /// True while any plan in the group has not ended yet or has no dates, or the group holds the
    /// plan left out by `excluding`. A group of only past plans is not current.
    public var isCurrent: Bool
    public var containsExcludedPlan: Bool

    public init(id: String, topicId: Int?, name: String?, plans: [PlanPreview], isCurrent: Bool, containsExcludedPlan: Bool = false) {
        self.id = id
        self.topicId = topicId
        self.name = name
        self.plans = plans
        self.isCurrent = isCurrent
        self.containsExcludedPlan = containsExcludedPlan
    }
}

public enum PlanTopics {
    /// The name of a plan's topic, trimmed, or nil when it has none.
    public static func name(of plan: PlanPreview) -> String? {
        guard let name = plan.topic?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    /// A plan's topic name for display: the course's topic list wins over the name on the plan.
    public static func displayName(of plan: PlanPreview, topics: [Topic]) -> String? {
        guard let match = match(plan, topics: topics) else { return name(of: plan) }
        return displayName(of: plan, listedUnder: match)
    }

    /// Groups plans by topic. Topics follow the course's topic list; a topic found only on plans
    /// follows them, in the order of its earliest plan. `excluding` leaves one plan out, such as the
    /// card shown above the groups, and a topic left with no plans is dropped. Plans without a topic
    /// close the list. Returns nil when no plan has a topic, so the caller keeps its flat layout.
    public static func groups(_ plans: [PlanPreview], topics: [Topic], excluding: Int? = nil, now: Date) -> [PlanTopicGroup]? {
        guard plans.contains(where: { name(of: $0) != nil || $0.topic?.id != nil }) else { return nil }

        // Key of a plan's topic: the listed topic's id, else the id on the plan, else its name.
        func key(_ plan: PlanPreview) -> (key: String, topicId: Int?, name: String?)? {
            if let listed = match(plan, topics: topics) {
                return ("t\(listed.topicId)", listed.topicId, displayName(of: plan, listedUnder: listed))
            }
            if let id = plan.topic?.id { return ("t\(id)", id, name(of: plan)) }
            if let name = name(of: plan) { return ("n\(name.lowercased())", nil, name) }
            return nil
        }

        var buckets: [String: (topicId: Int?, name: String?, plans: [PlanPreview])] = [:]
        var firstSeen: [String] = []
        var other: [PlanPreview] = []
        // The excluded plan's own topic counts as current, so it opens beside the card.
        var holdsExcluded: Set<String> = []
        for plan in plans {
            if plan.planId == excluding {
                if let found = key(plan) { holdsExcluded.insert(found.key) }
                continue
            }
            if let found = key(plan) {
                if buckets[found.key] == nil {
                    buckets[found.key] = (found.topicId, found.name, [])
                    firstSeen.append(found.key)
                }
                buckets[found.key]?.plans.append(plan)
                if buckets[found.key]?.name == nil { buckets[found.key]?.name = found.name }
            } else {
                other.append(plan)
            }
        }

        // Listed topics first, in the list's order; then the rest by their earliest plan.
        var seen: Set<String> = []
        let listed = topics.map { "t\($0.topicId)" }.filter { buckets[$0] != nil && seen.insert($0).inserted }
        let unlisted = firstSeen.filter { !seen.contains($0) }.compactMap { id in
            buckets[id].map { (id: id, start: earliest($0.plans)) }
        }.sorted { $0.start < $1.start }
        let order = listed + unlisted.map(\.id)

        var result = order.compactMap { id -> PlanTopicGroup? in
            guard let bucket = buckets[id], !bucket.plans.isEmpty else { return nil }
            let sorted = chronological(bucket.plans)
            let containsExcludedPlan = holdsExcluded.contains(id)
            return PlanTopicGroup(
                id: id, topicId: bucket.topicId, name: bucket.name ?? "Untitled topic",
                plans: sorted, isCurrent: containsExcludedPlan || sorted.contains { !hasEnded($0, now: now) },
                containsExcludedPlan: containsExcludedPlan
            )
        }
        if !other.isEmpty {
            let sorted = chronological(other)
            result.append(PlanTopicGroup(id: "other", topicId: nil, name: nil, plans: sorted, isCurrent: sorted.contains { !hasEnded($0, now: now) }))
        }
        return result
    }

    private static func displayName(of plan: PlanPreview, listedUnder topic: Topic) -> String? {
        topic.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? name(of: plan)
    }

    private static func match(_ plan: PlanPreview, topics: [Topic]) -> Topic? {
        if let id = plan.topic?.id, let found = topics.first(where: { $0.topicId == id }) { return found }
        guard let name = name(of: plan)?.lowercased() else { return nil }
        return topics.first { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name }
    }

    private static func hasEnded(_ plan: PlanPreview, now: Date) -> Bool {
        guard let end = plan.timingEnd else { return false }
        return end < now
    }

    private static func earliest(_ plans: [PlanPreview]) -> Date {
        plans.compactMap(\.timingAnchor).min() ?? .distantFuture
    }

    /// Dated plans earliest first, with ties and undated plans in source order.
    private static func chronological(_ plans: [PlanPreview]) -> [PlanPreview] {
        plans.sorted { lhs, rhs in
            guard let start = lhs.timingAnchor else { return false }
            guard let otherStart = rhs.timingAnchor else { return true }
            return start < otherStart
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
