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
        var record: [String: Any] = ["id": id, "courseId": 1, "fields": [Any]()]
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
        _ plans: [PlanPreview]? = nil, topics: [LaerCore.Topic] = [], pinned: Set<Int> = [], query: String = "",
        lastOpened: [String] = []
    ) -> NewCoursePlansLayout {
        NewCoursePlansLayout.make(
            plans: plans ?? course, topics: topics, now: now, pinned: pinned, query: query,
            zones: .init(mac: .gmt), locale: Locale(identifier: "en_US"), lastOpened: lastOpened
        )
    }
}

@Suite struct NewCoursePlansSpecTests {
    typealias F = CoursePlanFixture
    private var gmt: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = .gmt
        return calendar
    }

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
        // A cancelled or past plan with nothing in it says nothing; a coming one says so.
        #expect(entries.first { $0.id == 12 }?.showsEmptyLine == false)
        #expect(entries.first { $0.id == 13 }?.showsEmptyLine == false)
        let coming = F.plan(90, "Coming", start: "2026-11-03T10:00:00Z", stop: "2026-11-03T12:00:00Z")
        #expect(F.layout([coming]).entriesInOrder.first?.showsEmptyLine == true)
        var unread = coming
        unread.columns = nil
        #expect(F.layout([unread]).entriesInOrder.first?.showsEmptyLine == false, "its reading list may still come")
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

    @Test func readingListsStayVisibleBesideALinkAndSearchFindsTheWholePlan() throws {
        var plan = F.plan(1, "Seminar", note: "https://example.itslearning.com/week", files: ["Notes.pdf"])
        plan.columns = [.init(heading: "Reading list", text: "Chapter seven\nChapter eight")]
        let entry = try #require(F.layout([plan], query: "chapter").undated.first)
        #expect(entry.noteLink?.host() == "example.itslearning.com")
        #expect(entry.note == "Chapter seven\nChapter eight")
        #expect(entry.readings.map(\.title) == ["Chapter seven", "Chapter eight"])
        #expect(entry.elements.map(\.title) == ["Notes.pdf"])
    }

    @Test func readingsKeepSeparateDestinationsAndHideBareAddresses() throws {
        var plan = F.plan(1, "Seminar")
        plan.columns = [
            .init(heading: "Workbook", text: "https://example.itslearning.com/week/1?part=2&view=full"),
            .init(heading: nil, text: #"<a href="/a">Part <b>A</b></a> · <a href="/b">Part B</a>"#, isPlainText: false),
            .init(heading: nil, text: "Practice www.example.itslearning.com/exercises"),
            .init(heading: nil, text: "Compare A < B & C.\n\nRead the last chapter.")
        ]
        let layout = NewCoursePlansLayout.make(plans: [plan], now: F.now, query: "chapter", site: URL(string: "https://example.itslearning.com"))
        let entry = try #require(layout.undated.first)
        #expect(entry.readings.map(\.title) == [String(localized: "Open link"), "Part A", "Part B", "Practice", "Compare A < B & C.", "Read the last chapter."])
        #expect(entry.readings.compactMap { $0.link?.path } == ["/week/1", "/a", "/b", "/exercises"])
        #expect(entry.readings.first?.link?.query == "part=2&view=full")
        #expect(!entry.note.contains("example.itslearning.com"))
    }

    /// A teacher writes what a link is on the line above it: "Video:" and then the address.
    @Test func linesEndingInAColonNameTheLinkAfterThem() throws {
        var plan = F.plan(1, "Seminar")
        plan.columns = [.init(heading: "Readings", text: """
        Video feature:<br>A talk on how reefs recover:<br>\
        <a href="https://example.itslearning.com/talk">https://example.itslearning.com/talk</a><br>\
        Slides:<br><a href="https://example.itslearning.com/s">Part one</a><br>Questions to prepare:<br>Chapter two
        """, isPlainText: false)]
        let entry = try #require(F.layout([plan]).undated.first)
        #expect(entry.readings.map(\.title) == [
            "Video feature: A talk on how reefs recover", "Slides: Part one", "Questions to prepare:", "Chapter two"
        ])
        #expect(entry.readings.map { $0.link?.path } == ["/talk", "/s", nil, nil])
    }

    /// An address becomes the row's link, and the brackets it stood in go with it; the teacher's own stay.
    @Test(arguments: [
        ("Sample book, chapter 4 (https://example.itslearning.com/book), pp. 1-9", "Sample book, chapter 4, pp. 1-9"),
        ("Sample book [ https://example.itslearning.com/book ] and notes", "Sample book and notes"),
        ("Sample book (https://example.itslearning.com/book)", "Sample book"),
        ("Call main() first (see https://example.itslearning.com/book)", "Call main() first (see )"),
        ("Book (https://example.itslearning.com/book)chapter 2", "Book chapter 2"),
    ]) func anAddressTakesItsBracketsWithIt(text: String, title: String) throws {
        let rows = NewCourseReading.rows(in: .init(heading: "Readings", text: text), site: nil)
        #expect(rows.map(\.title) == [title])
        #expect(rows.first?.link?.path == "/book")
    }

    @Test func aColonLineAboveSeveralLinksStaysAHeading() throws {
        var plan = F.plan(1, "Seminar")
        plan.columns = [.init(heading: "Readings", text: """
        Literature:<br><a href="https://example.itslearning.com/a">Alpha</a><br>\
        <a href="https://example.itslearning.com/b">Beta</a><br><a href="https://example.itslearning.com/c">Gamma</a>
        """, isPlainText: false)]
        let entry = try #require(F.layout([plan]).undated.first)
        #expect(entry.readings.map(\.title) == ["Literature:", "Alpha", "Beta", "Gamma"])
    }

    @Test func descriptionSearchRevealsTheMatchEvenAcrossFields() throws {
        var plan = F.plan(1, "Seminar", note: "Bring a calculator.")
        plan.columns = [.init(heading: "Reading", text: "Chapter seven")]
        let entry = try #require(F.layout([plan]).undated.first)
        #expect(entry.descriptionText == "Bring a calculator.")
        #expect(!entry.revealsDescription)
        #expect(!entry.showsEmptyLine)
        #expect(F.layout([plan], query: "seminar calculator").undated.first?.revealsDescription == true)
        #expect(F.layout([plan], query: "chapter").undated.first?.revealsDescription == false)
    }

    @Test func theNextPlanIsTheOneRaisedCard() {
        let layout = F.layout()
        #expect(layout.nextPlanID == 20)
        #expect(layout.entriesInOrder.first { $0.id == 20 }?.phase == .next)
        #expect(layout.entriesInOrder.first { $0.id == 15 }?.phase == .past)
        #expect(layout.entriesInOrder.first { $0.id == 21 }?.phase == .future)
        #expect(layout.entriesInOrder.first { $0.id == 1 }?.phase == .undated)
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

    @Test func aFinishedCourseOpensAtThePlanOfTheLastFileOpenedThereElseAtTheFirst() throws {
        let plans = [
            F.plan(1, "Old", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z", files: ["A.pdf"]),
            F.plan(2, "Older", start: "2026-09-08T08:00:00Z", stop: "2026-09-08T10:00:00Z", files: ["B.pdf"]),
            F.plan(3, "Oldest", start: "2026-09-15T08:00:00Z", stop: "2026-09-15T10:00:00Z", files: ["C.pdf"]),
        ]
        #expect(F.layout(plans).landingPlanID == 1)
        let held = try #require(plans[1].elements?.first)
        let file = Resource(planElement: held, courseId: 1).id
        #expect(F.layout(plans, lastOpened: ["Element:999999", file]).landingPlanID == 2)
    }

    /// Plans with neither dates nor topics are only read again from the last file; with none, the list starts at its top.
    @Test func aCourseOfUndatedPlansOpensAtTheLastFile() throws {
        let plans = [F.plan(1, "First", files: ["A.pdf"]), F.plan(2, "Second", files: ["B.pdf"])]
        let file = Resource(planElement: try #require(plans[1].elements?.first), courseId: 1).id
        #expect(F.layout(plans, lastOpened: [file]).landingPlanID == 2)
        #expect(F.layout(plans).landingPlanID == nil)
    }

    /// A date copied from the list finds its day in every language, whatever its digits and order.
    @Test(arguments: ["en_US", "ja_JP", "ar_EG", "da_DK"]) func aDateAsTheListPrintsItFindsItsDay(locale: String) throws {
        let locale = Locale(identifier: locale)
        let days = [("14", 1), ("15", 2)].map { F.plan($1, "Session", start: "2026-10-\($0)T08:00:00Z", stop: "2026-10-\($0)T10:00:00Z") }
        let date = try #require(days[0].start).formatted(Date.FormatStyle(locale: locale, calendar: gmt, timeZone: .gmt).weekday(.abbreviated).day().month(.abbreviated))
        let found = NewCoursePlansLayout.make(plans: days, now: F.now, query: date, zones: .init(mac: .gmt), locale: locale)
        #expect(found.entriesInOrder.map(\.id) == [1], "\(date)")
    }

    /// A number belongs to the word before it, within a line too.
    @Test func aNumberIsFoundWithItsOwnWord() {
        for (text, query, found) in [
            ("Session 4 — bring 9 pages", "session 9", false), ("Session 4 — bring 9 pages", "session 4", true),
            ("Session 4 — bring 9 pages", "bring 9", true), ("Sessions 8, 9 and 10", "session 9", true),
            ("Sessions 8, 9 and 10", "session 10", true), ("Session no. 9: hedges", "session 9", true),
            ("9. session", "session 9", true), ("Session 4, session 9", "session 9", true),
        ] {
            #expect(NewCourseText.matches([text], words: NewCourseText.words(query)) == found, "“\(query)” in “\(text)”")
        }
    }

    /// A heading over two addresses is neither's name.
    @Test func aHeadingOverTwoAddressesStaysAHeading() {
        for text in ["À lire avant mardi :\nhttps://example.com/a\nhttps://example.com/b", "À lire avant mardi : https://example.com/a https://example.com/b"] {
            let rows = NewCourseReading.rows(in: .init(heading: "Readings", text: text), site: nil)
            #expect(rows.first?.link == nil && rows.first?.title == "À lire avant mardi :", "\(rows)")
            #expect(rows.dropFirst().map { $0.link?.lastPathComponent } == ["a", "b"], "\(rows)")
        }
        let named = NewCourseReading.rows(in: .init(heading: "Readings", text: "Article: https://example.com/a Notes: https://example.com/b"), site: nil)
        #expect(named.map(\.title) == ["Article:", "Notes:"] && named.compactMap { $0.link?.lastPathComponent } == ["a", "b"], "\(named)")
    }

    @Test func aTopicShowsTheSpanOfItsPlans() {
        let range = F.layout().sections.first { $0.name == "States" }?.range ?? ""
        #expect(range.contains("Oct 27"))
        #expect(range.contains("Nov 3"))
        #expect(F.layout().sections.first { $0.name == "Growth" }?.range == "Oct 20")
    }

    /// A topic header writes its dates as its plans do: one order, the year only on a day that could be another's.
    @Test func aTopicSpanNamesTheYearOnlyWhereItIsInDoubt() {
        let plans = [
            F.plan(30, "Last of the year", start: "2026-12-29T10:00:00Z", stop: "2026-12-29T12:00:00Z", topic: (5, "Winter")),
            F.plan(31, "First of the next", start: "2027-01-05T10:00:00Z", stop: "2027-01-05T12:00:00Z", topic: (5, "Winter")),
            F.plan(32, "Presentations", start: "2027-01-12T10:00:00Z", stop: "2027-01-12T12:00:00Z", topic: (6, "Talks")),
            F.plan(33, "Workshop", start: "2027-02-02T10:00:00Z", stop: "2027-02-02T12:00:00Z", topic: (7, "Spring")),
            F.plan(34, "Closing", start: "2027-02-16T10:00:00Z", stop: "2027-02-16T12:00:00Z", topic: (7, "Spring")),
            F.plan(35, "Field week", start: "2027-08-10T10:00:00Z", stop: "2027-08-10T12:00:00Z", topic: (8, "Summer")),
            F.plan(36, "Report", start: "2027-08-24T10:00:00Z", stop: "2027-08-24T12:00:00Z", topic: (8, "Summer")),
        ]
        let sections = F.layout(plans).sections
        // With hardly two plans each, these topics stand over their first plan.
        #expect(sections.first { $0.entries[0].caption == "Winter" }?.range == "Dec 29–Jan 5")
        #expect(sections.first { $0.entries[0].caption == "Talks" }?.range == "Jan 12")
        #expect(sections.first { $0.entries[0].caption == "Spring" }?.range == "Feb 2–Feb 16")
        #expect(sections.first { $0.entries[0].caption == "Summer" }?.range == "Aug 10–Aug 24, 2027", "One shared year is named once")
    }

    @Test func pinnedPlansAlsoStayInTheirTopic() {
        let layout = F.layout(pinned: [2, 21])
        #expect(layout.pinned.map(\.id) == [2, 21])
        #expect(layout.undated.map(\.id).contains(2))
        #expect(layout.sections.flatMap(\.entries).map(\.id).contains(21))
    }

    /// The topics are the only order such a course has.
    @Test func aCourseWithNoDatesKeepsItsTopicsInTheTeachersOrder() {
        let plans = [
            F.plan(1, "Tides", topic: (1, "Water")), F.plan(2, "Dunes", topic: (2, "Sand")),
            F.plan(3, "Currents", topic: (1, "Water")), F.plan(4, "Practical notes"),
        ]
        let layout = F.layout(plans)
        #expect(layout.undated.isEmpty)
        #expect(layout.sections.map(\.name) == ["Water", "Sand", nil])
        #expect(layout.sections.map { $0.entries.map(\.id) } == [[1, 3], [2], [4]])
        #expect(layout.landingPlanID == 1)
        // One dated plan makes the rest the exceptions again.
        #expect(F.layout(plans + [F.plan(5, "Field day", start: "2026-11-20T08:00:00Z")]).undated.map(\.id) == [1, 2, 3, 4])
    }

    @Test func searchFindsADayByItsMonthAndNeverByANumberAlone() {
        let plans = [
            F.plan(1, "Lecture 7", start: "2026-10-01T08:00:00Z"), F.plan(2, "Lecture 3", start: "2026-10-07T08:00:00Z"),
            F.plan(3, "Seminar", start: "2026-09-07T08:00:00Z"),
        ]
        func hits(_ query: String) -> [Int] { F.layout(plans, query: query).entriesInOrder.map(\.id) }
        #expect(hits("lecture 7") == [1])
        #expect(hits("7 oct") == [2], "Lecture 7 is on another day")
        #expect(hits("1 oct") == [1], "The 1st, not the 10th to 19th")
        #expect(hits("7. october") == [2])
        #expect(hits("lecture 7 oct") == [2])
        #expect(hits("september") == [3])
        #expect(hits("lecture oct") == [1, 2])
    }

    /// Norwegian and Danish print "14. okt.": a date typed as it is shown is found.
    @Test(arguments: ["nb_NO", "da_DK"])
    func searchFindsADayTypedAsItIsPrinted(localeID: String) throws {
        let plans = [F.plan(1, "Forelesning", start: "2026-10-14T08:00:00Z"), F.plan(2, "Seminar", start: "2026-10-15T08:00:00Z")]
        func hits(_ query: String) -> [Int] {
            NewCoursePlansLayout.make(plans: plans, now: F.now, query: query, zones: .init(mac: .gmt),
                                      locale: Locale(identifier: localeID)).entriesInOrder.map(\.id)
        }
        let entries = NewCoursePlansLayout.make(plans: plans, now: F.now, zones: .init(mac: .gmt), locale: Locale(identifier: localeID)).entriesInOrder
        let printed = try #require(entries.first?.when.date)
        try #require(printed.hasSuffix("."))
        #expect(hits(printed) == [1])
        #expect(hits("okt.") == [1, 2])
    }

    @Test func searchMatchesAtTheStartOfAWordOnly() {
        let hits = F.layout(query: "tra").entriesInOrder.map(\.id)
        #expect(hits == [11])
        // "rade" is inside "Trade", not the start of a word.
        #expect(F.layout(query: "rade").entriesInOrder.isEmpty)
        #expect(F.layout(query: "TRADE ta").entriesInOrder.map(\.id) == [11])
    }

    /// What stands around a match says whether it is the one looked for.
    @Test func aPlanThatHoldsTheWordsIsShownWhole() throws {
        var plan = F.plan(1, "Session 7", note: "https://example.itslearning.com/week", files: ["Slides.pptx", "Evans 1995.pdf", "Wade 1990.pdf"])
        plan.columns = [.init(heading: "Reading list", text: "Handbook chapter four\nField studies in habitats")]
        for query in ["evans", "handbook", "session", "evans handbook", "WADE handbook session 7", ""] {
            let found = try #require(NewCoursePlansLayout.make(plans: [plan], now: F.now, query: query).undated.first, "\(query)")
            #expect(found.elements.count == 3 && found.readings.count == 2 && found.noteLink != nil)
        }
        #expect(NewCoursePlansLayout.make(plans: [plan], now: F.now, query: "evans volcano").undated.isEmpty)
        // A number goes with the word before it: nine pages to read make no Session 9.
        plan.columns = [.init(heading: "Reading list", text: "Handbook chapter four (9 pp.)")]
        #expect(NewCoursePlansLayout.make(plans: [plan], now: F.now, query: "session 9").undated.isEmpty)
        #expect(!NewCoursePlansLayout.make(plans: [plan], now: F.now, query: "handbook 9").undated.isEmpty)
    }

    @Test func examDoesNotMatchExample() {
        #expect(NewCourseText.matches("Example sheet", words: ["exam"]) == false)
        #expect(NewCourseText.matches("Exam 2024", words: ["exam"]))
        // A web address is not text to search.
        #expect(NewCourseText.matches("https://example.itslearning.com/videos", words: ["videos"]) == false)
    }

    @Test(arguments: [
        ("Co-operation in trade", "cooperation"), ("Cooperation in trade", "co-operation"), ("Co-operation in trade", "operation"),
        ("Lecture 7", "lectures 7"), ("Seven lectures", "lecture"), ("Lecture 1: an introduction", "lecture 1"),
        ("Pages 77–104", "77-104"), ("Reader 2026", "202"), ("Meltzer, A., Richard, S. (1981)", "Richard, S. (1981)"),
        ("“Growth” & Trade", "\"growth\" & trade"), ("Exam-prep sheet", "exams"), ("The basis of trade", "basis"),
    ])
    func searchReadsAWordHoweverItIsWritten(text: String, query: String) {
        #expect(NewCourseText.matches(text, words: NewCourseText.words(query)))
    }

    @Test(arguments: [("Lecture 10", "lecture 1"), ("Exercise 7.1", "1"), ("Classic texts", "classes"), ("Basic texts", "basis"), ("Statute law", "status"), ("Lecture 7", "lecture 7 trade")])
    func searchKeepsNumbersWholeAndWordsApart(text: String, query: String) {
        #expect(!NewCourseText.matches(text, words: NewCourseText.words(query)))
    }

    /// The words marked are those together, else those in the line that has them all, else each where it is.
    @Test func aSearchMarksWhatItFoundAndNotEveryWordLikeIt() throws {
        func marked(_ query: String, _ lines: [String]) throws -> [[String]] {
            let marks = try #require(NewCourseSearchMarks(words: NewCourseText.words(query), lines: lines), "\(query)")
            return lines.map { line in marks.places(in: line).map { String(Array(line.utf16)[$0].map { Character(Unicode.Scalar($0)!) }) } }
        }
        #expect(try marked("lecture 7", ["Lecture 7: trade", "Read chapter 7", "Lectures on trade"]) == [["Lecture 7"], [], []])
        #expect(try marked("trade lecture", ["Lecture 7: trade", "Lecture notes"]) == [["Lecture", "trade"], []])
        #expect(try marked("wade slides", ["Wade 1990", "Slides for week 2"]) == [["Wade"], ["Slides"]])
        #expect(try marked("lectures", ["Lecture 7", "Seven lectures", "Lecturer"]) == [["Lecture"], ["lectures"], []])
        #expect(try marked("cooperation", ["On co-operation"]) == [["co-operation"]])
        #expect(try marked("okonomi", ["Global økonomi"]) == [["økonomi"]])
        #expect(try marked("video", ["https://example.itslearning.com/video", "Video 2"]) == [[], ["Video"]])
        #expect(NewCourseSearchMarks(words: ["volcano"], lines: ["Lecture 7"]) == nil)
        // A date's number alone is not what was looked for.
        let seven = try #require(NewCourseSearchMarks(words: ["7"], lines: ["Lecture 7"]))
        #expect(seven.places(inDate: "Oct 7").isEmpty)
        let october = try #require(NewCourseSearchMarks(words: ["7", "oct"], lines: ["Oct 7"]))
        #expect(october.places(inDate: "Oct 7").count == 2)
    }

    /// An author left out of a shortened list is named once a search is for them.
    @Test func aSearchForAShortenedAuthorNamesThemAll() throws {
        var plan = F.plan(1, "Session 7")
        let citation = "Alder, A., Birch, B., Cedar, C., Dogwood, D., Elmwood, E., Firth, F. (1981) A theory of the size of gardens. Example Journal"
        plan.columns = [.init(heading: "Reading list", text: citation)]
        func shown(_ query: String) throws -> String {
            let entry = try #require(NewCoursePlansLayout.make(plans: [plan], now: F.now, query: query).undated.first)
            return try #require(entry.materials.readings.first).runs.map(\.text).joined()
        }
        #expect(try shown("").contains("et al."))
        #expect(try shown("gardens").contains("et al."))
        #expect(try shown("firth").contains("Firth, F. (1981)"))
    }

    @Test func searchIgnoresCaseAndAccents() {
        #expect(NewCourseText.matches("Café économique", words: NewCourseText.words("CAFE econ")))
    }

    @Test func searchingHasNoLandingPlan() {
        let layout = F.layout(query: "evans")
        #expect(layout.landingPlanID == nil)
    }

    @Test func noMatchesLeavesAnEmptyLayout() {
        #expect(F.layout(query: "photosynthesis").isEmpty)
    }

    /// With a file open the index marks the plan that holds it, wherever the list is scrolled.
    @Test func indexMarksThePlanHoldingTheOpenFile() throws {
        let layout = F.layout([
            F.plan(1, "Session 1", start: "2026-09-01T08:00:00Z", files: ["Problem Set 1"]),
            F.plan(2, "Session 2", start: "2026-09-08T08:00:00Z", files: ["Problem Set 2"]),
            F.plan(3, "Session 3", start: "2026-09-15T08:00:00Z"),
        ])
        let element = try #require(layout.entriesInOrder.first { $0.id == 1 }?.elements.first)
        let file = Resource(planElement: element, courseId: 1).id
        #expect(layout.markedPlanID(openFile: file, inView: 3) == 1)
        #expect(layout.markedPlanID(openFile: nil, inView: 3) == 3)
        // A file from Resources, or another course's, is in none of these plans.
        #expect(layout.markedPlanID(openFile: "LearningToolElement-999999", inView: 3) == 3)
    }

    /// The indexed `markedPlanID` matches the reference linear scan across empty layouts, plans without elements,
    /// files shared across undated/dated/pinned plans, duplicate elements in one plan, every element type, and search.
    @Test func markedPlanIDMatchesLinearScanAcrossEdgeCases() throws {
        func linearMarkedPlanID(_ layout: NewCoursePlansLayout, openFile: String?, inView: Int?) -> Int? {
            guard let openFile else { return inView }
            let holders = layout.entriesInOrder.filter { entry in
                entry.elements.contains { Resource(planElement: $0, courseId: nil).id == openFile }
            }.map(\.id)
            return inView.flatMap { holders.contains($0) ? $0 : nil } ?? holders.first ?? inView
        }

        func element(
            _ id: Int, title: String, type: String? = nil, typeName: String? = nil, isFolder: Bool? = nil
        ) throws -> PlanPreview.Element {
            var dict: [String: Any] = ["id": id, "title": title]
            if let type { dict["type"] = type }
            if let typeName { dict["typeName"] = typeName }
            if let isFolder { dict["isFolder"] = isFolder }
            return try JSONDecoder().decode(PlanPreview.Element.self, from: JSONSerialization.data(withJSONObject: dict))
        }

        func planWithElements(
            _ id: Int, _ title: String, start: String? = nil, topic: (Int, String)? = nil, elements: [PlanPreview.Element]?
        ) -> PlanPreview {
            var plan = F.plan(id, title, start: start, topic: topic)
            plan.elements = elements
            return plan
        }

        // Empty layout
        let empty = F.layout([])
        for openFile in [nil, "LearningToolElement-1"] {
            for inView in [nil, 1] {
                #expect(empty.markedPlanID(openFile: openFile, inView: inView) == linearMarkedPlanID(empty, openFile: openFile, inView: inView))
            }
        }

        let sharedPDF = try element(500, title: "Syllabus.pdf", type: "learningtoolelement")
        let sharedNote = try element(501, title: "Shared note", typeName: "Note")
        let folder = try element(502, title: "Readings folder", type: "LearningToolElement", isFolder: true)
        let custom = try element(503, title: "Lab quiz", type: "customactivity")
        let discussion = try element(504, title: "Forum", typeName: "DISCUSSION")
        let path = try element(505, title: "Module path", type: "LearningPath")
        let link = try element(506, title: "Reference link", type: "WebLink")
        let untyped = try element(507, title: "Default file")
        let uniqueOnly = try element(508, title: "Slides 3.pdf")

        // Undated + multiple dated sections + pinned plans + empty/nil elements + duplicate element in one plan
        let plans = [
            planWithElements(1, "Course info", elements: [sharedPDF, sharedPDF]),
            planWithElements(2, "Empty undated", elements: []),
            planWithElements(3, "Nil elements undated", elements: nil),
            planWithElements(10, "Lecture 1", start: "2026-09-01T08:00:00Z", topic: (1, "Topic A"), elements: [sharedPDF, folder, custom]),
            planWithElements(11, "Lecture 2", start: "2026-09-08T08:00:00Z", topic: (1, "Topic A"), elements: [sharedNote, discussion, path]),
            planWithElements(12, "Lecture 3", start: "2026-09-15T08:00:00Z", topic: (2, "Topic B"), elements: [sharedPDF, sharedNote, link, untyped, uniqueOnly]),
            planWithElements(13, "No files", start: "2026-09-22T08:00:00Z", topic: (2, "Topic B"), elements: []),
        ]

        let full = F.layout(plans, pinned: [12, 10])
        let searched = F.layout(plans, pinned: [12, 10], query: "Slides 3")
        let allFiles: [String?] = [
            nil,
            Resource(planElement: sharedPDF, courseId: nil).id,
            Resource(planElement: sharedNote, courseId: nil).id,
            Resource(planElement: folder, courseId: nil).id,
            Resource(planElement: custom, courseId: nil).id,
            Resource(planElement: discussion, courseId: nil).id,
            Resource(planElement: path, courseId: nil).id,
            Resource(planElement: link, courseId: nil).id,
            Resource(planElement: untyped, courseId: nil).id,
            Resource(planElement: uniqueOnly, courseId: nil).id,
            "LearningToolElement-999999",
            "Folder-500",
        ]
        let views: [Int?] = [nil, 1, 2, 3, 10, 11, 12, 13, 999]

        for layout in [full, searched] {
            for openFile in allFiles {
                for inView in views {
                    let expected = linearMarkedPlanID(layout, openFile: openFile, inView: inView)
                    let actual = layout.markedPlanID(openFile: openFile, inView: inView)
                    #expect(actual == expected, "openFile=\(String(describing: openFile)) inView=\(String(describing: inView)) searching=\(layout.isSearching)")
                }
            }
        }

        // Specific precedence checks: shared PDF in plans [1, 10, 12] (even with 12 pinned, undated 1 is first)
        let sharedID = Resource(planElement: sharedPDF, courseId: nil).id
        #expect(full.markedPlanID(openFile: sharedID, inView: nil) == 1)
        #expect(full.markedPlanID(openFile: sharedID, inView: 10) == 10)
        #expect(full.markedPlanID(openFile: sharedID, inView: 12) == 12)
        #expect(full.markedPlanID(openFile: sharedID, inView: 11) == 1)
        // A search shows the plans it finds whole.
        #expect(searched.markedPlanID(openFile: sharedID, inView: 12) == 12)
        #expect(searched.markedPlanID(openFile: sharedID, inView: nil) == 12)
        #expect(searched.markedPlanID(openFile: Resource(planElement: uniqueOnly, courseId: nil).id, inView: nil) == 12)

        // Finished course landing picks first plan holding most recent known file, skipping unknown files
        let finished = F.layout(
            plans,
            lastOpened: ["LearningToolElement-999999", Resource(planElement: sharedNote, courseId: nil).id, sharedID]
        )
        #expect(finished.landingPlanID == 11)
    }

    @Test func railHasOneTickPerPlanAndMarksTheNext() {
        let ticks = F.layout().railMarks().filter { $0 != .gap }
        #expect(ticks.count == 11)
        #expect(ticks.filter { if case .tick(_, _, true) = $0 { true } else { false } } == [.tick(planID: 20, isNext: true)])
    }

    /// One topic a week: a heading for each would take more room than the lectures under it.
    @Test func aTopicForNearlyEveryPlanStandsSmallOverItsFirst() {
        func course(_ topics: [Int]) -> [PlanPreview] {
            topics.enumerated().map { index, topic in
                F.plan(index + 1, "Lecture \(index + 1)", start: "2026-09-\(10 + index)T08:00:00Z", stop: "2026-09-\(10 + index)T10:00:00Z",
                       topic: (topic, "Week \(topic)"))
            }
        }
        let weekly = F.layout(course([1, 1, 2, 3, 4, 4]))
        #expect(weekly.sections.allSatisfy { $0.name == nil })
        #expect(weekly.entriesInOrder.map(\.caption) == ["Week 1", nil, "Week 2", "Week 3", "Week 4", nil])
        #expect(!weekly.railMarks().contains(.gap))
        // Few topics, or topics of several plans, are headings.
        #expect(F.layout(course([1, 2, 3])).sections.map(\.name) == ["Week 1", "Week 2", "Week 3"])
        #expect(F.layout(course([1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4])).sections.count == 4)
        #expect(F.layout(course([1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4])).entriesInOrder.allSatisfy { $0.caption == nil })
        // A search gathers a topic's plans under its heading.
        #expect(F.layout(course([1, 1, 2, 3, 4, 4]), query: "week 1").sections.map(\.name) == ["Week 1"])
    }

    /// A course where every session is a topic named after it would say each title twice.
    @Test func aTopicThatOnlyRepeatsItsPlansTitleIsLeftOut() {
        func session(_ id: Int, _ title: String, _ topic: String, day: Int) -> PlanPreview {
            F.plan(id, title, start: "2026-09-0\(day)T08:00:00Z", stop: "2026-09-0\(day)T10:00:00Z", topic: (id, topic))
        }
        let repeating = [session(1, "1. gang: Observation", "Observation", day: 1), session(2, "2. gang: Feltnoter", "Feltnoter", day: 8)]
        let layout = F.layout(repeating)
        #expect(layout.sections.allSatisfy { $0.name == nil } && layout.entriesInOrder.allSatisfy { $0.caption == nil })
        // One topic that adds something keeps them all, or its neighbours would read as part of the topic above them.
        let mixed = F.layout(repeating + [session(3, "Guest lecture", "Ethics", day: 9)])
        #expect(mixed.sections.map(\.name) == ["Observation", "Feltnoter", "Ethics"])
    }

    /// Among topics that add something, one that its lecture's title ends with is still said twice.
    @Test func aTopicItsPlansTitleEndsWithIsNotSaidAgain() {
        func captions(_ title: String, _ topic: String) -> String? {
            let weeks = (1...5).map { F.plan($0, "Lecture \($0)", start: "2026-09-0\($0)T08:00:00Z", topic: ($0, "Unit \($0) of the course")) }
            let layout = F.layout(weeks + [F.plan(9, title, start: "2026-09-09T08:00:00Z", topic: (9, topic))])
            #expect(layout.entriesInOrder.dropLast().allSatisfy { $0.caption != nil })
            return layout.entriesInOrder.last?.caption
        }
        for (title, topic) in [("Lecture 16: Public employees", "Public employees"), ("Lecture 16: PUBLIC  EMPLOYEES.", "“Public employees”"),
                               ("16:Économie", "Economie"), ("Public employees", "Public employees")] {
            #expect(captions(title, topic) == nil, "\(title) / \(topic)")
        }
        // Part of a word, words from the middle, and a topic of signs alone all stay.
        for (title, topic) in [("Lecture 16: Biodemography", "Demography"), ("Public employees and pay", "Public employees"),
                               ("Lecture 16", "Lecture"), ("Lecture 16 ...", "...")] {
            #expect(captions(title, topic) == topic, "\(title) / \(topic)")
        }
    }

    /// Something has to say where the undated plans end; undated plans say their own topic.
    @Test func datedPlansWithoutTopicsFollowTheUndatedUnderTheirDates() {
        let layout = F.layout([
            F.plan(1, "Notes", topic: (1, "Water")), F.plan(2, "More notes", topic: (1, "Water")), F.plan(3, "Sand notes", topic: (2, "Dunes")),
            F.plan(4, "Lecture 1", start: "2026-09-01T08:00:00Z"), F.plan(5, "Lecture 2", start: "2026-09-08T08:00:00Z"),
        ])
        #expect(layout.undated.map(\.caption) == ["Water", nil, "Dunes"])
        // The span as name and range alike: the heading draws it as a quiet label, once.
        #expect(layout.sections.map(\.name) == ["Sep 1–Sep 8"] && layout.sections[0].range == "Sep 1–Sep 8")
    }

    @Test func pinsRoundTripThroughTheirStoredText() {
        var stored = ""
        stored = NewCoursePins.toggling(7, in: stored)
        stored = NewCoursePins.toggling(3, in: stored)
        #expect(NewCoursePins.decode(stored) == [3, 7])
        stored = NewCoursePins.toggling(7, in: stored)
        #expect(NewCoursePins.decode(stored) == [3])
    }

    /// Up to version 0.1.9 two classmates on one Mac shared their pins. The first to sign in keeps those, once.
    @Test func whatWasKeptPerCourseMovesToOneAccount() throws {
        let suite = "course-preferences-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(defaults, suite: suite) }
        let own = CoursePreference.foldedTopics.key(courseId: 7, account: "1-2")
        defaults.set("3,7", forKey: "coursePinnedPlans5")
        defaults.set("Folder-1", forKey: "courseHiddenResources5")
        defaults.set("t1", forKey: "courseCollapsedTopics7")
        defaults.set("t2", forKey: own)
        CoursePreference.adopt(for: "1-2", in: defaults)
        CoursePreference.adopt(for: "1-3", in: defaults)
        #expect(defaults.string(forKey: CoursePreference.pinnedPlans.key(courseId: 5, account: "1-2")) == "3,7")
        #expect(defaults.string(forKey: CoursePreference.hiddenResources.key(courseId: 5, account: "1-2")) == "Folder-1")
        #expect(defaults.string(forKey: own) == "t2", "what the account already has stays")
        for preference in CoursePreference.allCases {
            for course in [5, 7] { #expect(defaults.object(forKey: preference.key(courseId: course, account: "1-3")) == nil) }
        }
        #expect(defaults.object(forKey: "coursePinnedPlans5") == nil)
        // A dot would keep `@AppStorage` from seeing changes.
        #expect(!own.contains("."))
    }

    @Test func aPlansTimeComesBeforeItsDateWithTheDayOfTheWeek() throws {
        let locale = Locale(identifier: "en_US")
        let time = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: F.now, calendar: gmt, locale: locale)
        #expect(time.date == "Tue, Oct 27")
        #expect(time.time?.hasPrefix("10:15") == true)
        #expect(time.line.hasSuffix("· Tue, Oct 27"))
        // Where the date has to name its year, the weekday gives way.
        let later = try #require(gmt.date(byAdding: .month, value: 9, to: F.now))
        let past = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: later, calendar: gmt, locale: locale)
        #expect(past.date == "Oct 27, 2026")
        for (query, ids) in [("tue oct 27", [20]), ("Tue, Oct 27", [20]), ("mon oct 27", []), ("tue", [])] {
            #expect(F.layout(query: query).entriesInOrder.map(\.id) == ids, "\(query)")
        }
    }

    /// Over the title in a narrow pane: the end of the time goes first, then "Next", and the start last. The date stays.
    @MainActor @Test(arguments: ["en_US", "da_DK"]) func aNarrowDateLineGivesUpTheLeastFirst(locale: String) throws {
        typealias Line = NewCoursePlanArrangement.DateLine
        let time = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: F.now, calendar: gmt, locale: Locale(identifier: locale))
        var ways: [Line] = []
        for room in stride(from: CGFloat(400), through: 60, by: -1) {
            let line = Line(time, isNext: true, room: room)
            if line.saysTopic { #expect(line.time == time.time && line.saysNext, "The topic took the room of the time") }
            if ways.last?.time != line.time || ways.last?.saysNext != line.saysNext { ways.append(line) }
        }
        #expect(Line(time, isNext: true, room: 400).saysTopic && !Line(time, isNext: true, room: 240).saysTopic)
        #expect(ways.map(\.time) == [time.time, time.start, time.start, nil, nil])
        #expect(ways.map(\.saysNext) == [true, true, false, true, false])
        #expect(time.start != nil && time.start != time.time)
    }

    /// Below that the day of the week goes, then the pin and the tick; the day and month stay.
    @MainActor @Test func theNarrowestDateLineKeepsTheDayAndMonth() {
        typealias Line = NewCoursePlanArrangement.DateLine
        let time = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: F.now, calendar: gmt, locale: Locale(identifier: "en_US"))
        let lines = [CGFloat(240), 110, 52].map { Line(time, isNext: false, room: $0) }
        #expect(lines.map(\.date) == ["Tue, Oct 27", "Oct 27", "Oct 27"])
        #expect(lines.map(\.showsMarks) == [true, true, false])
    }

    /// Half a screen beside a file leaves some 185 pt, and the longest dates take 6 more than this one. "10:15 AM" fits there beside the date, but the room was reckoned for a
    /// semibold date and an extra gap, so only the shorter afternoon times showed (M1, 28 Dec 2026).
    @MainActor @Test func aMorningTimeFitsBesideItsDateInHalfAScreen() {
        let time = NewCoursePlanTime(F.course.first { $0.planId == 20 }!, now: F.now, calendar: gmt, locale: Locale(identifier: "en_US"))
        let line = NewCoursePlanArrangement.DateLine(time, isNext: false, room: 179)
        #expect(line.time != nil && line.time == time.start && !line.saysTopic)
    }

    @Test func aPlanThatFillsTheDayShowsItsDateOnlyAndAnUndatedPlanNothing() {
        let locale = Locale(identifier: "en_US")
        let reading = NewCoursePlanTime(F.course.first { $0.planId == 13 }!, isWholeDay: true, now: F.now, calendar: gmt, locale: locale)
        #expect(reading.time == nil)
        #expect(reading.line == "Tue, Sep 22")
        #expect(NewCoursePlanTime(F.course[0], now: F.now, calendar: gmt, locale: locale).line == "")
    }

    /// Decision 0031: Home, Calendar and Plans tell one time, the Mac's. A day the school gives over to something is
    /// that date for a student abroad too.
    @Test func aStudentAbroadSeesTheMacsClockAndTheSchoolsWholeDays() throws {
        let zones = NewCoursePlanZones(mac: try #require(TimeZone(identifier: "Asia/Tokyo")), school: .gmt)
        let late = F.plan(41, "Late lecture", start: "2026-10-27T16:00:00Z", stop: "2026-10-27T18:00:00Z", topic: (1, "Markets"))
        let whole = F.plan(42, "Reading day", start: "2026-10-28T00:00:00Z", stop: "2026-10-28T23:59:00Z", topic: (1, "Markets"))
        func layout(_ query: String = "") -> NewCoursePlansLayout {
            NewCoursePlansLayout.make(plans: [late, whole], now: F.now, query: query, zones: zones, locale: Locale(identifier: "en_US"))
        }
        let times = Dictionary(uniqueKeysWithValues: layout().entriesInOrder.map { ($0.id, $0.when) })
        #expect(times[41]?.date == "Wed, Oct 28" && times[41]?.time?.hasPrefix("1:00") == true)
        #expect(times[42]?.line == "Wed, Oct 28")
        #expect(layout().sections.map(\.range) == ["Oct 28"])
        #expect(Set(layout("28 oct").entriesInOrder.map(\.id)) == [41, 42])
    }

    /// New York, four hours behind the school: the lecture at 2:00 there is still the evening of the 27th here.
    @Test func aWholeDayAtTheSchoolIsThatWholeDayOnTheMac() throws {
        let zones = NewCoursePlanZones(mac: try #require(TimeZone(identifier: "America/New_York")), school: .gmt)
        let whole = F.plan(42, "Reading day", start: "2026-10-28T00:00:00Z", stop: "2026-10-28T23:59:00Z", topic: (1, "Markets"))
        let evening = F.plan(43, "Lecture", start: "2026-10-28T02:00:00Z", stop: "2026-10-28T03:00:00Z", topic: (1, "Markets"))
        func layout(at now: String) throws -> NewCoursePlansLayout {
            NewCoursePlansLayout.make(plans: [whole, evening], now: try #require(ISO8601DateFormatter().date(from: now)),
                                      zones: zones, locale: Locale(identifier: "en_US"))
        }
        let before = try layout(at: "2026-10-20T12:00:00Z")
        #expect(before.entriesInOrder.map(\.id) == [43, 42])
        #expect(before.sections.map(\.range) == ["Oct 27–Oct 28"])
        // London moves its clocks during this day, so it ends an hour earlier there than in UTC.
        let london = NewCoursePlanZones(mac: .gmt, school: TimeZone(identifier: "Europe/London"))
        let changing = F.plan(45, "Reading day", start: "2026-03-29T00:00:00Z", stop: "2026-03-29T22:59:00Z")
        #expect(london.plan(changing).stop == ISO8601DateFormatter().date(from: "2026-03-29T23:59:00Z"))
        // A day-long assignment at the school keeps its hours, though it begins at midnight here.
        let assignment = F.plan(44, "Assignment", start: "2026-10-26T04:00:00Z", stop: "2026-10-27T05:00:00Z")
        let told = NewCoursePlansLayout.make(plans: [assignment], now: F.now, zones: zones, locale: Locale(identifier: "en_US"))
        #expect(told.entriesInOrder.first?.when.time?.hasPrefix("12:00") == true)
        // Nine in the evening of the 28th here, one in the morning of the 29th there.
        let evenings = try layout(at: "2026-10-29T01:00:00Z").entriesInOrder.first { $0.id == 42 }
        #expect(evenings?.phase == .next)
    }

    @Test func theYearShowsOnlyWhenItIsNotThisYear() {
        let earlier = F.plan(40, "Old", start: "2025-03-04T08:00:00Z", stop: "2025-03-04T10:00:00Z")
        let time = NewCoursePlanTime(earlier, now: F.now, calendar: gmt, locale: Locale(identifier: "en_US"))
        #expect(time.date == "Mar 4, 2025")
    }

    /// The arrow keys hold a file by its row's id, so the id follows the file when a refresh puts others before it.
    @Test func aFilesRowKeepsItsIdWhenAnotherIsAddedBeforeIt() throws {
        func rows(_ names: [(id: Int, name: String)]) throws -> [(id: String, title: String)] {
            var plan = F.plan(50, "Session", files: names.map(\.name))
            for index in names.indices { plan.elements?[index].id = names[index].id }
            return try #require(F.layout([plan]).undated.first).files(courseId: 1).map { ($0.id, $0.file.resource.title) }
        }
        let before = try rows([(1, "Alpha.pdf"), (2, "Beta.pdf")])
        let after = try rows([(3, "Zebra.pdf"), (1, "Alpha.pdf"), (2, "Beta.pdf")])
        for row in before {
            #expect(after.first { $0.id == row.id }?.title == row.title)
        }
        let twice = try rows([(1, "Alpha.pdf"), (2, "Beta.pdf"), (1, "Alpha.pdf")])
        #expect(Set(twice.map(\.id)).count == twice.count, "\(twice.map(\.id))")
    }

    /// The same for a reading that is only a link.
    @Test func aLinksRowKeepsItsIdWhenAnotherIsAddedBeforeIt() throws {
        func rows(_ names: [String]) throws -> [(id: String, link: URL?)] {
            var plan = F.plan(51, "Session")
            let text = names.map { "https://example.itslearning.com/\($0)" }.joined(separator: "\n")
            plan.columns = [try JSONDecoder().decode(PlanPreview.Column.self, from: JSONSerialization.data(
                withJSONObject: ["headingText": "Readings", "text": text, "isPlainText": true, "type": 0] as [String: Any]))]
            return try #require(F.layout([plan]).undated.first).files(courseId: 1).map { ($0.id, $0.file.web) }
        }
        let before = try rows(["one", "two"])
        try #require(before.count == 2)
        let after = try rows(["zero", "one", "two"])
        for row in before {
            #expect(after.first { $0.id == row.id }?.link == row.link)
        }
        let twice = try rows(["one", "two", "one"])
        #expect(Set(twice.map(\.id)).count == twice.count, "\(twice.map(\.id))")
    }

    /// A topic's caption searches for the name it shows, which is the course's, also where the plan still has an older one.
    @Test func aSearchFindsATopicByTheNameTheCourseGivesIt() throws {
        let plans = [
            F.plan(60, "Session", start: "2026-10-27T10:00:00Z", stop: "2026-10-27T12:00:00Z", topic: (9, "Draft heading")),
            F.plan(61, "Other", start: "2026-10-28T10:00:00Z", stop: "2026-10-28T12:00:00Z", topic: (8, "Elsewhere")),
        ]
        let topics = try JSONDecoder().decode([LaerCore.Topic].self, from: Data(
            #"[{"TopicId":9,"TopicName":"Welfare states"},{"TopicId":8,"TopicName":"Elsewhere"}]"#.utf8))
        try #require(F.layout(plans, topics: topics).sections.contains { $0.name == "Welfare states" })
        #expect(F.layout(plans, topics: topics, query: "Welfare states").entriesInOrder.map(\.id) == [60])
        #expect(F.layout(plans, topics: topics, query: "Draft heading").entriesInOrder.map(\.id) == [60])
    }

    /// Files, folders and other elements are numbered apart, so two of them can share a number.
    @Test func elementsOfTwoKindsWithOneNumberKeepTheirRowsApart() throws {
        func rows(_ kinds: [String]) throws -> [(id: String, title: String)] {
            var plan = F.plan(52, "Session", files: kinds)
            for index in kinds.indices {
                plan.elements?[index].id = 7
                plan.elements?[index].type = kinds[index]
            }
            return try #require(F.layout([plan]).undated.first).files(courseId: 1).map { ($0.id, $0.file.resource.title) }
        }
        let before = try rows(["Discussion", "Note"]), after = try rows(["Note", "Discussion"])
        try #require(before.count == 2)
        for row in before {
            #expect(after.first { $0.id == row.id }?.title == row.title)
        }
    }

    /// The heading's name can come from another of its plans, or from no plan at all. Undated plans have the same headings.
    @Test(arguments: [true, false]) func aSearchFindsEveryPlanUnderTheHeadingItNames(dated: Bool) throws {
        func plan(_ id: Int, _ day: Int, topic: String) -> PlanPreview {
            F.plan(id, "Session", start: dated ? "2026-10-\(day)T10:00:00Z" : nil, stop: dated ? "2026-10-\(day)T12:00:00Z" : nil, topic: (9, topic))
        }
        let plans = [plan(60, 27, topic: "Welfare states"), plan(61, 28, topic: "")]
        try #require(F.layout(plans).sections.map(\.entries.count) == [2])
        #expect(F.layout(plans, query: "Welfare states").entriesInOrder.map(\.id) == [60, 61])
    }
}
