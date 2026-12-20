import Foundation
import LaerCore

extension UpcomingLecture {
    var readings: [PlanPreview.Element] { (plan.elements ?? []).filter { $0.isFolder != true } }
}

extension AppModel {
    /// The next lectures across active courses, soonest first, from what is already in memory.
    /// Nothing here waits on the network, so the menu draws complete on its first frame.
    func upcomingLectures(limit: Int = 2, now: Date = Date()) -> [UpcomingLecture] {
        PlanOrder.upcomingLectures(courses: activeCourses, plansByCourse: plans, now: now, limit: limit)
    }

    /// What is known about the plans `upcomingLectures` reads, for telling "none coming" from "not
    /// read yet": a date once every active course's plans have been read, else loading, the first
    /// failure, or unknown. The courses are the ones Home and the menu bar load.
    var upcomingPlansState: CollectionState {
        // With no courses ever read, the courses failure is why there are no lectures.
        if coursesState.lastSuccess == nil, case .failed(let message) = coursesState.phase {
            return CollectionState(phase: .failed(message))
        }
        let states = activeCourses.prefix(Self.activePlanLoadLimit).map { plansState[$0.courseId] ?? CollectionState() }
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
        guard let courseId, let coursePlans = plans[courseId], let state = plansState[courseId],
              state.lastSuccess != nil, !state.isIncomplete,
              case .none = planMatch(for: event, courseId: courseId) else { return false }
        return PlanOrder.isAfterTeaching(event, plans: coursePlans)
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
        guard case .ready = authState, readingPrefetch == nil else { return }
        let session = CollectionSession(self)
        readingPrefetch = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.loadActivePlans()
            guard session.isCurrent(self) else { return }
            if self.fetchesAhead { await self.prefetchReadings(self.upcomingLectures()) }
            if session.isCurrent(self) { self.readingPrefetch = nil }
        }
    }

    /// After a refresh, the next lessons' readings are saved and their Office files converted,
    /// so they open at once. See decision 0020.
    func saveUpcomingReadings() async {
        guard fetchesAhead, case .ready = authState, readingPrefetch == nil else { return }
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.prefetchReadings(self.upcomingLectures(limit: 6))
        }
        readingPrefetch = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if readingPrefetch == task { readingPrefetch = nil }
    }

    /// Saves files for the given lectures one at a time, skipping ones that failed before.
    /// Saved Office files are converted too, so they show as pages without waiting.
    private func prefetchReadings(_ lectures: [UpcomingLecture]) async {
        guard let downloads else { return }
        await enforcePrefetchQuota(store: downloads)
        for lecture in lectures {
            for element in lecture.readings.prefix(8) where element.isResource != false {
                guard !Task.isCancelled, downloads === self.downloads, fetchesAhead else { return }
                let resource = Resource(planElement: element, courseId: lecture.course.courseId)
                guard FileAcquirer.canAttempt(resource) else { continue }
                if savedAssets[resource.id] == nil {
                    guard downloadStates[resource.id] == nil else { continue }
                    await download(resource, isAutoPrefetched: true)
                    await enforcePrefetchQuota(store: downloads)
                }
                await convertAhead(resource)
            }
            // Readings saved earlier get a brief too; ones saved just now are already queued.
            guard !Task.isCancelled, downloads === self.downloads else { return }
            scheduleBrief(for: lecture.plan, courseId: lecture.course.courseId)
        }
    }

    private func convertAhead(_ resource: Resource) async {
        guard savedAssets[resource.id] != nil, !office.failed.contains(resource.id),
              let source = await savedFileURL(for: resource),
              OfficeConversions.converts(source), office.pdf(for: resource.id, source: source) == nil else { return }
        _ = try? await office.convert(source, id: resource.id)
    }
}
