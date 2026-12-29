import Foundation
import LaerCore
import PDFKit
import Testing
@testable import Laer

/// What Home puts forward in the exams. The names follow the shapes teachers use on real courses.
@MainActor
struct StudyDeskSpecTests {
    private let now = CoursePlanFixture.date("2026-12-22T12:00:00Z")
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func lecture(_ number: Int, _ files: [String]) -> PlanPreview {
        CoursePlanFixture.plan(number, "Lecture \(number) - Subject \(number)", start: "2026-10-\(10 + number)T10:00:00Z",
                               stop: "2026-10-\(10 + number)T12:00:00Z", files: files)
    }

    private var lectures: [PlanPreview] {
        [
            lecture(1, ["Lecture 1.pdf", "Problem Set 1 Answers.pdf", "Problem Set 1.pdf"]),
            lecture(2, ["Lecture 2 v2.pdf", "Problem Set 2.pdf", "Problem Set 2 Answers.pdf"]),
            lecture(3, ["Quiz Lecture 3.pdf", "Lecture_3.pdf", "Problem Set 3 Answers.pdf", "Problem Set 3.pdf"]),
            lecture(4, ["Lecture 4.pdf"]),
        ]
    }

    private func loose(_ id: Int, _ title: String) -> Resource {
        Resource(elementId: id, elementType: "LearningToolElement", title: title, courseId: 1)
    }

    private func open(_ title: String, in plans: [PlanPreview], hoursAgo: Double) throws -> RecentFile {
        let element = try #require(plans.flatMap { $0.elements ?? [] }.first { $0.title == title })
        return RecentFile(resource: Resource(planElement: element, courseId: 1), openedAt: now.addingTimeInterval(-hoursAgo * 3600))
    }

    private func desk(_ plans: [PlanPreview], loose: [Resource] = [], opens: [RecentFile] = [], openedBefore: [String] = [],
                      positions: [String: StudyLog.Position] = [:]) -> StudyDesk {
        .make(.init(courseId: 1, plans: plans, loose: loose, opens: opens, openedBefore: openedBefore, positions: positions),
              now: now, calendar: calendar)
    }

    private func names(_ desk: StudyDesk) -> [String] {
        desk.next.map {
            switch $0.target {
            case .file(let file): file.resource.title
            case .plan(let plan): plan.name ?? ""
            }
        }
    }

    /// A lecture is named beside its file by what the file's own name leaves out.
    @Test(arguments: [("Lecture 13 - Tides", 2, "Tides"), ("Forelæsning 4: Øjet", 2, "Øjet"),
                      ("Uge 7 (Hjernen)", 2, "Hjernen)"), ("Lecture 13", 2, nil)] as [(String, Int, String?)])
    func aNameGoesOnAfterItsFirstWords(name: String, count: Int, rest: String?) {
        #expect(FileTitle.rest(of: name, after: count) == rest)
    }

    // MARK: The next thing

    @Test(arguments: [
        ("Lecture 2 v2.pdf", "Lecture_3.pdf"),
        ("Problem Set 2.pdf", "Problem Set 3.pdf"),
        ("Problem Set 2 Answers.pdf", "Problem Set 3.pdf"),
    ])
    func theNextFileOfTheSameSeriesComesFirst(read: String, next: String) throws {
        let desk = desk(lectures, opens: [try open(read, in: lectures, hoursAgo: 1)])
        guard case .lecture(let plan, let file)? = desk.lead else { Issue.record("no lecture"); return }
        #expect(plan.planId == 2)
        #expect(file.resource.title == read)
        #expect(names(desk).first == next)
        #expect(desk.next.first?.reason == .following)
        #expect(!names(desk).contains("Problem Set 2.pdf"), "the card already lists its lecture's files")
    }

    /// A file for the whole course is only worth a guess once the student keeps going to such files.
    @Test func habitsBringInWhatThisStudentDoes() throws {
        let notes = loose(901, "Formula notes.pdf")
        let last = try open("Lecture 1.pdf", in: lectures, hoursAgo: 1)
        #expect(!names(desk(lectures, loose: [notes], opens: [last])).contains("Formula notes.pdf"))
        // Every sitting so far went from the lecture to the notes for the whole course.
        let sittings = (1...6).flatMap { index in
            [RecentFile(resource: last.resource, openedAt: now.addingTimeInterval(-Double(index) * 90_000 - 600)),
             RecentFile(resource: loose(700 + index, "Notes \(index * 3).pdf"), openedAt: now.addingTimeInterval(-Double(index) * 90_000))]
        }.sorted { $0.openedAt < $1.openedAt }
        #expect(names(desk(lectures, loose: [notes], opens: sittings + [last])).contains("Formula notes.pdf"))
    }

    /// Left in the middle, a reading is worth going back to; read to its end, or weeks ago, it is not.
    @Test(arguments: [(page: 11, hoursAgo: 30.0, isOffered: true), (page: 29, hoursAgo: 30, isOffered: false),
                      (page: 11, hoursAgo: 700, isOffered: false)])
    func aReadingLeftInTheMiddleIsOffered(page: Int, hoursAgo: Double, isOffered: Bool) throws {
        let earlier = try open("Lecture 4.pdf", in: lectures, hoursAgo: hoursAgo)
        let desk = desk(lectures, opens: [earlier, try open("Quiz Lecture 3.pdf", in: lectures, hoursAgo: 1)],
                        positions: [earlier.id: .init(page: page, pageCount: 30, at: earlier.openedAt)])
        #expect(desk.next.contains { $0.reason == .unfinished(page: page, of: 30) } == isOffered)
    }

    @Test func aSessionStillToComeIsNamedBeforeAnythingElse() throws {
        let plans = lectures + [CoursePlanFixture.plan(9, "Questions before the exam", start: "2027-01-08T10:00:00Z")]
        let desk = desk(plans, opens: [try open("Lecture 1.pdf", in: lectures, hoursAgo: 1)])
        #expect(names(desk).first == "Questions before the exam")
    }

    /// With nothing to go by, Laer guesses nothing: every lecture in order says more than an arbitrary one.
    @Test func aCourseNeverOpenedShowsItsLecturesAndNoGuess() {
        let desk = desk(lectures)
        #expect(desk.lead == nil)
        #expect(desk.next.isEmpty)
        #expect(desk.lectures.map(\.planId) == [1, 2, 3, 4])
        let undated = self.desk([CoursePlanFixture.plan(5, "Readings", files: ["Reading.pdf"])])
        #expect(undated.lectures.map(\.planId) == [5], "files in a plan with no date are still the course's")
    }

    /// Files opened before Laer kept dates still say where the student was.
    @Test func filesOpenedDuringTeachingSayWhereTheStudentWas() throws {
        let read = try open("Lecture_3.pdf", in: lectures, hoursAgo: 0).id
        guard case .lecture(let plan, _)? = desk(lectures, openedBefore: [read, "LearningToolElement-1"]).lead else {
            Issue.record("no lecture"); return
        }
        #expect(plan.planId == 3)
    }

    /// Some teachers put every file at the top of Resources and none in the plans.
    @Test func aCourseWithOnlyLooseFilesGoesOnInItsSeries() {
        let slides = (1...8).map { loose($0, "PP slides lecture \($0) 2026.pptx") }
        let files = slides.reversed() + [loose(50, "Autumn 2026 examination syllabus v2.pdf"), loose(51, "Reading.pdf")]
        let read = RecentFile(resource: slides[3], openedAt: now)
        let desk = desk([CoursePlanFixture.plan(1, "Consultations", start: "2026-10-01T10:00:00Z")], loose: Array(files), opens: [read])
        guard case .files(let shown, let current)? = desk.lead else { Issue.record("no files"); return }
        #expect(current.id == slides[3].id)
        #expect(shown.map(\.id) == [slides[2].id, slides[3].id, slides[4].id])
        #expect(desk.guide?.resource.title == "Autumn 2026 examination syllabus v2.pdf")
        #expect(desk.shelf.count == 9, "the guide has a place of its own")
        #expect(desk.examSets.isEmpty)
    }

    // MARK: Exam sets

    @Test func examSetsStandWithTheirAnswersNewestFirst() throws {
        let plans = lectures + [
            CoursePlanFixture.plan(20, "Review", start: "2026-11-20T10:00:00Z", files: [
                "June 2025.pdf", "June 2025 Resit.pdf", "June 2025 Answers.pdf", "Methods Exam 2024 October AK.pdf", "Methods Exam 2024 October.pdf",
                "Example, Cities at Night, Journal 12, May-June 2014.pdf",
            ]),
            CoursePlanFixture.plan(21, "Old exams", files: ["June 2025.pdf", "August 2025.pdf"]),
        ]
        let sets = desk(plans, loose: [loose(900, "June 2026 Part B AK.pdf"), loose(901, "Autumn 2026 exam syllabus.pdf")]).examSets
        #expect(sets.map(\.file.resource.title) == [
            "June 2026 Part B AK.pdf", "August 2025.pdf", "June 2025.pdf", "June 2025 Resit.pdf", "Methods Exam 2024 October.pdf",
        ])
        #expect(sets.map(\.answers?.resource.title) == [nil, nil, "June 2025 Answers.pdf", nil, "Methods Exam 2024 October AK.pdf"],
                "a resit is a paper of its own, not the answers")
        #expect(sets.map(\.isAnswers) == [true, false, false, false, false], "answers without their paper say so")
        let bare = desk([CoursePlanFixture.plan(22, "Old exams", files: ["Exam answers.pdf", "Exam.pdf"])]).examSets
        #expect(bare.map(\.isAnswers) == [true, false], "also when little else is in the name")

        // Read from the plan that collects them, the card lists that plan. The list keeps the others, and the paper
        // whose answers lie in another plan.
        let reading = try desk(plans, opens: [open("August 2025.pdf", in: plans, hoursAgo: 1)])
        #expect(reading.examSets.map(\.file.resource.title) == ["June 2025.pdf", "June 2025 Resit.pdf", "Methods Exam 2024 October.pdf"])
    }

    /// A loose paper stands in the card with its answers beside it, and two papers in a week put the old exams first.
    @Test func workingThroughOldExamsBringsThemForward() {
        let papers = [loose(1, "Exam 2023.pdf"), loose(2, "Exam 2023 Solutions.pdf"), loose(3, "Exam 2024.pdf"), loose(4, "Exam 2025.pdf")]
        func read(_ index: Int, _ hours: Double) -> RecentFile {
            RecentFile(resource: papers[index], openedAt: now.addingTimeInterval(-hours * 3600))
        }
        #expect(!desk(lectures, loose: papers, opens: [read(0, 2)]).isPractising)
        let desk = desk(lectures, loose: papers, opens: [read(2, 30), read(0, 2)])
        #expect(desk.isPractising)
        guard case .files(let shown, _)? = desk.lead else { Issue.record("no files"); return }
        #expect(shown.map(\.resource.title) == ["Exam 2023.pdf", "Exam 2023 Solutions.pdf"])
    }

    @Test func aFileNumberTooLargeToCountIsNoSeries() {
        let largest = FileTitle("Lecture \(Int.max).pdf")
        #expect(largest.distance(toNext: FileTitle("Lecture 2.pdf")) == nil)
    }

    // MARK: The log

    @Test func theLogKeepsEachSittingAndTheExamsDate() throws {
        let file = loose(1, "Lecture 1.pdf"), other = loose(2, "Lecture 2.pdf")
        var log = StudyLog()
        log.opened(file, at: now.addingTimeInterval(-90_000))
        log.opened(file, at: now.addingTimeInterval(-89_000))
        log.opened(other, at: now.addingTimeInterval(-88_000))
        log.opened(file, at: now)
        #expect(log.opens.map(\.id) == [file.id, other.id, file.id], "turning back to the file in front is the same sitting")
        var week = StudyLog()
        for day in [3.0, 2, 1] { week.opened(file, at: now.addingTimeInterval(-day * 86_400)) }
        #expect(week.opens.count == 3, "a file read every day was read on several days")
        log.read(file.id, page: 13, of: 52, at: now)
        log.examDays[1] = StudyLog.Day(now, calendar: calendar)
        let saved = try JSONDecoder().decode(StudyLog.self, from: JSONEncoder().encode(log))
        #expect(saved == log)
        var elsewhere = calendar
        elsewhere.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let day = try #require(saved.examDays[1]?.date(in: elsewhere))
        #expect(elsewhere.component(.day, from: day) == 22, "an exam keeps its date in another time zone")
        // The Mac may count its years another way, now or later.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        #expect(StudyLog.Day(now, calendar: buddhist) == StudyLog.Day(now, calendar: calendar))
        #expect(saved.examDays[1]?.date(in: buddhist) == saved.examDays[1]?.date(in: calendar))
    }

    /// The page beside the lecture changes with the file read last. One still being drawn for the file before must not
    /// take its place when it finishes later.
    @Test func aPageNoLongerWantedNeverReplacesTheOneShown() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        let document = PDFDocument()
        for index in 0..<3 {
            let sheet = NSImage(size: CGSize(width: 60, height: 80), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
            document.insert(try #require(PDFPage(image: sheet)), at: index)
        }
        try #require(document.write(to: file))
        defer { try? FileManager.default.removeItem(at: file) }
        let size = CGSize(width: 60, height: 80)
        try #require(await NewHomeResumeCover.page(2, of: file, fitting: size, scale: 1) != nil)
        let earlier = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await NewHomeResumeCover.page(1, of: file, fitting: size, scale: 1)
        }
        #expect(await earlier.value == nil)
        #expect(NewHomeResumeCover.ready(file, index: 2) != nil)
    }

    @Test func aFileIsFoundInItsPlanByKindAsWellAsNumber() throws {
        let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(#"""
        {"id": 1, "planId": 1, "elements": [{"id": 7, "title": "Quiz", "type": "Discussion"}, {"id": 7, "title": "Slides", "type": "LearningToolElement"}]}
        """#.utf8))
        let slides = Resource(planElement: try #require(plan.elements?.last), courseId: 1)
        #expect(StudyDesk.File(slides, plan: plan).planElement?.title == "Slides")
    }

    /// One damaged entry costs only itself: the exam dates were set by hand. A page past a file's end is no place.
    @Test func examDatesOutliveADamagedLog() throws {
        var log = StudyLog()
        log.examDays = [7: StudyLog.Day(now, calendar: calendar), 8: StudyLog.Day(now, calendar: calendar)]
        log.positions = ["a": .init(page: 3, pageCount: 9, at: now), "b": .init(page: .max, pageCount: .min, at: now)]
        #expect(try JSONDecoder().decode(StudyLog.self, from: JSONEncoder().encode(log)).positions.map(\.key) == ["a"])
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(log)) as? [String: Any])
        saved["opens"] = [["moved": 1]]
        var days = try #require(saved["examDays"] as? [String: Any])
        days["8"] = ["year": "soon"]
        days["next"] = days["7"]
        saved["examDays"] = days
        let data = try JSONSerialization.data(withJSONObject: saved)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(StudyLog.self, from: data) }
        let salvaged = StudyLog.salvaged(from: data)
        #expect(salvaged.examDays == [7: StudyLog.Day(now, calendar: calendar)])
        #expect(salvaged.positions.map(\.key) == ["a"])
    }

    // MARK: The course

    @Test func theCourseFollowsTheReadingUntilAnExamIsNear() {
        let courses = [1, 2, 3].map { Course(courseId: $0, title: "Course \($0)") }
        func likely(_ exams: [Int: Double], read: [(course: Int, daysAgo: Double)]) -> Int? {
            let today = calendar.startOfDay(for: now)
            return StudyDesk.likelyCourse(
                courses,
                opens: read.map { entry in
                    RecentFile(resource: Resource(elementId: entry.course, elementType: "Note", title: "a", courseId: entry.course),
                               openedAt: now.addingTimeInterval(-entry.daysAgo * 86_400))
                },
                exams: exams.mapValues { today.addingTimeInterval($0 * 86_400) }, plans: [:], now: now, calendar: calendar)
        }
        #expect(likely([:], read: [(1, 9), (2, 1)]) == 2)
        #expect(likely([1: 14, 2: 20], read: [(2, 1)]) == 2, "an exam two weeks off does not pull them away")
        #expect(likely([1: 1, 2: 20], read: [(2, 1)]) == 1, "tomorrow's exam does")
        #expect(likely([1: 0, 2: 6], read: [(1, 0.5)]) == 1, "it stays theirs on the day")
        #expect(likely([1: -1, 2: 6], read: [(1, 0.5)]) == 2, "once it is over, the next exam takes its place")
        #expect(StudyDesk.ordered(courses, exams: [1: now.addingTimeInterval(-3 * 86_400), 3: now.addingTimeInterval(86_400)],
                                  today: calendar.startOfDay(for: now)).map(\.courseId) == [3, 2, 1])
    }
}
