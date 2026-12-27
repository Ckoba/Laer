#if DEBUG
import Foundation
import LaerCore

/// Extremes for checking layout by eye, switched on with `-LaerFixtureStress YES` beside fixture mode:
/// a very long course name, a current plan with 40 files, long unbroken words, overlapping and
/// all-day events this week and 30 conversations. Dates are relative to now.
enum StressFixtures {
    static let longCourse = "Comparative Institutional Economics, Political Economy and the History of Economic Thought in Practice, autumn 2026. Example City"
    static let longWord = String(repeating: "Unbrokenword", count: 7)
    static let longTopic = "Institutions, incentives and the long run: a topic name that keeps going past one line"

    static func body(for request: ReadRequest) -> String? {
        let path = request.path
        switch request.routeTemplate {
        case "courses/v4":
            return FixtureResponses.page(#"""
            {"CourseId": 11, "Title": "Course one", "CourseCode": "C-101", "Url": "/main.aspx?CourseID=11"},
            {"CourseId": 12, "Title": "Course two", "CourseCode": "C-102", "Url": "/main.aspx?CourseID=12"},
            {"CourseId": 13, "Title": "Empty course"},
            {"CourseId": 14, "Title": "\#(longCourse)", "CourseCode": "ECON-4021-COMPARATIVE-INSTITUTIONS-AUTUMN", "Url": "/main.aspx?CourseID=14"}
            """#, count: 4)
        case "course/{id}/plans/all/v1" where path.contains("/14/"):
            let files = (1...40).map { #"{"id": \#(7000 + $0), "title": "Lecture slides part \#($0) with a fairly long file name.pptx", "isResource": true}"# }
                .joined(separator: ",")
            return #"""
            {"entityArray": [
              {"id": 640, "title": "Lecture on \#(longWord) and the long title of a plan that keeps going", "start": "\#(FixtureResponses.planDate(hours: -1))", "stop": "\#(FixtureResponses.planDate(days: 1))",
               "displayDescription": "<p>\#(longWord) \#(longWord)</p>", "courseId": 0, "orderNumber": 1, "elements": [\#(files)],
               "topic": {"id": 1402, "name": "\#(longTopic)"}},
              {"id": 641, "title": "Next week", "start": "\#(FixtureResponses.planDate(days: 7))", "stop": "\#(FixtureResponses.planDate(days: 8))", "courseId": 0, "orderNumber": 2, "elements": [],
               "topic": {"id": 1402, "name": "\#(longTopic)"}},
              {"id": 642, "title": "Earlier week", "start": "\#(FixtureResponses.planDate(days: -14))", "stop": "\#(FixtureResponses.planDate(days: -13))", "courseId": 0, "orderNumber": 0, "elements": [],
               "topic": {"id": 1401, "name": "Introduction"}},
              {"id": 643, "title": "Course information", "start": "9999-12-31T00:00:00+00:00", "courseId": 0, "orderNumber": 3, "elements": []}
            ], "total": 4, "currentPageIndex": 0, "pageSize": 100}
            """#
        case "courses/{id}/topics/v1" where path.contains("/14/"):
            return FixtureResponses.page(#"""
            {"TopicId": 1401, "TopicName": "Introduction", "FolderId": 7401},
            {"TopicId": 1402, "TopicName": "\#(longTopic)", "FolderId": 7402}
            """#, count: 2)
        case "tasks/v1":
            return FixtureResponses.page(#"""
            {"TaskId": 801, "Title": "Essay draft", "LocationId": 11, "LocationTitle": "Course one",
             "ElementId": 70, "ElementType": "LearningToolElement", "Deadline": "\#(FixtureResponses.date(days: 2, hours: 22))", "Status": "NotStarted"},
            {"TaskId": 802, "Title": "Reading quiz", "LocationId": 12, "LocationTitle": "Course two", "Homework": true},
            {"TaskId": 803, "Title": "Submit the \#(longWord) report on comparative institutions with all appendices attached", "LocationId": 14,
             "LocationTitle": "\#(longCourse)", "ElementId": 71, "ElementType": "CustomActivity", "Deadline": "\#(FixtureResponses.date(days: -1, hours: 12))", "Status": "InProgress"},
            {"TaskId": 804, "Title": "Due later", "LocationId": 14, "LocationTitle": "\#(longCourse)", "Deadline": "\#(FixtureResponses.date(days: 20))"}
            """#, count: 4)
        case "courses/{id}/bulletins/v1" where path.contains("/14/"):
            return FixtureResponses.page(#"""
            {"LightBulletinId": 6, "Text": "<p>\#(longWord) \#(longWord). A long update that runs past one line on any window.</p>", "Pinned": true,
             "AllowComments": true, "CommentsCount": 0, "PublishedDate": "\#(FixtureResponses.date(days: -1))",
             "PublishedBy": {"FullName": "Maximilian Alexander Example-Teacher von Longname"}},
            {"LightBulletinId": 7, "Text": "\#(FixtureRichText.announcement)", "AllowComments": false, "CommentsCount": 0,
             "PublishedDate": "\#(FixtureResponses.date(days: -2))", "PublishedBy": {"FullName": "Sam Teacher"}}
            """#, count: 2)
        case "calendar/events/v1":
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: .now)
            let week = (0..<5).map { day -> String in
                let start = calendar.date(byAdding: .day, value: day, to: today)!
                let end = calendar.date(byAdding: .day, value: 1, to: start)!
                return #"""
                {"EventId": \#(900 + day * 10), "EventTitle": "\#(longCourse)", "FromDate": "\#(FixtureResponses.date(days: day, hours: 9))", "ToDate": "\#(FixtureResponses.date(days: day, hours: 15))",
                 "EventType": "Course", "CourseId": 14, "LocationId": 14, "LocationTitle": "\#(longCourse)"},
                {"EventId": \#(901 + day * 10), "EventTitle": "Seminar", "FromDate": "\#(FixtureResponses.date(days: day, hours: 10))", "ToDate": "\#(FixtureResponses.date(days: day, hours: 12))",
                 "EventType": "Course", "CourseId": 11, "LocationId": 11, "LocationTitle": "Course one"},
                {"EventId": \#(902 + day * 10), "EventTitle": "Lab", "FromDate": "\#(FixtureResponses.date(days: day, hours: 11))", "ToDate": "\#(FixtureResponses.date(days: day, hours: 13))",
                 "EventType": "Course", "CourseId": 12, "LocationId": 12, "LocationTitle": "Course two"},
                {"EventId": \#(903 + day * 10), "EventTitle": "Open day", "FromDate": "\#(start.ISO8601Format())", "ToDate": "\#(end.ISO8601Format())"}
                """#
            }
            let past = (-7..<0).map { day in
                #"{"EventId": \#(800 + day + 7), "EventTitle": "Lecture", "FromDate": "\#(FixtureResponses.date(days: day, hours: 9))", "ToDate": "\#(FixtureResponses.date(days: day, hours: 10))"}"#
            }
            let future = (5..<14).map { day in
                #"{"EventId": \#(1000 + day), "EventTitle": "Lecture", "FromDate": "\#(FixtureResponses.date(days: day, hours: 9))", "ToDate": "\#(FixtureResponses.date(days: day, hours: 10))"}"#
            }
            let items = (past + week + future).joined(separator: ",")
            return FixtureResponses.page(items, count: 7 + 20 + 9)
        case "instantmessages/messagethreads/unread/count/v1": return "10"
        case "instantmessages/messagethreads/v4":
            let threads = (0..<30).map { index in
                #"""
                {"InstantMessageThreadId": \#(400 + index), "Name": "\#(index == 0 ? "A conversation with a very long name about \(longWord)" : "Conversation \(index + 1)")",
                 "SortIndex": \#(2000 - index), "LastReadInstantMessageId": \#(index.isMultiple(of: 3) ? 0 : 5000 + index),
                 "Participants": [{"PersonId": 3, "FullName": "Robin Example"}, {"PersonId": 2, "FullName": "Sam Teacher"}, {"PersonId": 1001, "FullName": "Alex Example"}],
                 "LastMessage": {"MessageId": \#(5000 + index), "Text": "\#(longWord) message number \#(index + 1)", "CreatedBy": 3, "CreatedByName": "Robin Example", "Created": "\#(FixtureResponses.date(days: -index))"}\#(index == 0 ? FixtureRichText.groupMessages(last: 5000, at: FixtureResponses.date(days: -1, hours: 18)) : "")}
                """#
            }.joined(separator: ",")
            return #"{"Threads": {"EntityArray": [\#(threads)], "Total": 30}, "HasMore": false}"#
        default:
            return nil
        }
    }
}

#endif
