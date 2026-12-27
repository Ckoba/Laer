import Foundation
import LaerCore

/// Derives the tiles Home can display from the collections already loaded for the window.
@MainActor
final class HomeContent {
    @MainActor struct Tiles {
        let availableBlocks: [HomeBlock]
        let hasSessionNotice: Bool
        let due: UpcomingSections
        let dueItems: [StudyTask]
        let schedule: [ScheduleBlock]
        let messages: [InboxItem]
        let lectures: [UpcomingLecture]
        let lecturesThisWeek: [UpcomingLecture]
        let emptyLectures: (state: CollectionState, message: String)?
        let updates: [(course: Course, update: CourseUpdate)]
        let model: AppModel
        let threads: CollectionLoader<MessageThread>
        let hasLoaded: Bool

        // Read only where a tile shows them, so a refresh that changes nothing on Home doesn't redraw it.
        var dueState: CollectionState { model.tasksState }
        var unreadCount: Int {
            ParityGate.messages ? model.unreadThreadCount ?? threads.records.filter(\.hasUnread).count : 0
        }
        var messagesState: CollectionState { HomeContent.displayState(threads.state, hasLoaded: hasLoaded) }
        var updatesState: CollectionState { HomeContent.displayState(model.recentUpdatesState, hasLoaded: hasLoaded) }
        var exams: ExamPlanState { model.examPlan }

        var secondaryLectures: [UpcomingLecture] {
            lecturesThisWeek.isEmpty ? Array(lectures.dropFirst().prefix(3)) : lecturesThisWeek
        }

        var latestMessage: InboxItem? { messages.first(where: \.isUnread) ?? messages.first }

        /// Prefer unread beside read. When there's only one kind, split the newest eight.
        var messageColumns: (left: [InboxItem], right: [InboxItem]) {
            let unread = messages.filter(\.isUnread)
            let read = messages.filter { !$0.isUnread }
            if !unread.isEmpty, !read.isEmpty { return (Array(unread.prefix(4)), Array(read.prefix(4))) }
            let shown = messages.prefix(8)
            let mid = (shown.count + 1) / 2
            return (Array(shown.prefix(mid)), Array(shown.dropFirst(mid)))
        }

        var isLoadingExam: Bool { exams.isMatching || exams.phase == .loading && exams.fileURL == nil }

        var examFailure: String? {
            if case .failed(let message) = exams.phase { message } else { nil }
        }

        /// A placed tile shows whether or not it has anything in it, in and out of edit mode, so
        /// arranging tiles never adds or moves one; an empty tile says so in its own words. After
        /// the session ends only tiles with saved content show, since there is nothing to read.
        func shows(_ block: HomeBlock) -> Bool {
            availableBlocks.contains(block) && (!hasSessionNotice || hasSavedContent(block))
        }

        private func hasSavedContent(_ block: HomeBlock) -> Bool {
            switch block {
            case .due: !dueItems.isEmpty
            case .schedule: !schedule.isEmpty
            case .messages: !messages.isEmpty
            case .updates: !updates.isEmpty
            case .plans: !lectures.isEmpty
            case .exams: isLoadingExam || examFailure != nil || !exams.matches.isEmpty
            }
        }
    }

    private let dueMemo = Memo<UpcomingKey, (sections: UpcomingSections, items: [StudyTask])>()
    private let lectureMemo = Memo<LectureKey, LectureRows>()
    private let updateMemo = Memo<UpdateKey, [(course: Course, update: CourseUpdate)]>()

    func tiles(
        in model: AppModel, days: [ScheduleDay], threads: CollectionLoader<MessageThread>, now: Date,
        hasLoaded: Bool
    ) -> Tiles {
        let minute = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        let courses = model.activeCourses
        let due = dueItems(model: model, courses: courses, minute: minute)
        let plans = courses.map { model.plans[$0.courseId] ?? [] }
        let lectures = lectureMemo.value(for: LectureKey(courses: courses, plans: plans, minute: minute)) {
            let upcoming = model.upcomingLectures(limit: 24, now: now)
            let weekEnd = WeekSchedule.upcomingEnd(now: now)
            let rest = upcoming.dropFirst()
            let thisWeek = Array(rest.lazy.filter { ($0.start ?? .distantFuture) < weekEnd }.prefix(3))
            return LectureRows(upcoming: upcoming, thisWeek: thisWeek)
        }
        let updates = courses.map { model.updates[$0.courseId] ?? [] }
        let announcements = updateMemo.value(for: UpdateKey(courses: courses, updates: updates)) {
            model.recentAnnouncements(limit: HomeTileSize.s4x2.updateLimit)
        }
        return Tiles(
            availableBlocks: availableBlocks(model: model),
            hasSessionNotice: model.sessionNotice != nil,
            due: due.sections,
            dueItems: due.items,
            schedule: ScheduleWeek.upcomingBlocks(in: days, now: now),
            messages: inboxItems(threads),
            lectures: lectures.upcoming,
            lecturesThisWeek: lectures.thisWeek,
            emptyLectures: lectures.upcoming.isEmpty ? emptyLectures(model: model, courses: courses, hasLoaded: hasLoaded) : nil,
            updates: announcements,
            model: model, threads: threads, hasLoaded: hasLoaded
        )
    }

    /// Until Home's first load has run, a collection nothing has read yet is still loading.
    static func displayState(_ state: CollectionState, hasLoaded: Bool) -> CollectionState {
        guard !hasLoaded, state.lastSuccess == nil, state.phase == .idle else { return state }
        return CollectionState(phase: .loading)
    }

    static func messageThreads() -> CollectionLoader<MessageThread> {
        CollectionLoader(.messageThreads)
    }

    /// Sections that can appear on Home for this account.
    private func availableBlocks(model: AppModel) -> [HomeBlock] {
        HomeBlock.allCases.filter { block in
            switch block {
            case .schedule: ParityGate.personalCalendar
            case .messages: ParityGate.messages
            case .exams: model.examPlanAddress != nil
            default: true
            }
        }
    }

    private func dueItems(model: AppModel, courses: [Course], minute: Date) -> (sections: UpcomingSections, items: [StudyTask]) {
        let activeIds = Set(courses.map(\.courseId))
        return dueMemo.value(for: UpcomingKey(tasks: model.tasks, activeIds: activeIds, minute: minute)) {
            let sections = UpcomingList.sections(model.tasks, activeCourseIds: activeIds, now: minute, calendar: .current)
            return (sections, sections.overdue + sections.today + sections.thisWeek)
        }
    }

    private func emptyLectures(model: AppModel, courses: [Course], hasLoaded: Bool) -> (CollectionState, String) {
        if courses.isEmpty {
            return (Self.displayState(model.coursesState, hasLoaded: hasLoaded), "No active courses")
        }
        return (Self.displayState(model.upcomingPlansState, hasLoaded: hasLoaded), "No upcoming lectures")
    }

    private func inboxItems(_ threads: CollectionLoader<MessageThread>) -> [InboxItem] {
        guard ParityGate.messages else { return [] }
        return threads.records.prefix(10).map { thread in
            // Read the observable preview on every pass so its completed parse can redraw the row.
            let preview = RichTextCache.preview(thread.lastMessage?.text ?? "")
            return InboxItem(
                id: "thread-\(thread.threadId)",
                threadId: thread.threadId,
                date: thread.lastMessage?.created,
                title: preview.isEmpty ? (thread.name ?? "Conversation") : preview,
                place: thread.name ?? thread.lastMessage?.createdByName ?? String(localized: "Conversation"),
                senderName: thread.lastMessage?.createdByName ?? thread.name,
                imageURL: thread.lastMessage.flatMap { thread.senderImageURLString(for: $0) },
                isUnread: thread.hasUnread
            )
        }
        .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

private struct LectureKey: Equatable {
    var courses: [Course]
    var plans: [[PlanPreview]]
    var minute: Date
}

private struct UpdateKey: Equatable {
    var courses: [Course]
    var updates: [[CourseUpdate]]
}

private struct LectureRows {
    let upcoming: [UpcomingLecture]
    let thisWeek: [UpcomingLecture]
}

/// One line of the inbox: a message thread.
struct InboxItem: Identifiable {
    var id: String
    var threadId: Int
    var date: Date?
    var title: String
    var place: String
    var senderName: String?
    var imageURL: String?
    var isUnread: Bool
}
