#if DEBUG
import Foundation
import LaerCore

/// Synthetic answers for the parity routes.
enum ParityFixtures {
    static func body(
        for request: ReadRequest, stress: Bool, paginatedMessages: Bool, sentMessages: () -> [String], isStarred: (Int, Bool) -> Bool
    ) -> String? {
        switch request.routeTemplate {
        case "instantmessages/messagethreads/unread/count/v1": return "1"
        case "instantmessages/messagethreads/v4":
            return #"""
            {"Threads": {"EntityArray": [
              {"InstantMessageThreadId": 300, "Name": "Group work", "SortIndex": 900, "LastReadInstantMessageId": 10,
               "Participants": [{"PersonId": 2, "FullName": "Sam Teacher", "ProfileImageUrl": "\#(FixtureAvatarPaths.samPath)"}, {"PersonId": 1001, "FullName": "Alex Example"}],
               "LastMessage": {"MessageId": 12, "Text": "See you on Thursday.", "CreatedBy": 2, "CreatedByName": "Sam Teacher", "Created": "2026-10-30T10:00:00Z"},
               "Messages": {"EntityArray": [\#(sentMessagesJSON(sentMessages()))
                 {"MessageId": 12, "Text": "See you on Thursday.", "CreatedBy": 2, "CreatedByName": "Sam Teacher", "Created": "2026-10-30T10:00:00Z"},
                 {"MessageId": 11, "Text": "Here is the outline.", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-10-29T15:00:00Z",
                  "AttachmentName": "outline.pdf", "AttachmentUrl": "/file/11"}
               ], "Total": 2}},
              {"InstantMessageThreadId": 301, "SortIndex": 800, "LastReadInstantMessageId": 20,
               "Participants": [{"PersonId": 3, "FullName": "Robin Example"}],
               "LastMessage": {"MessageId": 20, "Text": "Thanks", "CreatedByName": "Robin Example", "Created": "2026-10-20T09:00:00Z"}},
              \#(FixtureRichText.labThread(id: 302, sortIndex: 700))
            ], "Total": 3}, "HasMore": false}
            """#
        case "courses/{id}/calendarevents/v1":
            return FixtureResponses.page(#"""
            {"Id": 51, "EventTitle": "Lecture", "Description": "Lecture", "LocationTitle": "Room 41", "CourseId": 11,
             "FromDate": "\#(FixtureResponses.lectureStart.ISO8601Format())", "ToDate": "\#(FixtureResponses.lectureEnd.ISO8601Format())"},
            {"Id": 52, "EventTitle": "Exercise", "Description": "Exercise", "LocationTitle": "Room 52", "CourseId": 11,
             "FromDate": "2026-11-06T08:00:00Z", "ToDate": "2026-11-06T10:00:00Z"}
            """#, count: 2)
        case "calendar/events/v1":
            return FixtureResponses.page(#"""
            {"EventId": 41, "EventTitle": "Lecture", "Description": "Lecture", "LocationFriendlyName": "Room 41",
             "FromDate": "\#(FixtureResponses.lectureStart.ISO8601Format())", "ToDate": "\#(FixtureResponses.lectureEnd.ISO8601Format())",
             "EventType": "Course", "CourseId": 11, "LocationId": 11, "LocationTitle": "Course one"}
            """#, count: 1)
        case "courses/{id}/participants/v3":
            return FixtureResponses.page(#"""
            {"PersonId": 2, "FullName": "Sam Teacher", "Role": "Teacher"},
            {"PersonId": 1001, "FullName": "Alex Example", "Role": "Student"},
            {"PersonId": 3, "FullName": "Robin Example", "Role": "Student"}
            """#, count: 3)
        case "notifications/v2":
            return FixtureResponses.page(#"""
            {"NotificationId": 1, "Text": "New update in Course one", "PublishedDate": "2026-10-30T10:00:00Z", "IsRead": false,
             "PublishedBy": {"FullName": "Sam Teacher", "ProfileImageUrl": "\#(FixtureAvatarPaths.samPath)"},
             "Url": "/ContentArea/ContentArea.aspx?LocationType=1&LocationID=11&FromNotification=true",
             "ContentUrl": "/Course/Course.aspx?CourseID=11"},
            {"NotificationId": 2, "Text": "Plan updated", "PublishedDate": "2026-10-25T10:00:00Z", "IsRead": true,
             "ContentUrl": "/plans/courses/11/plan/601"}
            """#, count: 2)
        case "courses/{id}/bulletins/v1":
            if request.path.contains("/13/") { return FixtureResponses.page("", count: 0) }
            return FixtureResponses.page(#"""
            {"LightBulletinId": 5, "Text": "<p>Exam moved to <b>Friday</b>.</p>", "Pinned": true, "AllowComments": true,
             "CommentsCount": 1, "PublishedDate": "2026-10-28T08:00:00Z", "PublishedBy": {"FullName": "Sam Teacher", "ProfileImageUrl": "\#(FixtureAvatarPaths.samPath)"}},
            {"LightBulletinId": 4, "Text": "\#(FixtureRichText.announcement)", "AllowComments": false, "CommentsCount": 0,
             "PublishedDate": "2026-10-26T08:00:00Z", "PublishedBy": {"FullName": "Sam Teacher", "ProfileImageUrl": "\#(FixtureAvatarPaths.samPath)"}}
            """#, count: 2)
        case "lightbulletins/{id}/comments/v1":
            return FixtureResponses.page(#"""
            {"Id": 76, "CommentText": "Noted", "AllowEditComment": false, "AllowDeleteComment": false,
             "CreatedDateTime": "2026-10-28T09:00:00Z", "Author": {"PersonId": 3, "FullName": "Robin Example"}}
            """#, count: 1)
        case "assignments/{id}/v1":
            // Only the CustomActivity task is an assignment; the live site answers others with 403.
            guard request.path.contains("/70/") else { return nil }
            return #"""
            {"ElementId": 70, "Title": "Essay draft", "Text": "<p>Write <b>500</b> words.</p>", "Deadline": "\#(FixtureResponses.openDeadline)",
             "SubmissionType": "Individual", "Files": [{"FileId": 1, "Name": "brief.pdf", "Size": 2048}]}
            """#
        case "courses/cards/starred/v1":
            let starred = [11, 12, 13, 14].filter {
                isStarred($0, $0 == 12 || (stress && $0 == 14))
            }
            let items = starred.map { #"{"CourseId": \#($0), "IsFavouriteCourse": true}"# }.joined(separator: ",")
            return FixtureResponses.page(items, count: starred.count)
        case "instantmessages/recipients/search/v1":
            return #"""
            [{"Id": 3, "Label": "Robin Example", "UserName": "robin", "TypeName": "Person", "CanReceive": true, "RoleInHierarchyTitle": "Student"},
             {"Id": 40, "Label": "Course one", "TypeName": "Course", "CanReceive": true}]
            """#
        case "instantmessages/messagethreads/{id}/messages/v3":
            if request.path.contains("/300/"), paginatedMessages,
               !request.query.contains(where: { $0.name == "fromId" }) {
                let items = (100..<130).reversed().map { id in
                    #"{"MessageId": \#(id), "Text": "Recent history message \#(id)", "CreatedByName": "Sam Teacher"}"#
                }.joined(separator: ",")
                return #"{"HasMore": true, "Messages": \#(FixtureResponses.page(items, count: 30))}"#
            }
            return #"""
            {"HasMore": false, "Messages": {"CurrentPageIndex": 0, "EntityArray": [
              {"MessageId": 5, "Text": "Earlier message", "CreatedByName": "Sam Teacher", "Created": "2026-10-01T09:00:00Z"}
            ]}}
            """#
        case "pages/{id}/v1":
            return #"""
            {"elementId": 703, "title": "Course page", "layout": "OneColumn", "isActive": true, "contentBlocks": [
              {"contentBlockId": 1, "type": "Text", "title": "Welcome", "order": 1,
               "processedText": "<p>This course meets <b>twice</b> a week.</p><ul><li>Bring the reader</li><li>Arrive on time</li></ul>"}
            ]}
            """#
        default:
            return nil
        }
    }

    /// Messages sent in this run, newest first, followed by a comma when present.
    private static func sentMessagesJSON(_ texts: [String]) -> String {
        texts.enumerated().reversed().map { index, text in
            let quoted = (try? String(decoding: JSONSerialization.data(withJSONObject: [text], options: [.fragmentsAllowed]), as: UTF8.self)) ?? "[\"\"]"
            return #"{"MessageId": \#(100 + index), "Text": \#(quoted.dropFirst().dropLast()), "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-10-31T09:00:00Z"},"#
        }.joined()
    }
}

/// Made-up formatted text for the fixtures: an announcement with headings, lists, links and
/// emphasis, and conversations with messages from both sides. JSON-escaped for the bodies above.
enum FixtureRichText {
    static let announcement = #"<h3>Week three</h3><p>Hi all, a few things before <strong>Thursday</strong>:</p>"#
        + #"<ol><li>Read <em>chapter 4</em> and the <a href=\"https://example.itslearning.com/file/12\">lab notes</a></li>"#
        + #"<li>Bring the lab sheet<ul><li>Printed, <u>not</u> on a phone</li><li>Signed by your partner</li></ul></li></ol>"#
        + #"<h4>Hand-in</h4><p style=\"color:#c00;font-size:20px\">The report closes at <b>noon</b>.<br>Late work is marked <s>down</s> as zero.</p>"#
        + #"<blockquote>Ask in the forum first; most questions are answered there.</blockquote>"#

    /// A one-to-one thread: runs of received and sent messages, with formatting and a link.
    static func labThread(id: Int, sortIndex: Int) -> String {
        #"""
        {"InstantMessageThreadId": \#(id), "Name": "Lab report", "SortIndex": \#(sortIndex), "LastReadInstantMessageId": 34,
         "Participants": [{"PersonId": 4, "FullName": "Kim Example", "ProfileImageUrl": "\#(FixtureAvatarPaths.kimPath)"}, {"PersonId": 1001, "FullName": "Alex Example"}],
         "LastMessage": {"MessageId": 34, "Text": "Great, thanks!", "CreatedBy": 4, "CreatedByName": "Kim Example", "Created": "2026-10-27T14:20:00Z"},
         "Messages": {"EntityArray": [
           {"MessageId": 34, "Text": "Great, thanks!", "CreatedBy": 4, "CreatedByName": "Kim Example", "Created": "2026-10-27T14:20:00Z"},
           {"MessageId": 33, "Text": "Done. I also fixed the <b>units</b> in table 2.", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-10-27T14:12:00Z"},
           {"MessageId": 32, "Text": "Sure, on it now.", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-10-27T14:10:00Z"},
           {"MessageId": 31, "Text": "<p>Two things left:</p><ul><li>the <i>method</i> section</li><li>the graph labels</li></ul>", "CreatedBy": 4, "CreatedByName": "Kim Example", "Created": "2026-10-27T13:02:00Z"},
           {"MessageId": 30, "Text": "Hi! Could you check the draft?\nIt's at https://example.itslearning.com/file/30", "CreatedBy": 4, "CreatedByName": "Kim Example", "Created": "2026-10-27T13:00:00Z"}
         ], "Total": 5}}
        """#
    }

    /// Recent messages for a group thread whose last message is `last`, from three people.
    static func groupMessages(last: Int, at stamp: String) -> String {
        #"""
        , "Messages": {"EntityArray": [
           {"MessageId": \#(last - 1), "Text": "<p>I can take the <b>introduction</b> and the sources.</p>", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "\#(stamp)"},
           {"MessageId": \#(last - 2), "Text": "<p>Plan for Friday:</p><ol><li>Outline</li><li>Split the sections</li></ol>", "CreatedBy": 2, "CreatedByName": "Sam Teacher", "Created": "\#(stamp)"},
           {"MessageId": \#(last - 3), "Text": "Morning all", "CreatedBy": 2, "CreatedByName": "Sam Teacher", "Created": "\#(stamp)"}
         ], "Total": 3}
        """#
    }
}

#endif
