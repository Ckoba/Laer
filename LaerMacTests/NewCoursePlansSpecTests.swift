import Foundation
import LaerCore
import Testing
@testable import Laer

/// Hand-written plans in the shapes real courses have (untitled, cancelled, undated, all-day, the same
/// slot twice, many elements, duplicate names). Synthetic text, host `example.itslearning.com`.
enum CoursePlanFixture {
    static let now = date("2026-10-24T12:00:00Z")

    static func date(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

    static func plan(
        _ id: Int, _ title: String?, start: String? = nil, stop: String? = nil, topic: (Int, String)? = nil,
        note: String? = nil, files: [String] = []
    ) -> PlanPreview {
        var record: [String: Any] = ["id": id, "courseId": 1]
        if let title { record["title"] = title }
        if let start { record["start"] = start }
        if let stop { record["stop"] = stop }
        if let note { record["displayDescription"] = note }
        if let topic { record["topic"] = ["id": topic.0, "name": topic.1] }
        if !files.isEmpty {
            record["elements"] = files.enumerated().map { index, name in
                ["id": id * 100 + index, "title": name, "isResource": true] as [String: Any]
            }
        }
        let data = try! JSONSerialization.data(withJSONObject: record)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(PlanPreview.self, from: data)
    }

    /// Two topics around "now" (24 Oct 2026), a topic listed out of date order, and the awkward shapes.
    static var course: [PlanPreview] {
        [
            plan(1, "About the course", note: "Teaching plan and exam form.", files: ["Course overview.pdf"]),
            plan(2, "Old exams", files: ["Exam 2024.pdf", "Exam 2024 solutions.pdf"]),
            plan(3, "Video lectures", note: "https://example.itslearning.com/videos/one"),
            plan(10, "", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z", topic: (1, "Markets"), files: ["L1 slides.pptx"]),
            plan(11, "Lecture 2 -  Trade, tariffs and welfare ", start: "2026-09-08T08:00:00Z", stop: "2026-09-08T10:00:00Z",
                 topic: (1, "Markets"), files: ["Slides.pdf", "Slides.pdf", "Exam sheet.pdf"]),
            plan(12, "CANCELED", start: "2026-09-15T08:00:00Z", stop: "2026-09-15T10:00:00Z", topic: (1, "Markets")),
            plan(13, "Reading day", start: "2026-09-22T00:01:00Z", stop: "2026-09-22T23:59:00Z", topic: (1, "Markets")),
            plan(14, "Exercise class A", start: "2026-10-20T12:00:00Z", stop: "2026-10-20T14:00:00Z", topic: (2, "Growth")),
            plan(15, "Exercise class B", start: "2026-10-20T12:00:00Z", stop: "2026-10-20T14:00:00Z", topic: (2, "Growth")),
            plan(20, "Session 7 (Politics):\n  The state as an economic actor", start: "2026-10-27T10:15:00Z",
                 stop: "2026-10-27T12:00:00Z", topic: (3, "States"), note: "Pick one case.", files: ["S7.pptx", "Evans 1995.pdf"]),
            plan(21, "Lecture 8: Interest groups", start: "2026-11-03T10:15:00Z", stop: "2026-11-03T12:00:00Z", topic: (3, "States"),
                 files: ["L8.pptx"]),
        ]
    }

    static func layout(
        _ plans: [PlanPreview]? = nil, topics: [LaerCore.Topic] = [], pinned: Set<Int> = [], query: String = ""
    ) -> NewCoursePlansLayout {
        NewCoursePlansLayout.make(
            plans: plans ?? course, topics: topics, now: now, pinned: pinned, query: query,
            timeZone: .gmt, locale: Locale(identifier: "en_US")
        )
    }
}

@Suite struct NewCoursePlansSpecTests {
    typealias F = CoursePlanFixture

    @Test func groupsPlansByTopicInDateOrderWhateverOrderTheCourseListsTopics() throws {
        let topics = try JSONDecoder().decode([LaerCore.Topic].self, from: Data(
            #"[{"TopicId":3,"TopicName":"States"},{"TopicId":2,"TopicName":"Growth"},{"TopicId":1,"TopicName":"Markets"}]"#.utf8
        ))
        let layout = F.layout(topics: topics)
        #expect(layout.sections.map(\.name) == ["Markets", "Growth", "States"])
        #expect(layout.sections[0].entries.map(\.id) == [10, 11, 12, 13])
    }

    @Test func undatedPlansComeFirstAndDatedOnesFollowInDateOrder() {
        let layout = F.layout()
        #expect(layout.undated.map(\.id) == [1, 2, 3])
        #expect(layout.entriesInOrder.map(\.id) == [1, 2, 3, 10, 11, 12, 13, 14, 15, 20, 21])
    }

    @Test func titlesStayAsWrittenAndOnlyStrayWhitespaceGoes() {
        let entries = F.layout().entriesInOrder
        #expect(entries.first { $0.id == 11 }?.title == "Lecture 2 - Trade, tariffs and welfare")
        #expect(entries.first { $0.id == 20 }?.title == "Session 7 (Politics):\nThe state as an economic actor")
        #expect(entries.first { $0.id == 20 }?.oneLineTitle == "Session 7 (Politics): The state as an economic actor")
    }

    @Test func realShapesSurvive() {
        let entries = F.layout().entriesInOrder
        let untitled = entries.first { $0.id == 10 }
        #expect(untitled?.title == "")
        #expect(untitled?.displayTitle == "Untitled plan")
        #expect(entries.first { $0.id == 12 }?.isCancelled == true)
        // A cancelled plan with nothing in it says nothing; an empty plan says so.
        #expect(entries.first { $0.id == 12 }?.showsEmptyLine == false)
        #expect(entries.first { $0.id == 13 }?.showsEmptyLine == true)
        // The same slot twice keeps both, in the order the site gave them.
        #expect(entries.filter { [14, 15].contains($0.id) }.map(\.id) == [14, 15])
        // Duplicate names in one plan are kept.
        #expect(entries.first { $0.id == 11 }?.elements.map(\.title) == ["Slides.pdf", "Slides.pdf", "Exam sheet.pdf"])
    }

    @Test func aNoteThatIsOnlyAWebAddressBecomesALinkNotText() {
        let video = F.layout().undated.first { $0.id == 3 }
        #expect(video?.note == "")
        #expect(video?.noteLink?.host() == "example.itslearning.com")
        #expect(video?.showsEmptyLine == false)
    }

    @Test func theNextPlanIsTheOneRaisedCard() {
        let layout = F.layout()
        #expect(layout.nextPlanID == 20)
        #expect(layout.entriesInOrder.first { $0.id == 20 }?.phase == .next)
        #expect(layout.entriesInOrder.first { $0.id == 15 }?.phase == .past)
        #expect(layout.entriesInOrder.first { $0.id == 21 }?.phase == .future)
        #expect(layout.entriesInOrder.first { $0.id == 1 }?.phase == .undated)
    }

    @Test func oneNowLineSitsBetweenTheTopicsWhenTodayFallsOnTheBoundary() {
        #expect(F.layout().now == .beforeSection("t3"))
    }

    @Test func nowLineSitsInsideATopicWhenTodayFallsInsideIt() {
        let plans = F.course.filter { ![20, 21].contains($0.planId) } + [
            F.plan(30, "Mid A", start: "2026-10-22T08:00:00Z", stop: "2026-10-22T10:00:00Z", topic: (2, "Growth")),
            F.plan(31, "Mid B", start: "2026-10-28T08:00:00Z", stop: "2026-10-28T10:00:00Z", topic: (2, "Growth")),
        ]
        let layout = F.layout(plans)
        let growth = layout.sections.first { $0.name == "Growth" }
        #expect(layout.now == .beforeEntry(sectionID: growth?.id ?? "", index: 3))
    }

    @Test func noNowLineWhenEverythingIsAhead() {
        let plans = [
            F.plan(1, "A", start: "2026-11-02T08:00:00Z", stop: "2026-11-02T10:00:00Z"),
            F.plan(2, "B", start: "2026-11-09T08:00:00Z", stop: "2026-11-09T10:00:00Z"),
        ]
        #expect(F.layout(plans).now == nil)
    }

    @Test func landingPutsThePlanBeforeTheNextOneAtTheTopSoTheNextCardIsBelowIt() {
        let layout = F.layout()
        #expect(layout.landingPlanID == 15)
    }

    @Test func landingIsTheNextPlanItselfWhenNothingPrecedesIt() {
        let plans = [
            F.plan(1, "First", start: "2026-10-30T08:00:00Z", stop: "2026-10-30T10:00:00Z"),
            F.plan(2, "Second", start: "2026-11-06T08:00:00Z", stop: "2026-11-06T10:00:00Z"),
        ]
        #expect(F.layout(plans).landingPlanID == 1)
    }

    @Test func landingIsTheLastPlanWhenEverythingHasPassed() {
        let plans = [
            F.plan(1, "Old", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z"),
            F.plan(2, "Older", start: "2026-09-08T08:00:00Z", stop: "2026-09-08T10:00:00Z"),
        ]
        #expect(F.layout(plans).landingPlanID == 2)
    }

    @Test func aTopicShowsTheSpanOfItsPlans() {
        let range = F.layout().sections.first { $0.name == "States" }?.range ?? ""
        #expect(range.contains("Oct 27"))
        #expect(range.contains("Nov 3"))
        #expect(F.layout().sections.first { $0.name == "Growth" }?.range == "Oct 20")
    }

    @Test func pinnedPlansAlsoStayInTheirTopic() {
        let layout = F.layout(pinned: [2, 21])
        #expect(layout.pinned.map(\.id) == [2, 21])
        #expect(layout.undated.map(\.id).contains(2))
        #expect(layout.sections.flatMap(\.entries).map(\.id).contains(21))
    }

    @Test func searchMatchesAtTheStartOfAWordOnly() {
        let hits = F.layout(query: "tra").entriesInOrder.map(\.id)
        #expect(hits == [11])
        // "rade" is inside "Trade", not the start of a word.
        #expect(F.layout(query: "rade").entriesInOrder.isEmpty)
        #expect(F.layout(query: "TRADE ta").entriesInOrder.map(\.id) == [11])
    }

    @Test func searchKeepsAPlanWhenItsTitleMatchesAndOnlyMatchingFilesOtherwise() {
        let byTitle = F.layout(query: "lecture 2").entriesInOrder.first
        #expect(byTitle?.elements.count == 3)
        let byFile = F.layout(query: "evans").entriesInOrder
        #expect(byFile.map(\.id) == [20])
        #expect(byFile.first?.elements.map(\.title) == ["Evans 1995.pdf"])
    }

    @Test func examDoesNotMatchExample() {
        #expect(NewCourseText.matches("Example sheet", words: ["exam"]) == false)
        #expect(NewCourseText.matches("Exam 2024", words: ["exam"]))
        // A web address is not text to search.
        #expect(NewCourseText.matches("https://example.itslearning.com/videos", words: ["videos"]) == false)
    }

    @Test func searchIgnoresCaseAndAccents() {
        #expect(NewCourseText.matches("Café économique", words: NewCourseText.words("CAFE econ")))
    }

    @Test func searchingHasNoNowLineAndNoLandingPlan() {
        let layout = F.layout(query: "evans")
        #expect(layout.now == nil)
        #expect(layout.landingPlanID == nil)
    }

    @Test func noMatchesLeavesAnEmptyLayout() {
        #expect(F.layout(query: "photosynthesis").isEmpty)
    }

    @Test func overviewListsOnePlanPerLineInDateOrAsTopics() {
        let layout = F.layout()
        let date = layout.overviewRows(order: .date)
        #expect(date.compactMap(\.planID) == [1, 2, 3, 10, 11, 12, 13, 14, 15, 20, 21])
        #expect(date.contains { $0.kind == .separator })
        #expect(!date.contains { if case .heading = $0.kind { true } else { false } })
        let nowAt = date.firstIndex { $0.kind == .now }
        #expect(nowAt.map { date[$0 + 1].planID } == 20)

        let topic = layout.overviewRows(order: .topic)
        let headings = topic.filter { if case .heading = $0.kind { true } else { false } }.map(\.title)
        #expect(headings == ["Undated", "Markets", "Growth", "States"])
        #expect(topic.firstIndex { $0.kind == .now } == topic.firstIndex { $0.title == "States" }.map { $0 - 1 })
        // Untitled and cancelled plans are dimmed; the untitled one is still named.
        #expect(date.first { $0.planID == 10 }?.title == "Untitled plan")
        #expect(date.first { $0.planID == 10 }?.kind == .plan(isPast: true, isDim: true))
    }

    @Test func railHasOneTickPerPlanAndOneRedMark() {
        let marks = F.layout().railMarks
        #expect(marks.filter { if case .tick = $0 { true } else { false } }.count == 11)
        #expect(marks.filter { $0 == .now }.count == 1)
    }

    @Test func pinsRoundTripThroughTheirStoredText() {
        var stored = ""
        stored = NewCoursePins.toggling(7, in: stored)
        stored = NewCoursePins.toggling(3, in: stored)
        #expect(NewCoursePins.decode(stored) == [3, 7])
        stored = NewCoursePins.toggling(7, in: stored)
        #expect(NewCoursePins.decode(stored) == [3])
        #expect(!NewCoursePins.key(courseId: 5).contains("."))
    }

    @Test func aPlansTimeComesBeforeItsDateWithNoWeekday() {
        let locale = Locale(identifier: "en_US")
        let time = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: F.now, timeZone: .gmt, locale: locale)
        #expect(time.date == "Oct 27")
        #expect(time.time?.hasPrefix("10:15") == true)
        #expect(time.line.hasSuffix("· Oct 27"))
        #expect(!time.line.contains("Tue"))
    }

    @Test func aPlanThatFillsTheDayShowsItsDateOnlyAndAnUndatedPlanNothing() {
        let locale = Locale(identifier: "en_US")
        let reading = NewCoursePlanTime(F.course.first { $0.planId == 13 }!, now: F.now, timeZone: .gmt, locale: locale)
        #expect(reading.time == nil)
        #expect(reading.line == "Sep 22")
        #expect(NewCoursePlanTime(F.course[0], now: F.now, timeZone: .gmt, locale: locale).line == "")
    }

    @Test func theYearShowsOnlyWhenItIsNotThisYear() {
        let earlier = F.plan(40, "Old", start: "2025-03-04T08:00:00Z", stop: "2025-03-04T10:00:00Z")
        let time = NewCoursePlanTime(earlier, now: F.now, timeZone: .gmt, locale: Locale(identifier: "en_US"))
        #expect(time.date == "Mar 4, 2025")
    }
}
