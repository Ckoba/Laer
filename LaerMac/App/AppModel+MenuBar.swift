import Foundation
import LaerCore

extension UpcomingLecture {
    var readings: [PlanPreview.Element] { (plan.elements ?? []).filter { $0.isFolder != true } }
}

extension AppModel {
    /// The next lectures across active courses, soonest first, from what is already in memory.
    /// Nothing here waits on the network, so the menu draws complete on its first frame. A whole day at the school
    /// is that whole day on the Mac, as in Plans.
    func upcomingLectures(limit: Int = 2, now: Date = Date()) -> [UpcomingLecture] {
        let courses = activeCourses
        let told = Dictionary(courses.map { ($0.courseId, localPlans(courseId: $0.courseId)) }) { first, _ in first }
        return PlanOrder.upcomingLectures(courses: courses, plansByCourse: told, now: now, limit: limit)
    }

    var planZones: NewCoursePlanZones { .init(school: profileTimeZone) }

    /// A course's plans as far as they are in memory, on the Mac's clock.
    func localPlans(courseId: Int) -> [PlanPreview] { (plans[courseId] ?? []).map(planZones.plan) }

    /// What is known about the plans `upcomingLectures` reads, for telling "none coming" from "not
    /// read yet": a date once every active course's plans have been read, else loading, the first
    /// failure, or unknown. The courses are the ones Home and the menu bar load.
    var upcomingPlansState: CollectionState { activeCoursesState(plansState) }

    /// The same without the courses starred since `known` were read, so one still loading does not make what is known
    /// about the others unknown.
    func upcomingPlansState(knowing known: Set<Int>) -> CollectionState {
        if activeCourses.allSatisfy({ !known.contains($0.courseId) }) { return upcomingPlansState }
        return activeCoursesState(plansState) { known.contains($0) || self.plansState[$0]?.lastSuccess != nil }
    }

    /// The same for the updates Home lists together.
    var recentUpdatesState: CollectionState { activeCoursesState(updatesState) }

    private func activeCoursesState(
        _ statesByCourse: [Int: CollectionState], counts: (Int) -> Bool = { _ in true }
    ) -> CollectionState {
        // With no courses ever read, the courses failure is why there is nothing.
        if coursesState.lastSuccess == nil, case .failed(let message) = coursesState.phase {
            return CollectionState(phase: .failed(message))
        }
        let states = activeCourses.prefix(Self.activePlanLoadLimit).filter { counts($0.courseId) }
            .map { statesByCourse[$0.courseId] ?? CollectionState() }
        let dates = states.compactMap(\.lastSuccess)
        // A partial read can't prove "none coming", so it stays unknown.
        if dates.count == states.count, !states.contains(where: \.isIncomplete) {
            return CollectionState(lastSuccess: dates.min() ?? coursesState.lastSuccess)
        }
        if states.contains(where: { $0.phase == .loading }) { return CollectionState(phase: .loading) }
        for state in states {
            if case .failed(let message) = state.phase { return CollectionState(phase: .failed(message)) }
        }
        return CollectionState()
    }

    /// Home has something true to show after a sign-in: courses and their plans read, or a read
    /// failed and Home says so. Until then the sign-in skeleton stays in its place.
    var homeHasFirstRead: Bool {
        if case .failed = coursesState.phase { return true }
        let plans = upcomingPlansState
        if case .failed = plans.phase { return true }
        return coursesState.lastSuccess != nil && plans.lastSuccess != nil
    }

    /// The plan matching a calendar event from plans already in memory, if any.
    func plan(for event: CalendarEvent, courseId: Int? = nil) -> PlanPreview? {
        guard case .plan(let plan) = planMatch(for: event, courseId: courseId) else { return nil }
        return plan
    }

    /// A course's calendar entry with no plan, long after its last one. The title is the site's own and may
    /// say "Lecture", so Home keeps the entry in the schedule but never announces it as the next lecture.
    /// Plans that are unread or only partly read prove nothing.
    func isPlainBooking(_ event: CalendarEvent, courseId: Int?) -> Bool {
        plansWithout(event, courseId: courseId).map { PlanOrder.isAfterTeaching(event, plans: $0) } ?? false
    }

    /// The course's plans when all are read and none is for `event`.
    private func plansWithout(_ event: CalendarEvent, courseId: Int?) -> [PlanPreview]? {
        guard let courseId, let coursePlans = plans[courseId], let state = plansState[courseId],
              state.lastSuccess != nil, !state.isIncomplete,
              case .none = planMatch(for: event, courseId: courseId) else { return nil }
        return coursePlans
    }

    /// The week without its entries when every one of them is left over: over, with no plan and after the last plan.
    /// One still ahead stays, however late it is: it may be a room still booked, or the exam. So does any week with a
    /// real entry in it.
    func withoutLeftovers(_ week: ScheduleWeek, now: Date) -> ScheduleWeek {
        let blocks = week.days.flatMap(\.blocks)
        let leftovers = blocks.allSatisfy { block in
            let courseId = ScheduledEventText(event: block.event, courses: courses).courseId
            return plansWithout(block.event, courseId: courseId)
                .map { PlanOrder.isOverAfterLastPlan(block.event, plans: $0, now: now) } ?? false
        }
        guard !blocks.isEmpty, leftovers else { return week }
        return ScheduleWeek(start: week.start, days: week.days.map { day in
            var empty = day
            empty.blocks = []
            return empty
        }, state: week.state, hasResult: week.hasResult)
    }

    /// Match in the same zone the plans route writes its local dates in.
    func planMatch(for event: CalendarEvent, courseId: Int?, calendar: Calendar? = nil) -> PlanOrder.Match {
        guard let targetCourse = courseId ?? event.courseId, let coursePlans = plans[targetCourse] else { return .none }
        var localCalendar = calendar ?? .current
        if calendar == nil, let profileTimeZone { localCalendar.timeZone = profileTimeZone }
        return PlanOrder.match(for: event, in: coursePlans, courseId: targetCourse, calendar: localCalendar)
    }

    /// The menu opened: plans refresh if stale, and the shown readings are saved ahead so they open at once.
    func menuBarOpened() {
        guard case .ready = authState else { return }
        let session = CollectionSession(self)
        Task(priority: .userInitiated) {
            await loadActivePlans()
            if session.isCurrent(self) { await saveUpcomingReadings() }
        }
    }
}
