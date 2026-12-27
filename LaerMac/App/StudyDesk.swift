import Foundation
import LaerCore

/// One course laid out for the exams: what the student was reading, what they most likely want next, the exam sets
/// to practise on, and every lecture in the order taught. Everything is worked out on this Mac from the course's plans and files, the files the
/// student opened and the way they usually go on from one to the next.
struct StudyDesk: Equatable {
    /// A file of the course and the plan it belongs to; nil for one that only lies in Resources.
    struct File: Hashable, Identifiable {
        var resource: Resource
        var plan: PlanPreview?
        var title: FileTitle

        init(_ resource: Resource, plan: PlanPreview? = nil) {
            self.resource = resource
            self.plan = plan
            title = FileTitle(resource.title)
        }

        var id: String { resource.id }

        /// The file as its plan lists it. Another kind of element may carry the same number.
        var planElement: PlanPreview.Element? {
            plan?.elements?.first { Resource(planElement: $0, courseId: resource.courseId).id == resource.id }
        }
    }

    enum Lead: Equatable {
        /// A lecture and the file of it read last.
        case lecture(PlanPreview, File)
        /// A file outside the plans, with its answers and its neighbours in the same series.
        case files([File], current: File)
    }

    struct Suggestion: Equatable, Identifiable {
        enum Target: Equatable { case file(File), plan(PlanPreview) }

        enum Reason: Equatable {
            /// A session still to come.
            case ahead(Date)
            /// The next file in the series the student is reading.
            case following
            /// The next lecture in the order it was taught.
            case nextLecture
            /// Left somewhere in the middle; zero-based.
            case unfinished(page: Int, of: Int)
            /// Read on several days.
            case often
            /// Not tied to a lecture, and this student keeps going back to such files.
            case wholeCourse
        }

        let target: Target
        let reason: Reason
        let courseId: Int

        var id: String {
            switch target {
            case .file(let file): "file/\(file.id)"
            case .plan(let plan): "plan/\(plan.planId)"
            }
        }
    }

    struct ExamSet: Equatable, Identifiable {
        let file: File
        let answers: File?
        /// The file is answers to a paper the course does not have.
        var isAnswers = false
        var id: String { file.id }
    }

    var lead: Lead?
    var next: [Suggestion] = []
    var examSets: [ExamSet] = []
    /// The student is working through old exams, so those come first.
    var isPractising = false
    /// The list of what the exam covers.
    var guide: File?
    /// Lectures held so far that have files, in order, then the plans with files and no date.
    var lectures: [PlanPreview] = []
    /// What lies at the top of Resources, for a course whose plans hold no files.
    var shelf: [Resource] = []

    /// A guess earns its place or is left out: everything else in the course is one click away below it.
    static let nextLimit = 4

    // MARK: - The course

    /// Exams soonest first, then courses with no date in the order given, then those whose exam is over.
    static func ordered(_ courses: [Course], exams: [Int: Date], today: Date) -> [Course] {
        func rank(_ course: Course) -> (Int, Date) {
            guard let exam = exams[course.courseId] else { return (1, .distantPast) }
            return exam < today ? (2, exam) : (0, exam)
        }
        return courses.enumerated().sorted {
            let (a, b) = (rank($0.element), rank($1.element))
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    /// The course the student is most likely here for. What they read lately counts most, halving every three days,
    /// until an exam is a day or two off, and for less after weeks away; a course whose exam is over steps back.
    static func likelyCourse(_ courses: [Course], opens: [RecentFile], exams: [Int: Date],
                             plans: [Int: [PlanPreview]], now: Date, calendar: Calendar) -> Int? {
        let day: TimeInterval = 86_400
        let today = calendar.startOfDay(for: now)
        var reading: [Int: Double] = [:]
        for open in opens {
            guard let course = open.resource.courseId else { continue }
            reading[course, default: 0] += pow(0.5, max(0, now.timeIntervalSince(open.openedAt)) / (3 * day))
        }
        let total = reading.values.reduce(0, +)
        func score(_ course: Course) -> Double {
            let share = (reading[course.courseId] ?? 0) / (total + 0.25)
            guard let exam = exams[course.courseId] else { return share }
            guard exam >= today else { return share * 0.05 - 1 }
            return share + 2 * exp(-exam.timeIntervalSince(today) / day / 4)
        }
        func lastHeld(_ course: Course) -> Date {
            (plans[course.courseId] ?? []).compactMap { realDate($0.start) }.filter { $0 <= now }.max() ?? .distantPast
        }
        return courses.max { a, b in
            let (first, second) = (score(a), score(b))
            return first == second ? lastHeld(a) < lastHeld(b) : first < second
        }?.courseId
    }

    // MARK: - The desk

    /// What the desk is made from. Home redraws every minute and on every small change; the desk is worked out again
    /// only when this has changed.
    struct Source: Equatable {
        var courseId: Int
        var plans: [PlanPreview]
        /// What lies at the top of the course's Resources.
        var loose: [Resource]
        /// Every open on record, oldest first, in any course.
        var opens: [RecentFile]
        /// IDs opened before opens had dates, oldest first.
        var openedBefore: [String] = []
        /// The page reading stopped on, by file ID.
        var positions: [String: StudyLog.Position] = [:]
        /// The next session in any course, said whichever course is showing.
        var upcoming: UpcomingLecture?
        /// Time passes too: the desk is made again every hour.
        var hour = 0
    }

    static func make(_ source: Source, now: Date, calendar: Calendar) -> StudyDesk {
        let courseId = source.courseId, opens = source.opens
        let course = Contents(courseId: courseId, plans: source.plans, loose: source.loose, now: now)
        var desk = StudyDesk()
        desk.examSets = course.examSets
        desk.guide = course.guide
        desk.lectures = course.taught + course.undated
        let practised = Set(desk.examSets.flatMap { [$0.file.id, $0.answers?.id].compactMap { $0 } })
        let here = opens.filter { $0.resource.courseId == courseId }
        let last = here.last.map { course.files[$0.id] ?? File($0.resource) }
            ?? source.openedBefore.last { course.files[$0] != nil }.flatMap { course.files[$0] }

        // What the card shows is one click away already, so nothing repeats it, also when it was uploaded twice.
        var inCard: [File] = []
        if let last, let plan = last.plan {
            inCard = course.files(of: plan)
            desk.lead = .lecture(plan, last)
        } else if let last {
            inCard = course.series(around: last)
            desk.lead = .files(inCard, current: last)
        }
        let shown = practised.union(inCard.map(\.id))
        let titles = Set(inCard.map(\.title))
        // A set stays listed while the card lacks its answers.
        desk.examSets.removeAll { set in
            titles.contains(set.file.title) && (set.answers.map { titles.contains($0.title) } ?? true)
        }
        let readings = Dictionary(grouping: here, by: \.id).compactMap { id, opens -> (file: File, days: Int, at: Date)? in
            guard let at = opens.map(\.openedAt).max(), let open = opens.first else { return nil }
            return (course.files[id] ?? File(open.resource), Set(opens.map { calendar.startOfDay(for: $0.openedAt) }).count, at)
        }.sorted { $0.at > $1.at }
        let recent = readings.prefix { now.timeIntervalSince($0.at) < 7 * 86_400 }.map(\.file.id)
        let papers = recent.prefix(5).filter(practised.contains).count
        desk.isPractising = papers >= 2 && papers * 2 >= min(recent.count, 5)
        if desk.lectures.isEmpty {
            let listed = practised.union([course.guide?.id].compactMap { $0 })
            desk.shelf = source.loose.filter { !listed.contains($0.id) }
        }

        var ranking = Ranking(habits: habits(opens, in: course, now: now))
        func offer(_ target: Suggestion.Target, _ reason: Suggestion.Reason) {
            let suggestion = Suggestion(target: target, reason: reason, courseId: courseId)
            if case .file(let file) = target, shown.contains(file.id) { return }
            ranking.add(suggestion)
        }

        if let upcoming = source.upcoming, upcoming.course.courseId != courseId, let start = realDate(upcoming.start) {
            ranking.add(Suggestion(target: .plan(upcoming.plan), reason: .ahead(start), courseId: upcoming.course.courseId))
        }
        for plan in course.ahead.prefix(2) {
            if let start = plan.heldAt { offer(.plan(plan), .ahead(start)) }
        }
        let following = last.flatMap(course.following)
        if let following { offer(.file(following), .following) }
        if let index = course.index(of: last?.plan), let plan = course.taught.dropFirst(index + 1).first {
            // "Lecture 12.pdf" already stands for "Lecture 12: Tides".
            let isNamed = following.map { file in
                file.plan?.planId == plan.planId && FileTitle.words(in: plan.name ?? "").starts(with: file.title.words)
            } ?? false
            if !isNamed { offer(.plan(plan), .nextLecture) }
        }
        for reading in readings where now.timeIntervalSince(reading.at) < 21 * 86_400 {
            guard let stop = source.positions[reading.file.id], stop.page > 0, stop.page < stop.pageCount - 1 else { continue }
            offer(.file(reading.file), .unfinished(page: stop.page, of: stop.pageCount))
        }
        for reading in readings.filter({ $0.days > 1 }).sorted(by: { ($0.days, $0.at) > ($1.days, $1.at) }) {
            offer(.file(reading.file), .often)
        }
        for file in course.wide { offer(.file(file), .wholeCourse) }
        desk.next = ranking.best(nextLimit)
        return desk
    }

    // MARK: - Habits

    private enum Step: Hashable { case ahead, following, nextLecture, wholeCourse, again }

    private static func step(_ reason: Suggestion.Reason) -> Step {
        switch reason {
        case .ahead: .ahead
        case .following: .following
        case .nextLecture: .nextLecture
        case .wholeCourse: .wholeCourse
        case .unfinished, .often: .again
        }
    }

    /// How this student has gone on from one file to the next, newer steps counting more. A step in the same lecture
    /// says nothing here, since the card lists those files.
    private static func habits(_ opens: [RecentFile], in course: Contents, now: Date) -> [Step: Double] {
        var habits: [Step: Double] = [:]
        var seen: Set<String> = []
        var previous: (file: File, at: Date)?
        for open in opens {
            let file = course.files[open.id] ?? File(open.resource)
            defer {
                seen.insert(open.id)
                previous = (file, open.openedAt)
            }
            guard let from = previous, from.file.resource.courseId == file.resource.courseId,
                  open.openedAt.timeIntervalSince(from.at) < 86_400 else { continue }
            let step: Step?
            if let plan = file.plan, plan.planId == from.file.plan?.planId {
                step = nil
            } else if from.file.title.distance(toNext: file.title) != nil {
                step = .following
            } else if seen.contains(open.id) {
                step = .again
            } else if let a = course.index(of: from.file.plan), let b = course.index(of: file.plan), b == a + 1 {
                step = .nextLecture
            } else if file.plan?.heldAt == nil {
                step = file.resource.courseId == course.courseId ? .wholeCourse : nil
            } else {
                step = nil
            }
            if let step { habits[step, default: 0] += pow(0.5, max(0, now.timeIntervalSince(open.openedAt)) / (14 * 86_400)) }
        }
        return habits
    }

    /// Suggestions by how likely their kind is for this student. The second and third of a kind count for less, so
    /// the list stays mixed, and what falls under `enough` is left out rather than filling a row.
    private struct Ranking {
        let habits: [Step: Double]
        private var found: [(suggestion: Suggestion, score: Double)] = []
        private var counts: [Step: Int] = [:]

        init(habits: [Step: Double]) { self.habits = habits }

        /// Before anything is known about the student.
        private static let usual: [Step: Double] = [
            .ahead: 12, .following: 4, .nextLecture: 3, .again: 2.4, .wholeCourse: 0,
        ]
        private static let enough = 1.4
        private static let repeats = [1, 0.62, 0.4]

        mutating func add(_ suggestion: Suggestion) {
            guard !found.contains(where: { $0.suggestion.id == suggestion.id }) else { return }
            let step = StudyDesk.step(suggestion.reason)
            let count = counts[step, default: 0]
            guard count < Self.repeats.count else { return }
            counts[step] = count + 1
            let score = ((Self.usual[step] ?? 0) + min(habits[step] ?? 0, 4)) * Self.repeats[count]
            if score >= Self.enough { found.append((suggestion, score)) }
        }

        func best(_ limit: Int) -> [Suggestion] {
            found.enumerated().sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }
                .prefix(limit).map(\.element.suggestion)
        }
    }
}

extension StudyDesk {
    /// A course's plans in the order taught, and its files with the plan each belongs to.
    private struct Contents {
        let courseId: Int
        /// Held lectures with files, in order.
        private(set) var taught: [PlanPreview] = []
        private(set) var ahead: [PlanPreview] = []
        private(set) var undated: [PlanPreview] = []
        private(set) var files: [String: File] = [:]
        private(set) var loose: [File] = []
        /// Files tied to no lecture: those of plans without a date, then the loose ones. Exam sets and guides are apart.
        private(set) var wide: [File] = []
        /// The newest one, and rather one for the whole course than one inside a lecture.
        private(set) var guide: File?
        private(set) var examSets: [ExamSet] = []
        private var byPlan: [Int: [File]] = [:]

        init(courseId: Int, plans: [PlanPreview], loose: [Resource], now: Date) {
            self.courseId = courseId
            var all: [File] = []
            for plan in plans {
                let files = plan.deskFiles.map { File(Resource(planElement: $0, courseId: courseId), plan: plan) }
                byPlan[plan.planId] = files
                all += files
            }
            let planned = Set(all.map(\.id))
            self.loose = loose.compactMap { resource in
                guard !planned.contains(resource.id), !resource.isFolder, Self.isFile(resource) else { return nil }
                var resource = resource
                resource.courseId = courseId
                return File(resource)
            }
            all += self.loose
            files = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            let dated = plans.compactMap { plan in plan.heldAt.map { (plan: plan, start: $0) } }
                .sorted { $0.start < $1.start }
            taught = dated.filter { $0.start <= now && byPlan[$0.plan.planId]?.isEmpty == false }.map(\.plan)
            ahead = dated.filter { $0.start > now }.map(\.plan)
            examSets = Self.examSets(all.filter { $0.title.isExamSet && Self.isFile($0.resource) })
            undated = plans.filter { $0.heldAt == nil && byPlan[$0.planId]?.isEmpty == false }
            let general = undated.flatMap { byPlan[$0.planId] ?? [] }.filter { Self.isFile($0.resource) } + self.loose
            func newest(_ files: [File]) -> File? {
                files.filter { $0.title.isGuide && Self.isFile($0.resource) }.reversed().max { $0.title.examOrder < $1.title.examOrder }
            }
            guide = newest(general) ?? newest(all)
            wide = general.filter { !$0.title.isExamSet && !$0.title.isGuide }
            // Where most files are loose, being loose says nothing about them.
            if wide.count > 6 { wide = [] }
        }

        func files(of plan: PlanPreview) -> [File] { byPlan[plan.planId] ?? [] }

        func index(of plan: PlanPreview?) -> Int? { plan.flatMap { plan in taught.firstIndex { $0.planId == plan.planId } } }

        /// The next file of the series `file` belongs to. From an answer sheet it is the next set of questions, not
        /// its answers.
        func following(_ file: File) -> File? {
            let own = file.plan.map(files(of:)) ?? loose
            let source = own.first { file.title.isCompanion(of: $0.title) } ?? file
            let pool = index(of: file.plan).map { taught[($0 + 1)...].prefix(3).flatMap(files(of:)) } ?? loose
            return pool.compactMap { next in source.title.distance(toNext: next.title).map { (next, $0) } }
                .min { $0.1 < $1.1 }?.0
        }

        /// A loose file between the ones before and after it in its series, its answers right after it.
        func series(around file: File) -> [File] {
            let paper = loose.first { file.title.isCompanion(of: $0.title) } ?? file
            let answers = loose.first { $0.title.isCompanion(of: paper.title) }
            let before = loose.compactMap { other in other.title.distance(toNext: paper.title).map { (other, $0) } }
                .min { $0.1 < $1.1 }?.0
            var seen: Set<String> = []
            return [before, paper, answers, file, following(file)].compactMap { $0 }.filter { seen.insert($0.id).inserted }
        }

        private static func isFile(_ resource: Resource) -> Bool {
            let file = FileOpen.Classification(resource)
            return file.opensAsFile && file.showsFileActions
        }

        /// One row per set, newest first, its answers beside it. The same file is often uploaded twice.
        private static func examSets(_ files: [File]) -> [ExamSet] {
            var seen: Set<FileTitle> = []
            let files = files.filter { seen.insert($0.title).inserted }
            var answers: [FileTitle: File] = [:]
            var sheets: Set<FileTitle> = []
            for file in files {
                guard let paper = file.title.questions.first(where: seen.contains) else { continue }
                sheets.insert(file.title)
                if answers[paper] == nil { answers[paper] = file }
            }
            return files.filter { !sheets.contains($0.title) }
                .map { ExamSet(file: $0, answers: answers[$0.title], isAnswers: !$0.title.questions.isEmpty) }
                .enumerated()
                .sorted { ($1.element.file.title.examOrder, $0.offset) < ($0.element.file.title.examOrder, $1.offset) }
                .map(\.element)
        }
    }
}

extension PlanPreview {
    /// The files of its own that the desk can open.
    var deskFiles: [Element] { (elements ?? []).filter { $0.isFolder != true && $0.id > 0 } }
    /// The day it was held, or will be.
    var heldAt: Date? { realDate(start ?? stop) }
}
