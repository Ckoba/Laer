import Foundation
import LaerCore
import LaerFixtures
@testable import Laer

/// A hand-written course for the redesigned Course snapshots: today falls on the boundary between two
/// topics, with the awkward shapes real courses have. Synthetic text, host `example.itslearning.com`.
enum NewCourseSnapshotFixtures {
    static let courseId = 31

    private static var today: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        return calendar.startOfDay(for: Date())
    }

    /// A time on the day `offset` days from today, in the profile's time zone.
    private static func at(_ offset: Int, _ hour: Double, _ length: Double = 1.75) -> (Date, Date) {
        let start = today.addingTimeInterval(Double(offset) * 86_400 + hour * 3600)
        return (start, start.addingTimeInterval(length * 3600))
    }

    private static func plan(
        _ id: Int, _ title: String?, _ offset: Int?, hour: Double = 10.25, length: Double = 1.75, topic: (Int, String)? = nil,
        note: String? = nil, files: [String] = []
    ) -> String {
        let when = offset.map { at($0, hour, length) }
        return FixturePlans.plan(
            id: id, title: title, start: when?.0, stop: when?.1, courseId: courseId, description: note, topic: topic.map { (id: $0.0, name: $0.1) },
            resources: files.enumerated().map { (id * 100 + $0.offset, $0.element) }
        )
    }

    /// `longWords` swaps the next plan's title and its topic's name for ones with long everyday words, the shape
    /// that splits mid-word and truncates in the narrowest Plans column.
    private static func plans(longWords: Bool = false) -> [String] {
        let markets = (1, "Markets and choice"), growth = (2, "Growth and money")
        let states = longWords ? (3, "Photosynthesis and productivity") : (3, "States and power")
        let reform = (4, "Institutions and reform")
        let longNote = "Why does inequality rise in some rich democracies and not in others? Is redistribution mainly a response to voters, to unions or to parties? What would the median voter model predict for the country in the case, and why does the evidence not fit? Which of the three readings convinces you most, and what would change your mind? Come ready to defend one answer in the seminar."
        return [
            plan(1, "About the course", nil, note: "Teaching plan, exam form and the full reading list.", files: ["Course overview.pdf", "Reading list autumn 2026.pdf"]),
            plan(2, "Old exams", nil, files: ["Exam winter 2023.pdf", "Exam winter 2023 solutions.pdf", "Exam summer 2024.pdf",
                                               "Exam summer 2024 solutions.pdf", "Exam winter 2024.pdf", "Exam winter 2024 solutions.pdf",
                                               "Exam summer 2025.pdf", "Re-exam summer 2025.pdf"]),
            plan(3, "Video lectures", nil, note: "https://example.itslearning.com/videos/marine-ecology-2026"),
            plan(10, "", -63, topic: markets, files: ["L1 slides.pptx", "Course overview.pdf"]),
            plan(11, "Lecture 2 -  Trade, tariffs and welfare ", -56, topic: markets, note: "Slides and readings for both weeks on trade.",
                 files: ["PE L2 trade 2026.pptx", "Krugman and Obstfeld ch 8.pdf", "Tariff example walkthrough.mp4", "Slides.pdf", "Slides.pdf",
                         "Please read this short summary before Thursday and bring two questions to the seminar.pdf",
                         "Tariff data 1990-2020.xlsx", "Seminar questions week 2.docx", "Notes", "Review sheet.pdf", "Extra reading.pdf"]),
            plan(12, "CANCELED", -49, topic: markets),
            plan(13, "Reading day", -42, hour: 0.01, length: 23.97, topic: markets, note: "No lecture. Work through the practice questions at your own pace.",
                 files: ["Practice questions markets.pdf"]),
            plan(14, "Exercise class A", -35, hour: 12.25, length: 2, topic: markets, files: ["Exercise sheet 1.pdf"]),
            plan(15, "Exercise class B", -35, hour: 12.25, length: 2, topic: markets, files: ["Exercise sheet 1.pdf"]),
            plan(20, "Lecture 5: The Solow model", -21, topic: growth, files: ["PE L5 Solow.pptx", "Solow model notes.pdf"]),
            plan(21, "Session 5 (Growth):\n  Why some countries grew rich and others did not", -14, topic: growth,
                 note: "Read the first chapter before the lecture.", files: ["PE S5 growth.pptx", "Acemoglu and Robinson ch 1.pdf"]),
            plan(22, "Lecture 6-", -7, topic: growth, files: ["PE L6 2026.pptx", "Review notes.pdf"]),
            plan(23, "14 - Inequality and redistribution", -3, topic: growth, note: longNote,
                 files: ["PE L7 inequality.pptx", "Inequality reading pack.pdf"]),
            plan(30, longWords ? "Photosynthesis and primary production in estuaries" : "Session 7 (Politics):\nThe state as an economic actor", 3, topic: states,
                 note: "What did the state do differently in the fast-growing economies of the 1960s and 1970s? Was it planning, discipline of firms, or luck? Read both texts and pick one case to discuss in class.",
                 files: ["PE S7 the state.pptx", "Evans 1995 Embedded autonomy ch 3.pdf", "Wade 1990 Governing the market ch 1.pdf"]),
            plan(31, "Lecture 8: Interest groups and lobbying", 10, topic: states, files: ["PE L8 lobbying.pptx", "Olson 1965 excerpt.pdf"]),
            plan(32, "Lecture 9: Welfare states", 17, topic: states),
            plan(40, "Lecture 10: Varieties of capitalism", 24, topic: reform),
            plan(41, "Lecture 11: Democracy and redistribution", 31, topic: reform, note: "Guest lecture. The slides go up after class."),
            plan(42, "Lecture 12: Corruption and institutions", 38, topic: reform, files: ["Textbook chapter 6.pdf"]),
        ]
    }

    /// A course with a long name and a topic a week, each name too long for a narrow pane.
    static func namesTransport() -> RecordingTransport {
        let weeks = [("Lecture 1: Coastal habitats", "Principles and practice of ecology"), ("Lecture 2: Public employees", "Public employees"),
                     ("Lecture 3: Tides", "Comparative management of estuaries"), ("Lecture 4: Signals", "Electroencephalographically"),
                     ("Lecture 5: Reefs", "Recovery of shallow reefs after storms"), ("Lecture 6: Review", "Exam")]
        let plans = weeks.enumerated().map { plan($0.offset + 1, $0.element.0, $0.offset * 7 - 3, topic: ($0.offset + 1, $0.element.1), files: ["Slides.pdf"]) }
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 31, "Title": "Principles and Practice of Comparative Coastal Ecology", "Url": "/main.aspx?CourseID=31"}"#, count: 1))
            case "course/{id}/plans/all/v1": return .json(FixtureResponses.plansPage(plans))
            default: return nil
            }
        }
    }

    /// A course as it stands in the narrow pane beside a file: names, readings and a description a little longer than a line.
    static func narrowTransport() -> RecordingTransport {
        let files = ["Lecture 2.pdf", "Problem Set 2.pdf", "Problem Set 2 Answers.pdf"]
        let topic = (1, "Coasts and tides")
        let plans = [
            plan(1, "Lecture 1 - What an Example Course Is About", -7, topic: topic, note: "Read Example 1.1-1.4", files: ["Lecture 1.pdf"]),
            plan(2, "Lecture 2 - Sediment-Making and Estuaries 1", 0, hour: 0.5, length: 0.5, topic: topic,
                 note: "Example ecology is about habitats, and this lecture looks at how a coast makes them.\nRead Example 2.2-2.4, 3.1-3.5", files: files),
            plan(3, "Lecture 3 - Sediment-Making and Estuaries 2", 7, topic: topic, note: "Read Example 3.1-3.5",
                 files: ["Lecture 3.pdf", "Comparative institutionalisation.pdf", "Problem Set 3 Answers.pdf"]),
            plan(4, "Lecture 4 - Reefs", 14, topic: topic, files: ["Lecture 4.pdf"]),
        ]
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(#"{"CourseId": 31, "Title": "Example Ecology", "Url": "/main.aspx?CourseID=31"}"#, count: 1))
            case "course/{id}/plans/all/v1": return .json(FixtureResponses.plansPage(plans))
            default: return nil
            }
        }
    }

    private static func item(_ id: Int, _ title: String, folder: Bool = false, type: String? = nil) -> String {
        let kind = folder ? "Folder" : (type ?? "LearningToolElement")
        return #"{"ElementId": \#(id), "ElementType": "\#(kind)", "Title": "\#(title)", "LearningObjectId": 0, "LearningObjectInstanceId": 0}"#
    }

    private static var folders: [Int: [String]] {
        [
            101: (1...10).map { item(1000 + $0, "PE L\($0) 2026.pptx") } + [item(1011, "Slides.pdf"), item(1012, "Slides.pdf")],
            102: [item(111, "Markets and choice", folder: true), item(112, "Growth and money", folder: true),
                  item(113, "States and power", folder: true), item(1020, "Reading list autumn 2026.pdf")],
            111: [item(1111, "Krugman and Obstfeld ch 8.pdf"), item(1112, "Inequality reading pack.pdf")],
            112: [item(1121, "Acemoglu and Robinson ch 1.pdf"), item(1122, "Solow model notes.pdf")],
            113: [item(1131, "Evans 1995 Embedded autonomy ch 3.pdf"), item(1132, "Wade 1990 Governing the market ch 1.pdf"),
                  item(1133, "Hall and Soskice 2001 introduction.pdf"), item(1134, "Harbourne 1990 ch 1.pdf"), item(1135, "Olson 1965 excerpt.pdf")],
            103: (1...6).map { item(1030 + $0, "Exercise sheet \($0).pdf") },
            106: [item(1061, "Group work upload.pdf")],
            107: [item(1071, "Course description")],
        ]
    }

    private static var root: [String] {
        [
            item(101, "Lecture slides", folder: true), item(200, "Syllabus Marine Ecology autumn 2026.pdf"),
            item(102, "Readings", folder: true), item(103, "Exercise sheets", folder: true), item(104, "Solutions", folder: true),
            item(105, "Old exams", folder: true), item(106, "Students’ files", folder: true),
            item(107, "Course information", folder: true), item(108, "Videos", folder: true),
            item(109, "Data sets", folder: true), item(210, "Essay submission", type: "CustomActivity"),
            item(110, "Seminar group 1", folder: true), item(220, "Formula sheet.pdf"), item(114, "Extra material", folder: true),
        ]
    }

    private static func resources(_ items: [String]) -> String {
        #"{"Resources": \#(FixtureResponses.page(items.joined(separator: ","), count: items.count))}"#
    }

    enum Content { case full, empty, offline, foldersOffline, updatesOffline }

    /// `.empty` gives the same course with nothing in it yet (no updates, tasks, plans, files or events);
    /// `.foldersOffline` lists the top level but fails every folder inside it;
    /// `.updatesOffline` fails only the course's updates;
    /// `.offline` fails everything but the course list, as a first visit without a connection does.
    static func transport(_ content: Content = .full, longWords: Bool = false) -> RecordingTransport {
        specTransport { request in
            if content == .offline, request.routeTemplate != "courses/v4" { throw URLError(.notConnectedToInternet) }
            if content == .updatesOffline, request.routeTemplate == "courses/{id}/bulletins/v1" {
                throw URLError(.notConnectedToInternet)
            }
            if content == .foldersOffline, request.routeTemplate == "courses/{id}/folders/{id}/resources/v1" {
                throw URLError(.notConnectedToInternet)
            }
            if content == .empty, request.routeTemplate != "courses/v4" {
                switch request.routeTemplate {
                case "courses/{id}/resources/v1": return .json(resources([]))
                case "course/{id}/plans/all/v1": return .json(FixtureResponses.plansPage([]))
                default: return .json(FixtureResponses.page("", count: 0))
                }
            }
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 31, "Title": "Marine Ecology", "Url": "/main.aspx?CourseID=31"}"#, count: 1))
            case "courses/{id}/calendarevents/v1":
                // Include two meetings today, a long room name, and a later event with no room or description.
                let calendar = Calendar.current
                let day = calendar.startOfDay(for: Date())
                func date(_ hour: Int, days: Int = 0) -> String {
                    calendar.date(byAdding: DateComponents(day: days, hour: hour), to: day)!.ISO8601Format()
                }
                return .json(FixtureResponses.page(#"""
                {"Id": 311, "CourseId": 31, "EventTitle": "Coastal habitats", "LocationFriendlyName": "Field station, room 204",
                 "FromDate": "\#(date(9))", "ToDate": "\#(date(11))", "Description": "Bring your notes from the shoreline survey."},
                {"Id": 312, "CourseId": 31, "EventTitle": "Comparing samples from the intertidal zone",
                 "LocationTitle": "Marine sciences building, west wing, laboratory 12", "FromDate": "\#(date(13))", "ToDate": "\#(date(15))"},
                {"Id": 313, "CourseId": 31, "EventTitle": "Marine Ecology", "FromDate": "\#(date(10, days: 3))", "ToDate": "\#(date(12, days: 3))"}
                """#, count: 3))
            case "courses/{id}/bulletins/v1":
                return .json(FixtureResponses.page(#"""
                {"LightBulletinId": 501, "Text": "<p>Bring your field notebook to the next seminar.</p>",
                 "PublishedDate": "\#(at(-1, 14).0.ISO8601Format())",
                 "PublishedBy": {"FullName": "Alex Example"}},
                {"LightBulletinId": 502, "Text": "<p>The sample worksheet is in Resources.</p>",
                 "PublishedDate": "\#(at(-2, 14).0.ISO8601Format())",
                 "PublishedBy": {"FullName": "Morgan Example"}}
                """#, count: 2))
            case "tasks/v1":
                return .json(FixtureResponses.page(#"""
                {"TaskId": 801, "Title": "Survey notes", "LocationId": 31, "ElementId": 70,
                 "ElementType": "LearningToolElement", "Deadline": "\#(at(-1, 14).0.ISO8601Format())", "Status": "Not submitted"},
                {"TaskId": 802, "Title": "Compare the two sampling methods and explain your choice", "LocationId": 31,
                 "ElementId": 71, "ElementType": "LearningToolElement", "Deadline": "\#(at(3, 14).0.ISO8601Format())",
                 "Status": "Not submitted"},
                {"TaskId": 803, "Title": "Fieldwork outline", "LocationId": 31, "ElementId": 72,
                 "ElementType": "LearningToolElement", "Deadline": "\#(at(-3, 14).0.ISO8601Format())", "Status": "Submitted"}
                """#, count: 3))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage(plans(longWords: longWords)))
            case "course/{id}/plans/{planId}/v2":
                guard request.path.hasSuffix("/23/v2") || request.path.hasSuffix("/30/v2") else { return nil }
                return .json(#"{"fields":[{"headingText":"Readings","text":"Example handbook, chapter 4, pp. 72–91.\nField studies in coastal habitats (2025). Seasonal changes in intertidal communities and the recovery of shallow reefs, section 5.2, pp. 118–126.\nSeminar workbook, exercise 2. https://example.itslearning.com/readings/week","isPlainText":true,"type":0}]}"#)
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page("", count: 0))
            case "courses/{id}/resources/v1":
                return .json(resources(root))
            case "courses/{id}/folders/{id}/resources/v1":
                let id = request.path.split(separator: "/").compactMap { Int($0) }.last ?? 0
                return .json(resources(folders[id] ?? []))
            default:
                return nil
            }
        }
    }

    /// The ids of the folders open in the "folder open" snapshot (the top-level Readings and its States folder).
    static let openFolders: Set<String> = ["Folder-102", "Folder-113"]
}
