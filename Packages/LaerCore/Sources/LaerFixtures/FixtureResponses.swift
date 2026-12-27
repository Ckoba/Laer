#if DEBUG
import Foundation
import LaerCore

/// Synthetic itslearning route bodies. The caller supplies fixture mode and any simulated write state.
public struct FixtureResponses: Sendable {
    public static let site = Site(
        shortName: "example", title: "Example Institution",
        baseURL: URL(string: "https://example.itslearning.com")!, customerId: 1)

    private let scheduledLectures: Bool
    private let showcase: Bool
    private let stress: Bool
    private let paginatedMessages: Bool
    private let manyTopics: Bool
    private let semester: SemesterFixtures?

    public init(
        scheduledLectures: Bool = false, showcase: Bool = false, stress: Bool = false, paginatedMessages: Bool = false,
        manyTopics: Bool = false, semester: SemesterFixtures? = nil
    ) {
        self.scheduledLectures = scheduledLectures
        self.showcase = showcase
        self.stress = stress
        self.paginatedMessages = paginatedMessages
        self.manyTopics = manyTopics
        self.semester = semester
    }

    public func readBody(
        for request: ReadRequest,
        sentMessages: () -> [String] = { [] },
        isStarred: (Int, Bool) -> Bool = { _, initially in initially }
    ) -> String? {
        if let body = semester?.body(for: request, isStarred: isStarred) { return body }
        if scheduledLectures, let lectures = ScheduledLectureFixtures.body(for: request) { return lectures }
        if showcase, let body = ShowcaseFixtures.body(for: request, isStarred: isStarred) { return body }
        if stress, let stressed = StressFixtures.body(for: request) { return stressed }
        if manyTopics, let body = ManyTopicsFixtures.body(for: request) { return body }
        switch request.routeTemplate {
        case "person/v1":
            return #"{"PersonId": 1001, "FullName": "Alex Example", "TimeZoneId": "\#(Self.profileZone.windowsId)"}"#
        case "courses/v4":
            return Self.page(#"""
            {"CourseId": 11, "Title": "Course one", "CourseCode": "C-101", "Url": "/main.aspx?CourseID=11"},
            {"CourseId": 12, "Title": "Course two", "CourseCode": "C-102", "Url": "/main.aspx?CourseID=12"},
            {"CourseId": 13, "Title": "Empty course"}
            """#, count: 3)
        case "courses/{id}/stream/v1":
            if request.path.contains("/13/") { return Self.page("", count: 0) }
            return Self.page(#"""
            {"NotificationId": 501, "ElementId": 702, "Text": "Week two reading is posted.", "PublishedDate": "2026-10-20T08:00:00Z",
             "PublishedBy": {"FullName": "Sam Teacher", "ProfileImageUrl": "\#(FixtureAvatarPaths.samPath)"}, "Url": "/note/501"},
            {"NotificationId": 502, "ElementId": 0, "Text": "Room change for Thursday.", "PublishedDate": "2026-10-18T08:00:00Z",
             "PublishedBy": {"FullName": "Sam Teacher"}}
            """#, count: 2)
        case "courses/{id}/resources/v1":
            if request.path.contains("/13/") { return #"{"Resources": \#(Self.page("", count: 0))}"# }
            return #"""
            {"Resources": \#(Self.page(#"""
            {"ElementId": 701, "ElementType": "Folder", "Title": "Week one", "LearningObjectId": 0, "LearningObjectInstanceId": 0},
            {"ElementId": 702, "ElementType": "LearningToolElement", "Title": "Syllabus.pdf",
             "LearningObjectId": 0, "LearningObjectInstanceId": 0},
            {"ElementId": 703, "ElementType": "LearningToolElement", "Title": "Course page", "Url": "/page/703", "LearningObjectId": 0, "LearningObjectInstanceId": 0}
            """#, count: 3))}
            """#
        case "courses/{id}/resources/search/v1":
            guard request.path.contains("/11/"),
                  request.query.contains(where: { $0.name == "searchText" && $0.value?.lowercased() == "syllabus" })
            else { return #"{"Resources": \#(Self.page("", count: 0))}"# }
            return #"""
            {"Resources": \#(Self.page(#"""
            {"ElementId":702,"ElementType":"LearningToolElement","Title":"Syllabus.pdf","CourseId":11,"LearningObjectId":0,"LearningObjectInstanceId":0},
            {"ElementId":799,"ElementType":"LearningToolElement","Title":"Fieldwork syllabus.pdf","CourseId":11,"LearningObjectId":0,"LearningObjectInstanceId":0}
            """#, count: 2))}
            """#
        case "courses/{id}/folders/{id}/resources/v1":
            return #"""
            {"Resources": \#(Self.page(#"""
            {"ElementId": 704, "ElementType": "LearningToolElement", "Title": "Notes.pdf",
             "LearningObjectId": 0, "LearningObjectInstanceId": 0}
            """#, count: 1))}
            """#
        case "tasks/v1":
            return Self.page(#"""
            {"TaskId": 801, "Title": "Essay draft", "LocationId": 11, "LocationTitle": "Course one",
             "ElementId": 70, "ElementType": "LearningToolElement", "Deadline": "\#(Self.openDeadline)", "Status": "Not submitted"},
            {"TaskId": 802, "Title": "Reading quiz", "LocationId": 12, "LocationTitle": "Course two", "Homework": true}
            """#, count: 2)
        case "course/{id}/plans/all/v1":
            let weekOne = #"""
              {"id": 601, "title": "Week one", "start": "\#(Self.planDate(Self.weekOneStart))", "stop": "\#(Self.planDate(Self.weekOneEnd))",
               "displayDescription": "<p>Introduction and <b>reading</b>.</p>", "courseId": 0, "orderNumber": 1,
               "elements": [{"id": 702, "title": "Syllabus.pdf", "isResource": true}, {"id": 701, "title": "Week one", "isFolder": true}]}
            """#
            let lecture = #"""
            {"id": 602, "title": "Lecture", "courseId": 0, "orderNumber": 2,
             "start": "\#(Self.planDate(Self.lectureStart))", "stop": "\#(Self.planDate(Self.lectureEnd))"}
            """#
            return Self.plansPage(request.path.contains("/11/") ? [weekOne, lecture] : [weekOne])
        case "course/{id}/plans/{planId}/v2":
            // The plan's own route: every column the course shows, the built-in ones empty, and a
            // teacher's text column holding the reading list.
            guard request.path.hasSuffix("/plans/601/v2") else { return #"{"id": 0, "fields": null}"# }
            return #"""
            {"id": 601, "courseId": 0, "fields": [
              {"columnId": 1, "headingText": "Title", "text": null, "isPlainText": false, "type": 3, "order": 1},
              {"columnId": 2, "headingText": "Description", "text": null, "isPlainText": false, "type": 4, "order": 2},
              {"columnId": 3, "headingText": "Resources", "text": null, "isPlainText": false, "type": 8, "order": 3},
              {"columnId": 4, "headingText": "Readings", "text": "Author, A. (2020), Example Book, pp. 1-10\nAuthor, B. & C. (2021), Example Article (text uploaded)\n",
               "isPlainText": true, "type": 0, "order": 4},
              {"columnId": 5, "headingText": "Notes", "text": " ", "isPlainText": true, "type": 0, "order": 5}
            ]}
            """#
        case "courses/{id}/topics/v1":
            return Self.page("", count: 0)
        default:
            return ParityFixtures.body(
                for: request, stress: stress, paginatedMessages: paginatedMessages, sentMessages: sentMessages, isStarred: isStarred
            )
        }
    }

    /// A week from now, so the essay assignment is still open whenever the tests run.
    static var openDeadline: String {
        date(days: 7, hours: 22)
    }

    public static func page(_ items: String, count: Int) -> String {
        #"{"EntityArray": [\#(items)], "Total": \#(count), "CurrentPageIndex": 0, "PageSize": 100}"#
    }

    /// A page of the plans route, which alone among the routes uses camelCase keys.
    public static func plansPage(_ plans: [String]) -> String {
        #"{"entityArray":[\#(plans.joined(separator: ","))],"total":\#(plans.count),"currentPageIndex":0,"pageSize":100}"#
    }

    public static func writeBody(for request: WriteRequest) -> String {
        switch request.routeTemplate {
        case "instantmessages/v2":
            #"""
            {"InstantMessageThreadId": 300, "Name": "Group work", "SortIndex": 901, "LastReadInstantMessageId": 13,
             "LastMessage": {"MessageId": 13, "Text": "Sent from Laer", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-10-31T09:00:00Z"}}
            """#
        case "instantmessages/attachment/v1":
            #"[{"m_Item1": "00000000-0000-0000-0000-000000000001", "m_Item2": "attachment.pdf"}]"#
        case "instantmessages/{id}/v1", "instantmessages/togglemessagestar/{id}/v1":
            #"{"MessageId": 11, "Text": "Here is the outline.", "IsDeleted": \#(request.method == .delete), "IsStarred": true}"#
        case "fileupload/temp/v1":
            #"{"FileRepoId": "repo-1", "SignedFileRepoId": "signed-1", "Name": "answer.pdf", "MimeType": "application/pdf"}"#
        case "assignments/{id}/answers/v1":
            #"{"AnswerId": 900}"#
        case "lightbulletins/{id}/comments/v2":
            #"{"Id": 77, "CommentText": "Thanks", "AllowEditComment": true, "AllowDeleteComment": true, "Author": {"PersonId": 1001, "FullName": "Alex Example"}}"#
        default:
            ""
        }
    }

    static func date(days: Int = 0, hours: Double = 0) -> String {
        relativeDate(days: days, hours: hours).ISO8601Format()
    }

    static func planDate(days: Int = 0, hours: Double = 0) -> String {
        planDate(relativeDate(days: days, hours: hours))
    }

    /// A wall clock time some days from today, the same whether or not the clocks change in between.
    /// Negative hours count back from midnight.
    static func relativeDate(days: Int, hours: Double, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let daysInHours = (hours / 24).rounded(.down)
        let minutes = Int((hours - daysInHours * 24) * 60)
        let day = calendar.date(byAdding: .day, value: days + Int(daysInHours), to: calendar.startOfDay(for: now))!
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)!
    }

    static let lectureStart = ISO8601DateFormatter().date(from: "2026-11-02T13:00:00Z")!
    static let lectureEnd = lectureStart.addingTimeInterval(3600)
    private static let weekOneStart = ISO8601DateFormatter().date(from: "2026-10-05T00:00:00Z")!
    private static let weekOneEnd = ISO8601DateFormatter().date(from: "2026-10-11T00:00:00Z")!

    /// Choose a profile with a different offset on the fixture lecture date, even on a Mac in Central Europe.
    private static let profileZone: (windowsId: String, zone: TimeZone) = {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        if berlin.secondsFromGMT(for: lectureStart) != TimeZone.current.secondsFromGMT(for: lectureStart) {
            return ("W. Europe Standard Time", berlin)
        }
        return ("Tokyo Standard Time", TimeZone(identifier: "Asia/Tokyo")!)
    }()

    /// The zone of the fixture profile, which the plans route writes its times in.
    public static var profileTimeZone: TimeZone { profileZone.zone }

    /// The plans route labels the profile's wall clock with a literal UTC offset.
    static func planDate(_ instant: Date, in zone: TimeZone = profileTimeZone) -> String {
        let wallClock = instant.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: instant)))
        return wallClock.ISO8601Format().dropLast() + "+00:00"
    }
}

/// Relative image URLs returned by the synthetic routes.
enum FixtureAvatarPaths {
    static let samPath = "/fixture-avatars/sam.png"
    static let kimPath = "/fixture-avatars/kim.png"

    /// A JSON member with a leading comma that gives the named person their picture, or nothing.
    static func field(for name: String) -> String {
        switch name {
        case "Sam Teacher": #", "ProfileImageUrl": "\#(samPath)""#
        case "Kim Example": #", "ProfileImageUrl": "\#(kimPath)""#
        default: ""
        }
    }
}

#endif
