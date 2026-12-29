import Foundation
import LaerCore
import Observation

struct UpdatesFeed {
    struct Post: Identifiable {
        struct ID: Hashable {
            let courseID: Int
            let bulletinID: Int
        }

        let course: Course
        let bulletin: Bulletin

        var id: ID { ID(courseID: course.id, bulletinID: bulletin.id) }

        /// Newest first. Equal or missing times fall back to the newer bulletin id, then the lower
        /// course id, so the order never depends on the order the courses arrive in.
        static func isOrderedBefore(_ lhs: Post, _ rhs: Post) -> Bool {
            let (left, right) = (lhs.bulletin.published ?? .distantPast, rhs.bulletin.published ?? .distantPast)
            if left != right { return left > right }
            if lhs.bulletin.id != rhs.bulletin.id { return lhs.bulletin.id > rhs.bulletin.id }
            return lhs.course.id < rhs.course.id
        }
    }

    enum Status {
        case loading, current, failed
    }

    let posts: [Post]
    let status: Status
    /// Courses whose latest read failed or came back partial. Their saved posts stay in `posts`.
    var failedCourses: [Course] = []
}

extension BulletinElement {
    func courseResource(courseId: Int) -> Resource {
        Resource(elementId: elementId, elementType: elementType,
                 title: title?.nonEmpty ?? String(localized: "Attachment"),
                 courseId: courseId, url: url, contentUrl: contentUrl)
    }
}

@MainActor
@Observable
final class UpdatesFeedLoader {
    private var loaders: [Int: CollectionLoader<Bulletin>] = [:]
    @ObservationIgnored private var attachmentLoaders: [Int: CollectionLoader<BulletinElement>] = [:]
    private var loadedSession: CollectionSession?

    private static func hasFailed(_ state: CollectionState) -> Bool {
        if case .failed = state.phase { return true }
        return state.isIncomplete
    }

    func content(in model: AppModel, courseID: Int?) -> UpdatesFeed {
        let courses = (model.account?.courses.active ?? []).filter { courseID == nil || $0.id == courseID }
        let currentLoaders = loadedSession?.matches(model) == true ? loaders : [:]
        let posts = courses.flatMap { course in
            (currentLoaders[course.id]?.records ?? []).map { UpdatesFeed.Post(course: course, bulletin: $0) }
        }.sorted(by: UpdatesFeed.Post.isOrderedBefore)
        let courseStates = courses.map { currentLoaders[$0.id]?.state ?? CollectionState() }
        // The list of courses itself counts when all of them are shown.
        let listStates = courseID == nil ? [model.account?.courses.state ?? CollectionState()] : []
        let failedCourses = zip(courses, courseStates).filter { Self.hasFailed($0.1) }.map(\.0)
        let status: UpdatesFeed.Status
        if listStates.contains(where: Self.hasFailed) || !failedCourses.isEmpty {
            status = .failed
        } else if (listStates + courseStates).contains(where: { $0.phase == .loading || $0.lastSuccess == nil }) {
            status = .loading
        } else {
            status = .current
        }
        return UpdatesFeed(posts: posts, status: status, failedCourses: failedCourses)
    }

    /// The one explicit retry: reads again whatever failed, and nothing else. Saved posts stay on
    /// screen until a read succeeds.
    func retry(using model: AppModel) async {
        let session = CollectionSession(model)
        guard loadedSession == session else { return }
        if Self.hasFailed(model.account?.courses.state ?? CollectionState()) { await model.account?.courses.refresh() }
        guard session.isCurrent(model) else { return }
        let active = Set((model.account?.courses.active ?? []).map(\.id))
        let failed = loaders.filter { active.contains($0.key) && Self.hasFailed($0.value.state) }
            .sorted { $0.key < $1.key }.map(\.value)
        await read(failed, using: model, session: session, refreshing: true)
    }

    /// A visit starts. A course whose read failed, or is still under way, starts over from its saved copy. This is not
    /// done as the page closes, because a refresh goes on after that and can still fail.
    func pageOpened() {
        guard loaders.contains(where: { $0.value.state.phase != .idle }) else { return }
        loaders = loaders.filter { $0.value.state.phase == .idle }
    }

    /// The page went away. The next visit looks at each post's files anew: they may have failed, or been read elsewhere.
    func pageClosed() { attachmentLoaders = [:] }

    /// One loader per post, kept while the page is open so a post scrolling back into view
    /// neither starts over nor reads again.
    func attachments(for bulletinID: Int) -> CollectionLoader<BulletinElement> {
        if let existing = attachmentLoaders[bulletinID] { return existing }
        let loader = CollectionLoader<BulletinElement>(.bulletinElements(bulletinId: bulletinID))
        attachmentLoaders[bulletinID] = loader
        return loader
    }

    /// Shows saved attachments, reads when due, and never reads again by itself after a failure.
    func loadAttachments(for bulletinID: Int, using model: AppModel) async {
        let loader = attachments(for: bulletinID)
        if case .failed = loader.state.phase {
            await loader.restore(using: model)
            return
        }
        await loader.load(using: model)
    }

    func retryAttachments(for bulletinID: Int, using model: AppModel) async {
        await attachments(for: bulletinID).refresh(using: model)
    }

    func load(using model: AppModel, refreshing: Bool = false) async {
        let session = CollectionSession(model)
        if loadedSession != session { attachmentLoaders = [:] }
        let courseIDs = (model.account?.courses.active ?? []).map(\.id)

        // Show all saved posts ahead of network reads, including courses later in the queue, and all at once: the page
        // is built again for each change to `loaders`.
        var saved: [Int: CollectionLoader<Bulletin>] = [:]
        for id in courseIDs {
            guard session.isCurrent(model) else { return }
            let loader = CollectionLoader<Bulletin>(.bulletins(courseId: id))
            await loader.restore(using: model)
            saved[id] = loader
        }
        guard session.isCurrent(model) else { return }
        let shown = loadedSession == session ? loaders : [:]
        let next = saved.merging(shown.filter { id, loader in
            saved[id].map { Self.isAsNew(loader.state, as: $0.state) } ?? false
        }) { _, kept in kept }
        if loadedSession != session || next.count != shown.count || next.contains(where: { shown[$0.key] !== $0.value }) {
            loadedSession = session
            loaders = next
        }

        await read(courseIDs.compactMap { next[$0] }, using: model, session: session, refreshing: refreshing)
    }

    /// Whether what is shown can stay. A course's own page can have saved a newer copy since. A failed read stays, with
    /// its Retry: the saved copy is the one it failed to renew.
    private static func isAsNew(_ shown: CollectionState, as saved: CollectionState) -> Bool {
        shown.phase == .loading || (shown.lastSuccess ?? .distantPast) >= (saved.lastSuccess ?? .distantPast)
    }

    private func read(
        _ loaders: [CollectionLoader<Bulletin>], using model: AppModel, session: CollectionSession, refreshing: Bool
    ) async {
        let batchSize = 6
        for offset in stride(from: 0, to: loaders.count, by: batchSize) {
            guard session.isCurrent(model) else { return }
            await withTaskGroup(of: Void.self) { group in
                for loader in loaders.dropFirst(offset).prefix(batchSize) {
                    group.addTask {
                        guard await session.isCurrent(model) else { return }
                        if refreshing {
                            await loader.refresh(using: model)
                        } else {
                            await loader.load(using: model)
                        }
                    }
                }
            }
        }
    }
}

enum UpdatesFeedTime {
    static func label(for date: Date, now: Date, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        if let ago = ago(date, now: now, locale: locale) { return ago }

        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(format.hour().minute())
        }
        return date.formatted(format.month(.abbreviated).day().namingYear(of: date, now: now, calendar: calendar))
    }

    /// How long ago, for what is under ten hours old: "3 hours ago", or "3 hr ago" with short units. Nil for the rest.
    static func ago(_ date: Date, now: Date, locale: Locale, units: RelativeDateTimeFormatter.UnitsStyle = .full) -> String? {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 0, seconds < 36_000 else { return nil }
        let relative = RelativeDateTimeFormatter()
        relative.locale = locale
        relative.unitsStyle = units
        if seconds < 60 {
            relative.dateTimeStyle = .named
            return relative.localizedString(from: DateComponents(second: 0))
        }
        relative.dateTimeStyle = .numeric
        return relative.localizedString(from: seconds < 3600
            ? DateComponents(minute: -Int(seconds / 60))
            : DateComponents(hour: -Int(seconds / 3600)))
    }

    /// The whole date and time, for the tooltip of a shorter one.
    static func exact(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }
}
