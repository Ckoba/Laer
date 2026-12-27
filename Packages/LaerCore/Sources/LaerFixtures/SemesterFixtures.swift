#if DEBUG
import Foundation
import LaerCore

/// A university student's semester, for persona checks (`docs/personas.md`): four courses that are
/// each organised differently, with lectures, exercise classes, readings and teacher posts around today.
/// Switched on with `-LaerFixtureSemester teaching` or `exams` beside fixture mode. Only the shapes
/// follow real courses; every name, text and place is invented.
public struct SemesterFixtures: Sendable {
    public enum Phase: String, Sendable { case teaching, exams }

    /// What a fixture file holds, so fixture mode can draw it.
    public struct File: Sendable, Equatable {
        public enum Kind: Sendable { case slides, reading, exercise }
        public let id: Int
        public let name: String
        public let kind: Kind
        /// The session the file belongs to, or the file's own subject.
        public let subject: String
        public let points: [String]
        /// The real file, in a semester read from a folder. nil is drawn.
        public var url: URL?
        /// The page's HTML, for an element that is a page and not a file.
        var page: String?
        var type = "LearningToolElement"
    }

    struct Session {
        let id: Int
        let title: String
        let topic: Int?
        /// nil for a plan without a date.
        let start: Date?
        let hours: Double
        let room: String
        var note: String?
        var readings: String?
        var files: [File]
        var isExercise = false
        var end: Date? { start?.addingTimeInterval(hours * 3600) }
    }

    struct Course {
        let id: Int
        let name: String
        let code: String
        let teacher: String
        let topics: [String]
        var sessions: [Session]
        var loose: [File]
        var isActive = true
        /// The course as its folder describes it; nil for an invented one.
        var folder: SemesterFolder.Course?
    }

    let phase: Phase
    let now: Date
    private let calendar: Calendar
    private let monday: Date
    private let termLabel: String
    private(set) var courses: [Course] = []
    private(set) var folder: SemesterFolder?
    /// What the person changed, in a semester read from a folder.
    public private(set) var writes: SemesterWrites?

    /// - Parameter questionsIn: days until one more session, with no files, in the methods course.
    public init(phase: Phase, questionsIn days: Int? = nil, now: Date = Date(), calendar: Calendar = .current) {
        self.phase = phase
        self.now = now
        self.calendar = calendar
        var weeks = calendar
        weeks.firstWeekday = 2
        let today = calendar.startOfDay(for: now)
        monday = weeks.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let year = calendar.component(.year, from: now)
        termLabel = "autumn \(year)"
        courses = [governance(), economy(), methods(), environment(), archived()]
        if let days {
            courses[2].sessions.append(Session(id: 33_900, title: "Questions before the exam", topic: nil,
                                               start: FixtureResponses.relativeDate(days: days, hours: 10, now: now, calendar: calendar), hours: 2, room: "D14", files: []))
        }
    }

    /// The semester a folder on this Mac describes (`SemesterFolder`), on its own dates.
    public init(folder url: URL, writes: SemesterWrites? = nil, now: Date = Date()) throws {
        self.init(phase: .exams, now: now)
        let folder = try SemesterFolder.read(url)
        self.folder = folder
        self.writes = writes
        courses = folder.courses.map { Self.course($0, in: url) }
    }

    private static func course(_ course: SemesterFolder.Course, in folder: URL) -> Course {
        let files = (course.resources ?? []).flatMap(\.all).filter { $0.items == nil }.map { item in
            File(id: item.id, name: item.name, kind: .reading, subject: item.name, points: [course.title],
                 url: item.path.map { folder.appending(path: $0) }, page: item.text, type: item.type ?? "LearningToolElement")
        }
        let byID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let topics = course.topics ?? []
        let sessions = (course.sessions ?? []).map { session in
            let hours = session.start.flatMap { start in session.end.map { $0.timeIntervalSince(start) / 3600 } } ?? 0
            return Session(id: session.id, title: session.title ?? "", topic: session.topic.flatMap(topics.firstIndex),
                           start: session.start, hours: hours, room: "", note: session.description, readings: session.readings,
                           files: (session.files ?? []).compactMap { byID[$0] })
        }
        return Course(id: course.id, name: course.title, code: course.code ?? "", teacher: "", topics: topics, sessions: sessions,
                      loose: files, isActive: course.isActive ?? true, folder: course)
    }

    /// Every file a course shows, by element ID.
    public var files: [Int: File] {
        let all = courses.flatMap { $0.loose + $0.sessions.flatMap(\.files) }
        return Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Courses

    /// Week 1 to 13 of teaching; the current week is week 9, or three weeks after the last in the exams.
    private func date(week: Int, weekday: Int, hour: Double) -> Date {
        let currentWeek = phase == .teaching ? 9 : 16
        let day = calendar.date(byAdding: .day, value: (week - currentWeek) * 7 + weekday - 1, to: monday)!
        return calendar.date(bySettingHour: Int(hour), minute: Int(hour * 60) % 60, second: 0, of: day)!
    }

    /// Lecture topics with many plans each, exercise classes and team discussions running beside them.
    private func governance() -> Course {
        let id = 31
        let topics = ["How cities are organised", "Steering and coordination", "Budgets", "Citizens and participation",
                      "Leadership and change", "Exercise classes", "Team discussions"]
        let lectures: [(String, Int, [String], [String])] = [
            ("What a city government does", 0, [], ["Three jobs: serve, plan, decide", "Who is accountable to whom", "The Northport case"]),
            ("Departments, boards and agencies", 0, ["Marlow and Finch (2012), Boards in practice, chapter 8.pdf"], ["Departments follow sectors", "Boards bring in outsiders", "Agencies trade control for expertise"]),
            ("Districts and the region", 0, ["Okello (2016), Variations in district rule.pdf"], ["Size and closeness pull apart", "Shared services", "When districts merge"]),
            ("Ways of steering", 1, ["Hale et al. (2017a), Steering public services, ch. 2+6.pdf", "Brandt 1989 Agencies at work.pdf"], ["Rules, contracts, trust", "Each way has blind spots", "Mixing without muddle"]),
            ("Coordination across sectors", 1, ["Lindqvist and Moe 2013, How organisations hang together.pdf"], ["Hierarchy, market, network", "Coordination costs", "The waterfront project"]),
            ("Budgets I: who gets what", 2, ["Pereira (2016), The power of last year, pp. 99-115 (1).pdf"], ["Last year is the best guide", "Spenders and guardians", "Cuts are not growth in reverse"]),
            ("Budgets II: cutting back", 2, [], ["Across the board or targeted", "Who carries the cost", "Timing matters"]),
            ("Measuring results", 1, ["Vance (2008), What quality means, p. 78-101.pdf"], ["What gets counted", "Gaming the numbers", "Measures people trust"]),
            ("Citizens as co-producers", 3, ["Hale et al. (2017a), Steering public services, ch. 2+6.pdf", "Morrow 1970 Speak up or leave.pdf"], ["Voice and exit", "Who turns up", "Co-production is work"]),
            ("Digital services", 3, ["Adeyemi_Holm_2024.pdf", "Strand_2023.pdf"], ["Self-service moves work to citizens", "Who is left out", "Automated decisions"]),
            ("Leading public organisations", 4, ["Hale et al 2017b Leadership.pdf", "Reed_2009_Chapter_9.pdf"], ["Goals people believe in", "Leading professionals", "Distance and visibility"]),
            ("Leading change", 4, ["Reed_2009_Chapter_13.pdf"], ["Why change stalls", "Small wins", "Letting go"]),
            ("Closing lecture", 4, [], ["The course in one picture", "What the exam asks", "Your questions"]),
        ]
        var sessions: [Session] = []
        for (index, lecture) in lectures.enumerated() {
            let number = index + 1
            var files = lecture.2.enumerated().map { offset, name in
                File(id: id * 10_000 + number * 10 + offset, name: name, kind: .reading, subject: lecture.0, points: lecture.3)
            }
            // Teachers post slides shortly before the lecture, so later ones have only their readings.
            if isPosted(week: number, weekday: 2) {
                files.append(File(id: id * 10_000 + number * 10 + 9, name: "L\(number)_\(lecture.0.split(separator: " ").last!).pdf",
                                  kind: .slides, subject: lecture.0, points: lecture.3))
            }
            sessions.append(Session(
                id: id * 1_000 + number, title: "Lecture \(number): \(lecture.0)", topic: lecture.1,
                start: date(week: number, weekday: 2, hour: 10), hours: 2, room: "A1A",
                note: number == 4 ? "<p>Please ignore chapter 6 in Hale et al. (2017a). It is on the reading list for lecture 9.</p>"
                    : number == 9 ? "<p>Only chapter 6 in Hale et al. (2017a) is on the reading list for this lecture.</p>" : nil,
                files: files))
            if number.isMultiple(of: 2) {
                let turn = number / 2
                sessions.append(Session(
                    id: id * 1_000 + 100 + turn, title: "Exercise \(turn): \(lecture.0)", topic: 5,
                    start: date(week: number, weekday: 4, hour: 12), hours: 2, room: "B31",
                    note: turn == 5 ? "<p>Moved to <b>B22</b> for team 1. Team 2 stays in B31.</p>" : nil,
                    files: isPosted(week: number, weekday: 4) ? [File(
                        id: id * 10_000 + 1_000 + turn * 10, name: "Exercise \(turn).pdf", kind: .exercise,
                        subject: lecture.0, points: lecture.3)] : [],
                    isExercise: true))
            }
            if [5, 7, 9].contains(number) {
                let turn = (number - 3) / 2
                sessions.append(Session(
                    id: id * 1_000 + 200 + turn, title: "Team discussion \(turn)", topic: 6,
                    start: date(week: number, weekday: 3, hour: 10), hours: 4, room: "C5",
                    files: [
                        File(id: id * 10_000 + 2_000 + turn * 10, name: "case_study_harbour_office(original).pdf", kind: .reading,
                             subject: "The harbour office case", points: ["An agency under pressure", "Two reforms, one staff", "What the citizens saw"]),
                        File(id: id * 10_000 + 2_001 + turn * 10, name: "0\(turn)_Teamdiscussion.pdf", kind: .exercise,
                             subject: "The harbour office case", points: ["Describe the problem", "Choose a way of steering", "Defend it in plenary"]),
                    ], isExercise: true))
            }
        }
        return Course(
            id: id, name: "Urban Governance and Organisation", code: "XMPL101-1", teacher: "Ingrid Example", topics: topics,
            sessions: sessions,
            loose: [File(id: 319_001, name: "UGO reading list_updated.pdf", kind: .reading, subject: "Reading list", points: ["Lectures 1 to 5", "Lectures 6 to 10", "Lectures 11 to 13"])])
    }

    /// Two lectures a week in one long topic, each with a problem set and its answers, and the reading only
    /// a citation in a text column.
    private func economy() -> Course {
        let id = 32
        let names = ["Introduction", "Scarcity and choice 1", "Scarcity and choice 2", "Efficiency and fairness", "Firms and prices 1",
                     "Firms and prices 2", "Supply and demand", "Fair shares, old favours and the limits of what markets should sell",
                     "Education and skills", "Ageing cities", "Migration", "Crisis and serious tension in open economies",
                     "Technology and work"]
        let sessions = names.enumerated().map { index, name in
            let number = index + 1
            var files: [File] = []
            let points = ["The question: \(name.lowercased())", "A model with two households", "What the model leaves out"]
            if isPosted(week: number, weekday: 1) {
                files = [
                    File(id: id * 10_000 + number * 10, name: "Session \(number)\(number % 3 == 0 ? " v2" : "").pdf", kind: .slides, subject: name, points: points),
                    File(id: id * 10_000 + number * 10 + 1, name: "Problem Set \(number) Answers.pdf", kind: .exercise, subject: name, points: points),
                    File(id: id * 10_000 + number * 10 + 2, name: "Problem Set \(number).pdf", kind: .exercise, subject: name, points: points),
                ]
            }
            return Session(
                id: id * 1_000 + number, title: "Session \(number) - \(name)", topic: number < 8 ? 0 : 1,
                start: date(week: number, weekday: 1, hour: 14), hours: 2, room: "C4",
                note: "<p>We look at \(name.prefix(1).lowercased() + name.dropFirst()) with one simple model.</p>",
                readings: "Read Harbour Textbook \(number).1-\(number).6\nWinther, S. (20\(10 + number)), The Price of Everything, pp. \(number * 14)-\(number * 14 + 22)",
                files: files)
        }
        return Course(
            id: id, name: "Political Economy of Cities", code: "XMPL201-1", teacher: "Tomas Example",
            topics: ["Economics part", "Politics part"], sessions: sessions,
            loose: [File(id: 329_001, name: "Old exam 1.pdf", kind: .exercise, subject: "Old exam", points: ["Short answers", "One model", "One essay"]),
                    File(id: 329_002, name: "Old exam 1 answers.pdf", kind: .exercise, subject: "Old exam answers", points: ["Short answers", "One model", "One essay"])])
    }

    /// A Danish-language course where every session is a topic of its own.
    private func methods() -> Course {
        let id = 33
        let names = ["Hvad er et feltstudie?", "Spørgsmål og undren", "Adgang til felten", "Observation", "Interviewet",
                     "Feltnoter", "Kodning af noter", "Etik og samtykke", "Fra noter til argument", "Skriveværksted",
                     "Kvalitet og troværdighed", "Fremlæggelser", "Afrunding"]
        let sessions = names.enumerated().map { index, name in
            let number = index + 1
            let points = ["Hvorfor spørge sådan?", "Et eksempel fra havnekvarteret", "Øvelse to og to"]
            return Session(
                id: id * 1_000 + number, title: "\(number). gang: \(name)", topic: index,
                start: date(week: number, weekday: 3, hour: 8.25), hours: 1.75, room: "D14",
                note: number == 10 ? "<p>AFLYST på grund af sygdom. Vi tager skriveværkstedet ugen efter.</p>" : "<p>Læs teksten inden timen, og tag én feltnote med.</p>",
                files: [File(id: id * 10_000 + number * 10, name: "Sørensen-Eksempel (2019), Håndbog i feltarbejde, kap. \(number).pdf",
                             kind: .reading, subject: name, points: points)])
        }
        return Course(id: id, name: "Kvalitativ metode og feltarbejde", code: "XMPL401-1", teacher: "Åse Eksempel",
                      topics: names, sessions: sessions, loose: [])
    }

    /// No topics: every file sits loose in the course, and half the plans are consultations without files.
    private func environment() -> Course {
        let id = 34
        let names = ["Rivers and people", "The smoke years", "Who owns the shore", "Parks for whom", "Waste", "Noise", "After the flood"]
        var sessions = names.enumerated().map { index, name in
            Session(id: id * 1_000 + index + 1, title: "\(index + 1). \(name)", topic: nil,
                    start: date(week: index + 1, weekday: 4, hour: 8), hours: 2, room: "A1A", files: [])
        }
        sessions += (1...4).map { turn in
            Session(id: id * 1_000 + 50 + turn, title: "Personal consultations \(turn) (by appointment)", topic: nil,
                    start: date(week: 8 + turn, weekday: 4, hour: 8), hours: 2, room: "A1A", files: [])
        }
        var loose = names.enumerated().map { index, name in
            File(id: id * 10_000 + index, name: "EH slides lecture \(index + 1) \(termLabel.suffix(4)).pdf", kind: .slides, subject: name,
                 points: ["What people saw", "What they wrote down", "What changed"])
        }
        loose += ["Castell & Nyholm JournalOfRivers (2013 Parties Dams and Promises.pdf", "Ward 2009 Unfinished Shore pages 77 to 104.pdf",
                  "\(termLabel) home assignment and syllabus ENVIRONMENTAL HISTORY v3.pdf"].enumerated().map { index, name in
            File(id: id * 10_000 + 100 + index, name: name, kind: .reading, subject: "Living with water", points: ["Dams and promises", "The unfinished shore", "Reading the archive"])
        }
        return Course(id: id, name: "Environmental History", code: "XMPL501-1", teacher: "Tomas Example", topics: [], sessions: sessions, loose: loose)
    }

    private func archived() -> Course {
        Course(id: 35, name: "Introduction to Statistics", code: "XMPL301-1", teacher: "Ingrid Example", topics: [], sessions: [],
               loose: [File(id: 350_001, name: "Formula sheet.pdf", kind: .exercise, subject: "Formula sheet", points: ["Mean and spread", "Intervals", "Tests"])],
               isActive: false)
    }

    private func isPosted(week: Int, weekday: Int) -> Bool {
        date(week: week, weekday: weekday, hour: 0) <= now.addingTimeInterval(2 * 86_400)
    }

    // MARK: Routes

    func title(_ course: Course) -> String {
        if let folder = course.folder { return folder.title }
        return "\(course.name), \(course.isActive ? termLabel : "spring \(termLabel.suffix(4))").  Northport. (\(course.code))"
    }

    private func course(in path: String) -> Course? {
        guard let range = path.range(of: #"/courses?/(\d+)/"#, options: .regularExpression),
              let id = Int(path[range].filter(\.isNumber)) else { return nil }
        return courses.first { $0.id == id }
    }

    func body(for request: ReadRequest, isStarred: (Int, Bool) -> Bool) -> String? {
        let course = course(in: request.path)
        if let folder, let body = body(for: request, in: folder, course: course) { return body }
        switch request.routeTemplate {
        case "courses/v4":
            return page(courses.map { course in
                var item: [String: Any] = ["CourseId": course.id, "Title": title(course), "CourseCode": course.code, "Url": "/main.aspx?CourseID=\(course.id)"]
                item["LastUpdatedUtc"] = course.folder?.updated.map(stamp)
                return item
            })
        case "courses/cards/starred/v1":
            return page(courses.filter { writes?.state.courseStars[$0.id] ?? isStarred($0.id, $0.isActive) }.map { ["CourseId": $0.id, "IsFavouriteCourse": true] })
        case "course/{id}/plans/all/v1":
            return FixtureResponses.plansPage(course.map(plans) ?? [])
        case "course/{id}/plans/{planId}/v2":
            guard let readings = course?.sessions.first(where: { request.path.hasSuffix("/plans/\($0.id)/v2") })?.readings else {
                return #"{"id": 0, "fields": null}"#
            }
            return json(["id": 0, "courseId": 0, "fields": [
                ["columnId": 1, "headingText": "Title", "isPlainText": false, "type": 3, "order": 1],
                ["columnId": 4, "headingText": "Learning elements", "text": readings, "isPlainText": true, "type": 0, "order": 4],
            ]] as [String: Any])
        case "courses/{id}/topics/v1":
            return page((course?.topics ?? []).enumerated().map { index, name in
                ["TopicId": course!.id * 100 + index, "TopicName": name, "FolderId": course!.id * 100 + index]
            })
        case "courses/{id}/resources/v1":
            return course.map { resources($0) }
        case "courses/{id}/folders/{id}/resources/v1":
            guard let course, let folder = request.path.split(separator: "/").compactMap({ Int($0) }).last else { return nil }
            if let resources = course.folder?.resources {
                return listing((resources.flatMap(\.all).first { $0.id == folder }?.items ?? []).map { element($0, in: course) })
            }
            return listing(course.sessions.filter { $0.topic.map { course.id * 100 + $0 } == folder }.flatMap(\.files).map(element))
        case "courses/{id}/resources/search/v1":
            let query = request.query.first { $0.name == "searchText" }?.value ?? ""
            let found = (course.map { $0.folder == nil ? $0.loose + $0.sessions.flatMap(\.files) : $0.loose } ?? []).filter { $0.name.localizedStandardContains(query) }
            return listing(found.map { element($0).merging(["CourseId": course!.id]) { $1 } })
        case "calendar/events/v1":
            return page(courses.flatMap(events))
        case "courses/{id}/calendarevents/v1":
            return page((course.map(events) ?? []).map { event in
                var event = event
                event["Id"] = event.removeValue(forKey: "EventId")
                return event
            })
        case "courses/{id}/bulletins/v1":
            return page(course.map(posts) ?? [])
        case "lightbulletins/{id}/comments/v1":
            return page([])
        case "courses/{id}/stream/v1":
            return page(course.map(stream) ?? [])
        case "notifications/v2":
            return page([["NotificationId": 1, "Text": "Assessment is available for Podcast assignment 1", "IsRead": false,
                          "PublishedDate": stamp(now.addingTimeInterval(-2 * 86_400)), "PublishedBy": ["FullName": "Ingrid Example"]]])
        case "tasks/v1":
            return page(tasks)
        case "assignments/{id}/v1" where request.path.contains("/310901/"):
            return json(["ElementId": 310_901, "Title": "Podcast assignment 2", "SubmissionType": "Group", "Deadline": stamp(podcastDeadline),
                         "Text": "<p>Record a podcast of <b>8 to 10 minutes</b> on one case from the team discussions. Hand in one file per group.</p>"])
        case "instantmessages/messagethreads/unread/count/v1":
            return "1"
        case "instantmessages/messagethreads/v4":
            return threads
        case "instantmessages/messagethreads/{id}/messages/v3":
            // Each thread's own messages, so an opened conversation holds nothing from another fixture.
            let messages = request.path.contains("/300/") ? groupMessages : request.path.contains("/301/") ? teacherMessages : []
            return json(["HasMore": false, "Messages": ["EntityArray": messages, "Total": messages.count]] as [String: Any])
        default:
            return nil
        }
    }

    private func plans(_ course: Course) -> [String] {
        let dated = course.sessions.map { session in
            FixturePlans.plan(
                id: session.id, title: session.title.isEmpty ? nil : session.title, start: session.start, stop: session.end, description: session.note,
                topic: session.topic.map { (id: course.id * 100 + $0, name: course.topics[$0]) },
                resources: session.files.map { ($0.id, $0.name) })
        }
        guard !course.sessions.isEmpty, course.folder == nil else { return dated }
        let information = FixturePlans.plan(id: course.id * 1_000 + 900, title: "Course information", start: nil, stop: nil,
                                            resources: course.loose.prefix(1).map { ($0.id, $0.name) })
        // Some teachers leave an empty plan behind.
        let untitled = FixturePlans.plan(id: course.id * 1_000 + 901, start: nil, stop: nil)
        return dated + [information] + (course.id == 32 ? [untitled] : [])
    }

    private func events(_ course: Course) -> [[String: Any]] {
        if let folder = course.folder {
            let planned = (folder.sessions ?? []).compactMap { session -> SemesterFolder.Booking? in
                guard let title = session.booking, let start = session.start, let end = session.end else { return nil }
                return .init(id: session.id, title: title, start: start, end: end)
            }
            return (planned + (folder.bookings ?? [])).map {
                ["EventId": $0.id, "EventTitle": $0.title, "EventType": "Course", "CourseId": course.id, "LocationId": course.id,
                 "LocationTitle": title(course), "FromDate": stamp($0.start), "ToDate": stamp($0.end)]
            }
        }
        func event(_ id: Int, _ kind: String, _ room: String, _ start: Date, _ end: Date) -> [String: Any] {
            ["EventId": id, "EventTitle": "\(kind) - Northport \(room)", "EventType": "Course", "CourseId": course.id, "LocationId": course.id,
             "LocationTitle": title(course), "FromDate": stamp(start), "ToDate": stamp(end)]
        }
        var events = course.sessions.compactMap { session in
            session.start.map { event(session.id, session.isExercise ? "Team 2 - Exercises" : "Lecture", session.room, $0, session.end!) }
        }
        // A room stays booked after the last lecture, with no plan behind it.
        if course.id == 31 {
            let (week, weekday) = phase == .teaching ? (10, 5) : (17, 1)
            events.append(event(31_990, "Lecture", "A1A", date(week: week, weekday: weekday, hour: 16), date(week: week, weekday: weekday, hour: 18)))
        }
        return events
    }

    /// The course stream in the site's shapes: a teacher post is "Unknown" with its bulletin, a file
    /// notice is a `LearningToolElement`, and a folder notice is "Unknown" linking to Resources.
    private func stream(_ course: Course) -> [[String: Any]] {
        let host = "https://example.itslearning.com"
        let by: [String: Any] = ["FullName": course.teacher]
        func name(_ post: [String: Any]) -> String { (post["PublishedBy"] as? [String: String])?["FullName"] ?? course.teacher }
        var items: [(Date, [String: Any])] = posts(course).map { post in
            let date = post["PublishedDate"] as! String
            return (ISO8601DateFormatter().date(from: date) ?? now, [
                "NotificationId": post["LightBulletinId"]!, "ElementId": 0, "ElementType": "Unknown",
                "Text": "\(name(post)) posted an update in \(title(course))", "LocationTitle": title(course),
                "Url": "\(host)/ContentArea/ContentArea.aspx?LocationID=\(course.id)",
                "ContentUrl": "\(host)/Course/Course.aspx?CourseId=\(course.id)",
                "LightBulletin": ["Text": post["Text"]!], "PublishedDate": date, "PublishedBy": post["PublishedBy"]!])
        }
        if let folder = course.folder {
            items += (folder.updates ?? []).map { update in
                let link = update.file.map { "LearningToolElement/ViewLearningToolElement.aspx?LearningToolElementId=\($0)" } ?? "Resources?CourseID=\(course.id)"
                return (update.date, [
                    "NotificationId": update.id, "ElementId": update.file ?? 0, "ElementType": update.file == nil ? "Unknown" : "LearningToolElement",
                    "Text": update.text, "LocationTitle": title(course), "Url": "\(host)/main.aspx?CourseID=\(course.id)",
                    "ContentUrl": "\(host)/\(link)", "PublishedDate": stamp(update.date), "PublishedBy": ["FullName": update.by]])
            }
            return items.sorted { $0.0 > $1.0 }.map(\.1)
        }
        let started = course.sessions.compactMap { session in session.start.flatMap { $0 < now ? (session, $0) : nil } }
        for (session, start) in started.filter({ !$0.0.files.isEmpty }).suffix(5) {
            let posted = start.addingTimeInterval(-7_200)
            items.append((posted, [
                "NotificationId": session.id, "ElementId": session.files[0].id, "ElementType": "LearningToolElement",
                "Text": "\(course.teacher) added \(session.files[0].name) in \(title(course))", "LocationTitle": title(course),
                "Url": "\(host)/main.aspx?CourseID=\(course.id)",
                "ContentUrl": "\(host)/LearningToolElement/ViewLearningToolElement.aspx?LearningToolElementId=\(session.files[0].id)",
                "PublishedDate": stamp(posted), "PublishedBy": by]))
        }
        if let (_, start) = started.last {
            let posted = start.addingTimeInterval(-86_400)
            items.append((posted, [
                "NotificationId": course.id * 100 + 99, "ElementId": 0, "ElementType": "Unknown",
                "Text": "\(course.teacher) added the folder Exam preparation in \(title(course))", "LocationTitle": title(course),
                "Url": "\(host)/ContentArea/ContentArea.aspx?LocationID=\(course.id)",
                "ContentUrl": "\(host)/Resources?CourseID=\(course.id)",
                "PublishedDate": stamp(posted), "PublishedBy": by]))
        }
        return items.sorted { $0.0 > $1.0 }.map(\.1)
    }

    private func posts(_ course: Course) -> [[String: Any]] {
        if let folder = course.folder {
            return (folder.posts ?? []).map {
                ["LightBulletinId": $0.id, "Text": $0.text, "Pinned": $0.isPinned ?? false, "AllowComments": false, "CommentsCount": 0,
                 "PublishedDate": stamp($0.date), "PublishedBy": ["FullName": $0.by]]
            }
        }
        func post(_ offset: Int, days: Double, _ text: String, pinned: Bool = false) -> [String: Any] {
            ["LightBulletinId": course.id * 100 + offset, "Text": text, "Pinned": pinned, "AllowComments": false, "CommentsCount": 0,
             "PublishedDate": stamp(now.addingTimeInterval(-days * 86_400)), "PublishedBy": ["FullName": course.teacher]]
        }
        // The same survey request arrives in every course of one teacher.
        let survey = "<p>dear all,</p><p>could you be so kind to fill in the course evaluation survey please ? The deadline is on Sunday. Thanks much, it is always useful for us to receive constructive feedback.</p><p>Tomas</p>"
        switch course.id {
        case 31: return [
            post(1, days: 0.2, "<p>Dear all,</p><p>You should have heard by now whether your podcast assignment 1 is approved. If it is not, hand it in again by <b>Friday at 8:00</b>, directly by email to me.</p><p>Best, Ingrid</p>"),
            post(2, days: 3, "<p>Dear students</p><p>For our team discussions on Wednesday I have uploaded a short case. It is also linked to the exam preparation, so please read it before the discussion.</p><p>See you on Wednesday</p>"),
        ]
        case 32: return [
            post(1, days: 1.1, "<p>dear all, Mark the date: next month I will be hosting Professor Edda Sample for two events at the Harbour Institute: 1. A general lecture open to all at 11h15 on 'How ageing transforms the city' (auditorium) 2. A special informal discussion open just to my students at 13h00 (seminar room).</p><p>About the lecture</p><p>Why do some cities keep growing while others stand still? Drawing on a forthcoming book, the lecture follows three harbour cities over sixty years. It shows how the age of the voters changes what a council spends on, and how that in turn changes who moves in. It ends with what this means for cities that are only now starting to age.</p><p>I hope to see many of you there. Tomas</p>"),
            post(2, days: 4, survey),
        ]
        case 33: return [post(1, days: 0.5, "<p>Kære alle</p><p>Timen på onsdag holdes i <b>D20</b> i stedet for D14.</p><p>Mvh Åse</p>")]
        case 34: return [
            post(1, days: 2, "<p>dear all, this Thursday we have the first in-person consultations on the home assignment, first come, first serve. Feedback will also be in person, by appointment in my office.</p>"),
            post(2, days: 4.01, survey),
        ]
        default: return []
        }
    }

    private var podcastDeadline: Date {
        let weeks = phase == .teaching ? 11 : 14
        return date(week: weeks, weekday: 5, hour: 12)
    }

    private var tasks: [[String: Any]] {
        let readings = (8...11).map { number -> [String: Any] in
            ["TaskId": 32_000 + number, "Title": "Read Harbour Textbook \(number).1-\(number).6", "LocationId": 32, "LocationTitle": title(courses[1]),
             "ElementId": 320_900 + number, "ElementType": "CustomActivity", "Status": "NotStarted"]
        }
        return readings + [["TaskId": 31_001, "Title": "Podcast assignment 2", "LocationId": 31, "LocationTitle": title(courses[0]), "ElementId": 310_901,
                            // An assignment's task is a LearningToolElement; CustomActivity tasks open as pages.
                            "ElementType": "LearningToolElement", "Deadline": stamp(podcastDeadline), "Status": phase == .teaching ? "NotStarted" : "Completed"]]
    }

    private func message(_ id: Int, _ by: Int, _ name: String, _ text: String, hours: Double) -> [String: Any] {
        ["MessageId": id, "Text": text, "CreatedBy": by, "CreatedByName": name, "Created": stamp(now.addingTimeInterval(-hours * 3600))]
    }

    private var groupMessages: [[String: Any]] {
        [message(44, 3, "Robin Example", "I can do the intro. Is the case the harbour office one?", hours: 2),
         message(43, 1001, "Alex Example", "Friday at 10 works, library ground floor", hours: 5),
         message(42, 4, "Kim Example", "When do we record the podcast?", hours: 6)]
    }

    private var teacherMessages: [[String: Any]] {
        [message(52, 2, "Ingrid Example", "Yes, that is fine. Send it as one file.", hours: 50),
         message(51, 1001, "Alex Example", "Hi Ingrid, may we hand in the podcast as one audio file for the whole group?", hours: 53)]
    }

    private var threads: String {
        let group = groupMessages, teacher = teacherMessages
        func thread(_ id: Int, _ name: String?, _ people: [(Int, String)], _ messages: [[String: Any]], read: Int) -> [String: Any] {
            var thread: [String: Any] = [
                "InstantMessageThreadId": id, "SortIndex": 900 - id, "LastReadInstantMessageId": read,
                "Participants": (people + [(1001, "Alex Example")]).map { ["PersonId": $0.0, "FullName": $0.1] as [String: Any] },
                "LastMessage": messages[0], "Messages": ["EntityArray": messages, "Total": messages.count]]
            thread["Name"] = name
            return thread
        }
        return json(["Threads": ["EntityArray": [
            thread(300, "Podcast group 7", [(3, "Robin Example"), (4, "Kim Example")], group, read: 43),
            thread(301, nil, [(2, "Ingrid Example")], teacher, read: 52),
        ], "Total": 2], "HasMore": false] as [String: Any])
    }

    private func resources(_ course: Course) -> String {
        if let folder = course.folder { return listing((folder.resources ?? []).map { element($0, in: course) }) }
        func folder(_ id: Int, _ name: String) -> [String: Any] {
            ["ElementId": id, "ElementType": "Folder", "Title": name, "LearningObjectId": 0, "LearningObjectInstanceId": 0]
        }
        let site = [folder(course.id * 100 + 90, "Students' files - students can share and collaborate on files in this folder"),
                    folder(course.id * 100 + 91, "General course information")]
        return listing(site + course.topics.enumerated().map { folder(course.id * 100 + $0, $1) } + course.loose.map(element))
    }

    private func element(_ file: File) -> [String: Any] {
        var element: [String: Any] = ["ElementId": file.id, "ElementType": file.type, "Title": file.name, "LearningObjectId": 0, "LearningObjectInstanceId": 0]
        // The site's own tool ID for a page.
        if file.page != nil { element["LearningToolId"] = 5 }
        return element
    }

    private func element(_ item: SemesterFolder.Item, in course: Course) -> [String: Any] {
        if item.items == nil, let file = course.loose.first(where: { $0.id == item.id }) { return element(file) }
        return ["ElementId": item.id, "ElementType": "Folder", "Title": item.name, "LearningObjectId": 0, "LearningObjectInstanceId": 0]
    }

    private func listing(_ items: [[String: Any]]) -> String { #"{"Resources": \#(page(items))}"# }

    func page(_ items: [[String: Any]]) -> String {
        FixtureResponses.page(items.map { json($0) }.joined(separator: ","), count: items.count)
    }

    func json(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    func stamp(_ date: Date) -> String { date.ISO8601Format() }
}

#endif
