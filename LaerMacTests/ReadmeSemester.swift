import Foundation
import LaerCore
import LaerFixtures

/// The week in the README's pictures: a psychology student in the sixth week of term, on the day of a lecture.
/// Every course, name, text and place is invented. Only `ReadmeImageTests` uses it.
struct ReadmeSemester {
    enum Kind: String { case lecture = "Lecture", seminar = "Seminar", exercise = "Exercise class", lab = "Lab" }

    struct File {
        let id: Int
        let name: String
    }

    struct Session {
        let id: Int
        let title: String
        let topic: Int
        let kind: Kind
        let start: Date
        let end: Date
        let room: String
        var note: String?
        var files: [File] = []
    }

    struct Course {
        let id: Int
        let name: String
        let code: String
        let teacher: String
        let topics: [String]
        var sessions: [Session] = []
    }

    static let student = (id: 1001, name: "Freja Lindholm")
    static let memory = 41, statistics = 42, brain = 43, ethics = 44, writing = 45
    /// The lecture the pictures are about.
    static let lecture = 41_006

    let now: Date
    private let calendar = Calendar.current
    private let monday: Date
    private(set) var courses: [Course] = []

    init(now: Date) {
        self.now = now
        var weeks = calendar
        weeks.firstWeekday = 2
        monday = weeks.dateInterval(of: .weekOfYear, for: now)!.start
        courses = [cognition(), regression(), brainAndBehaviour(), researchEthics(), academicWriting()]
    }

    // MARK: Courses

    /// Teaching weeks count from 1; now is in week 6.
    private func time(week: Int, weekday: Int, _ hour: Double) -> Date {
        let day = calendar.date(byAdding: .day, value: (week - 6) * 7 + weekday - 1, to: monday)!
        return calendar.date(bySettingHour: Int(hour), minute: Int((hour * 60).rounded()) % 60, second: 0, of: day)!
    }

    private func session(
        _ course: Int, _ number: Int, _ title: String, topic: Int, _ kind: Kind = .lecture,
        week: Int, weekday: Int, from: Double, to: Double, room: String, note: String? = nil, files: [String] = []
    ) -> Session {
        let id = course * 1_000 + number
        return Session(
            id: id, title: title, topic: topic, kind: kind,
            start: time(week: week, weekday: weekday, from), end: time(week: week, weekday: weekday, to), room: room,
            note: note.map { "<p>\($0)</p>" },
            files: files.enumerated().map { File(id: id * 10 + $0.offset, name: $0.element) })
    }

    private func cognition() -> Course {
        let lectures: [(String, Int, String, [String])] = [
            ("What is cognition?", 0, "A first look at the course and at how you can study something you cannot see.", ["Lecture 1 What is cognition.pdf"]),
            ("Seeing and recognising", 0, "How do you know that a cup is a cup? Bring a drawing of one.", ["Lecture 2 Seeing and recognising.pdf", "Tveit 2016 Faces in a crowd.pdf"]),
            ("Attention", 0, "What we notice, what we miss, and why talking on the phone is hard work.", ["Lecture 3 Attention.pdf", "Ravn 2020 Two things at once.pdf"]),
            ("Working memory", 1, "The small space where you keep a phone number until you have written it down.", ["Lecture 4 Working memory.pdf", "Achterberg Memory and time, chapter 2.pdf"]),
            ("Long-term memory", 1, "How a memory is stored, and what sleep does to it.", ["Lecture 5 Long-term memory.pdf", "Achterberg Memory and time, chapter 3.pdf"]),
            ("Why we forget", 1, "Three explanations of forgetting, and a small test of our own. Read Nordby before class. The chapter is good to have for the exam.</p><p>Bring pen and paper. No laptops for the first half hour.", ["Lecture 6 Why we forget.pdf", "Nordby 2019 Forgetting.pdf", "Achterberg Memory and time, chapter 4.pdf", "Memory test.pdf"]),
            ("Can you trust a witness?", 1, "Memory outside the lab. We work with two short court cases.", ["Okafor 2021 What the witness saw.pdf"]),
            ("Language", 2, "How children learn words, and what happens when words go missing.", ["Tveit 2018 First words.pdf"]),
            ("Concepts and categories", 2, "Is a tomato a fruit? It depends on who is asking.", []),
            ("Solving problems", 2, "Getting stuck, and getting unstuck.", []),
            ("Choices and mistakes", 3, "Why good people make bad guesses.", []),
            ("Review and questions", 3, "Send your questions the day before.", []),
        ]
        var sessions = lectures.enumerated().map { index, lecture in
            session(Self.memory, index + 1, "Lecture \(index + 1): \(lecture.0)", topic: lecture.1, week: index + 1,
                    weekday: 3, from: 10.25, to: 12, room: "Aud. A2", note: lecture.2, files: lecture.3)
        }
        for (turn, name) in ["Reading an experiment", "Design your own study", "Memory test in groups", "Presentations"].enumerated() {
            sessions.append(session(
                Self.memory, 101 + turn, "Seminar \(turn + 1): \(name)", topic: 4, .seminar, week: turn * 2 + 2,
                weekday: 1, from: 13, to: 15, room: "Room B14",
                files: turn < 3 ? ["Seminar \(turn + 1) worksheet.pdf"] : []))
        }
        return Course(id: Self.memory, name: "Cognitive Psychology", code: "PSY210", teacher: "Karin Solberg",
                      topics: ["Perception and attention", "Memory", "Language and thinking", "Decisions", "Seminars"], sessions: sessions)
    }

    private func regression() -> Course {
        let names = ["Data you can trust", "Distributions", "Samples and uncertainty", "Simple regression", "Multiple regression",
                     "Checking a model", "Comparing two groups", "More than two groups", "Small samples", "Missing data",
                     "Writing up results", "Review"]
        var sessions = names.enumerated().map { index, name in
            session(Self.statistics, index + 1, "Week \(index + 1): \(name)", topic: index < 3 ? 0 : index < 6 ? 1 : 2,
                    week: index + 1, weekday: 1, from: 9.25, to: 11, room: "Aud. A1",
                    files: index < 6 ? ["Week \(index + 1) \(name).pdf"] : [])
        }
        sessions += (1...11).map { number in
            session(Self.statistics, 100 + number, "Exercises \(number)", topic: 3, .exercise, week: number,
                    weekday: 3, from: 12.75, to: 15, room: "Room C21",
                    note: "Bring your laptop. Try the first two questions at home.",
                    files: number < 7 ? ["Exercises \(number).pdf"] : [])
        }
        return Course(id: Self.statistics, name: "Statistics and Data", code: "PSY220", teacher: "Jonas Ekdal",
                      topics: ["Describing data", "Regression", "Comparing groups", "Exercise classes"], sessions: sessions)
    }

    private func brainAndBehaviour() -> Course {
        let names = ["Neurons and signals", "How the brain is built", "Vision", "Hearing and balance", "Movement", "Sleep",
                     "Hunger and thirst", "Fear", "Stress", "Learning in the brain", "Injury and recovery", "Review"]
        var sessions = names.enumerated().map { index, name in
            session(Self.brain, index + 1, "\(index + 1). \(name)", topic: index < 2 ? 0 : index < 4 ? 1 : index < 7 ? 2 : 3,
                    week: index + 1, weekday: 2, from: 10, to: 12, room: "Aud. A2",
                    files: index < 6 ? ["\(index + 1) \(name).pdf"] : [])
        }
        sessions += (1...5).map { number in
            session(Self.brain, 100 + number, "Lab \(number): \(["The microscope", "Reflexes", "Sleep diaries", "Reaction time", "Open lab"][number - 1])",
                    topic: 4, .lab, week: number * 2, weekday: 4, from: 13.25, to: 16, room: "Lab L3",
                    files: number < 4 ? ["Lab guide \(number).pdf"] : [])
        }
        return Course(id: Self.brain, name: "Brain and Behaviour", code: "PSY215", teacher: "Amira Haddad",
                      topics: ["Building blocks", "The senses", "Body and rhythm", "Feelings", "Labs"], sessions: sessions)
    }

    private func researchEthics() -> Course {
        let names = ["Why rules for research?", "Asking for consent", "Studies that went wrong", "Privacy", "Who owns the data?",
                     "Can science be neutral?", "Research with children", "Animals in the lab", "Mistakes and fraud", "Money and influence",
                     "Essay workshop", "Review"]
        var sessions = names.enumerated().map { index, name in
            session(Self.ethics, index + 1, name, topic: index < 4 ? 0 : index < 8 ? 1 : 2, week: index + 1,
                    weekday: 4, from: 9.25, to: 11, room: "Room B14", files: index < 6 ? ["Text \(index + 1).pdf"] : [])
        }
        sessions += (1...6).map { number in
            session(Self.ethics, 100 + number, "Debate \(number)", topic: 3, .seminar, week: number * 2, weekday: 5,
                    from: 10, to: 12, room: "Room B09")
        }
        return Course(id: Self.ethics, name: "Research Ethics", code: "ETH110", teacher: "Peter Lunde",
                      topics: ["People first", "Data and trust", "Science in the world", "Debates"], sessions: sessions)
    }

    private func academicWriting() -> Course {
        let names = ["Asking a question", "Finding sources", "Reading with a pen", "Building an argument", "Paragraphs", "Your first draft",
                     "Giving feedback", "Rewriting", "Citing", "Titles and endings"]
        let sessions = names.enumerated().map { index, name in
            session(Self.writing, index + 1, name, topic: index < 4 ? 0 : 1, .seminar, week: index + 1, weekday: 5,
                    from: 12.75, to: 14.75, room: "Room D05", files: index < 6 ? ["\(name).pdf"] : [])
        }
        return Course(id: Self.writing, name: "Academic Writing", code: "WRI100", teacher: "Helle Strandgaard",
                      topics: ["Before you write", "Writing and rewriting"], sessions: sessions)
    }

    // MARK: Routes

    /// Answers the reads of this semester, and nil for the routes the fixture app answers the same way.
    func answer(_ request: ReadRequest) -> ReadResponse? { body(for: request).map { .json($0) } }

    private func course(in path: String) -> Course? {
        courses.first { path.contains("/courses/\($0.id)/") || path.contains("/course/\($0.id)/") }
    }

    private func body(for request: ReadRequest) -> String? {
        let course = course(in: request.path)
        switch request.routeTemplate {
        case "person/v1":
            return FixtureResponses().readBody(for: request)?.replacingOccurrences(of: "Alex Example", with: Self.student.name)
        case "courses/v4":
            return page(courses.map { ["CourseId": $0.id, "Title": $0.name, "CourseCode": $0.code, "Url": "/main.aspx?CourseID=\($0.id)"] })
        case "courses/cards/starred/v1":
            return page(courses.map { ["CourseId": $0.id, "IsFavouriteCourse": true] })
        case "course/{id}/plans/all/v1":
            return FixtureResponses.plansPage((course?.sessions ?? []).map { session in
                FixturePlans.plan(
                    id: session.id, title: session.title, start: session.start, stop: session.end, description: session.note,
                    topic: (id: course!.id * 100 + session.topic, name: course!.topics[session.topic]),
                    resources: session.files.map { ($0.id, $0.name) })
            })
        case "course/{id}/plans/{planId}/v2":
            return #"{"id": 0, "fields": null}"#
        case "courses/{id}/topics/v1":
            return page((course?.topics ?? []).enumerated().map { index, name in
                ["TopicId": course!.id * 100 + index, "TopicName": name, "FolderId": course!.id * 100 + index]
            })
        case "courses/{id}/resources/v1", "courses/{id}/folders/{id}/resources/v1":
            let files = request.routeTemplate.contains("folders")
                ? course?.sessions.filter { request.path.contains("/folders/\(course!.id * 100 + $0.topic)/") }.flatMap(\.files) ?? [] : []
            let folders = files.isEmpty ? (course?.topics ?? []).enumerated().map { index, name in
                resource(course!.id * 100 + index, "Folder", name)
            } : []
            return #"{"Resources": \#(page(folders + files.map { resource($0.id, "LearningToolElement", $0.name) }))}"#
        case "courses/{id}/resources/search/v1":
            return #"{"Resources": \#(page([]))}"#
        case "calendar/events/v1":
            return page(courses.flatMap(events))
        case "courses/{id}/calendarevents/v1":
            return page((course.map(events) ?? []).map { event in
                var event = event
                event["Id"] = event.removeValue(forKey: "EventId")
                return event
            })
        case "courses/{id}/bulletins/v1":
            return page((course.map(posts) ?? []).enumerated().map { index, post in
                ["LightBulletinId": course!.id * 100 + index, "Text": post.text, "Pinned": false, "AllowComments": false,
                 "CommentsCount": 0, "PublishedDate": stamp(post.at), "PublishedBy": ["FullName": course!.teacher]]
            })
        case "lightbulletins/{id}/comments/v1", "notifications/v2":
            return page([])
        case "courses/{id}/stream/v1":
            guard let course else { return page([]) }
            let host = "https://example.itslearning.com"
            return page(posts(course).enumerated().map { index, post in
                ["NotificationId": course.id * 100 + index, "ElementId": 0, "ElementType": "Unknown",
                 "Text": "\(course.teacher) posted an update in \(course.name)", "LocationTitle": course.name,
                 "Url": "\(host)/ContentArea/ContentArea.aspx?LocationID=\(course.id)",
                 "ContentUrl": "\(host)/Course/Course.aspx?CourseId=\(course.id)",
                 "LightBulletin": ["Text": post.text], "PublishedDate": stamp(post.at), "PublishedBy": ["FullName": course.teacher]]
            })
        case "tasks/v1":
            return page([
                task(2, "Lab report: sleep diaries", brainCourse, due: time(week: 7, weekday: 5, 12)),
                task(1, "Essay outline", courses[4], due: time(week: 8, weekday: 1, 23)),
            ])
        case "instantmessages/messagethreads/unread/count/v1":
            return "1"
        case "instantmessages/messagethreads/v4":
            return json(["Threads": ["EntityArray": [
                thread(300, "Study group", [(3, "Sofie Aune"), (4, "Malte Birk")], groupMessages, read: 43),
                thread(301, nil, [(2, "Karin Solberg")], teacherMessages, read: 52),
            ], "Total": 2], "HasMore": false] as [String: Any])
        case "instantmessages/messagethreads/{id}/messages/v3":
            let messages = request.path.contains("/300/") ? groupMessages : teacherMessages
            return json(["HasMore": false, "Messages": ["EntityArray": messages, "Total": messages.count]] as [String: Any])
        default:
            return nil
        }
    }

    private var brainCourse: Course { courses[2] }

    private func resource(_ id: Int, _ type: String, _ title: String) -> [String: Any] {
        ["ElementId": id, "ElementType": type, "Title": title, "LearningObjectId": 0, "LearningObjectInstanceId": 0]
    }

    private func task(_ id: Int, _ title: String, _ course: Course, due: Date) -> [String: Any] {
        ["TaskId": id, "Title": title, "LocationId": course.id, "LocationTitle": course.name, "ElementId": 900_000 + id,
         "ElementType": "LearningToolElement", "Deadline": stamp(due), "Status": "NotStarted"]
    }

    private func events(_ course: Course) -> [[String: Any]] {
        course.sessions.map { session in
            ["EventId": session.id, "EventTitle": "\(session.kind.rawValue) - \(session.room)", "EventType": "Course", "CourseId": course.id,
             "LocationId": course.id, "LocationTitle": course.name, "FromDate": stamp(session.start), "ToDate": stamp(session.end)]
        }
    }

    private func posts(_ course: Course) -> [(at: Date, text: String)] {
        switch course.id {
        case Self.memory: [
            (time(week: 6, weekday: 3, 8.2), "<p>Good morning! The slides for today's lecture on forgetting are up. Bring something to write with, we will test ourselves.</p>"),
            (time(week: 5, weekday: 4, 15.4), "<p>Thank you for the good questions about sleep and memory. I have added a short answer to the slides from lecture 5.</p>"),
        ]
        case Self.statistics: [(time(week: 6, weekday: 1, 11.6), "<p>The answers to exercises 5 are up. Question 3 was hard, so we take it together on Wednesday.</p>")]
        case Self.brain: [(time(week: 6, weekday: 1, 14.75), "<p>The lab starts at 13:15 on Thursday. Remember your sleep diary, we use it for the report.</p>")]
        case Self.ethics: [(time(week: 5, weekday: 5, 12.1), "<p>Next debate: can science be neutral? Groups are in the plan.</p>")]
        case Self.writing: [(time(week: 5, weekday: 5, 14.3), "<p>Bring two printed copies of your first draft on Friday.</p>")]
        default: []
        }
    }

    private func message(_ id: Int, _ by: Int, _ name: String, _ text: String, _ at: Date) -> [String: Any] {
        ["MessageId": id, "Text": text, "CreatedBy": by, "CreatedByName": name, "Created": stamp(at)]
    }

    private var groupMessages: [[String: Any]] {
        [message(44, 3, "Sofie Aune", "Did you read the text about forgetting? I saved you a seat", time(week: 6, weekday: 3, 9.45)),
         message(43, Self.student.id, Self.student.name, "On my way!", time(week: 6, weekday: 3, 9.3)),
         message(42, 4, "Malte Birk", "Library after the exercises?", time(week: 6, weekday: 3, 8.9))]
    }

    private var teacherMessages: [[String: Any]] {
        [message(52, 2, "Karin Solberg", "Yes, groups of three are fine.", time(week: 6, weekday: 1, 15.5)),
         message(51, Self.student.id, Self.student.name, "Hi Karin, can we be three in a group for the memory test?", time(week: 6, weekday: 1, 15))]
    }

    private func thread(_ id: Int, _ name: String?, _ people: [(Int, String)], _ messages: [[String: Any]], read: Int) -> [String: Any] {
        var thread: [String: Any] = [
            "InstantMessageThreadId": id, "SortIndex": 900 - id, "LastReadInstantMessageId": read,
            "Participants": (people + [(Self.student.id, Self.student.name)]).map { ["PersonId": $0.0, "FullName": $0.1] as [String: Any] },
            "LastMessage": messages[0], "Messages": ["EntityArray": messages, "Total": messages.count]]
        thread["Name"] = name
        return thread
    }

    private func page(_ items: [[String: Any]]) -> String {
        FixtureResponses.page(items.map { json($0) }.joined(separator: ","), count: items.count)
    }

    private func json(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    private func stamp(_ date: Date) -> String { date.ISO8601Format() }
}
