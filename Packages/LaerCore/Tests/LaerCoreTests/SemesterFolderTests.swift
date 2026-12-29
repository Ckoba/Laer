import Foundation
@testable import LaerFixtures
import Testing
@testable import LaerCore

/// A semester read from a folder on this Mac is served through the same client as a real account. Every value is invented.
struct SemesterFolderTests {
    private static let json = #"""
    {"courses": [
      {"id": 71, "title": "Harbour Studies, autumn", "code": "XMPL-71", "updated": "2026-12-01T09:00:00Z", "topics": ["Tides", "Boats"],
       "sessions": [
         {"id": 7101, "title": "Lecture 1: Low tide", "topic": "Tides", "start": "2026-09-07T08:00:00Z", "end": "2026-09-07T10:00:00Z",
          "booking": "Lecture - Quay 1", "description": "<p>Why the water leaves.</p>", "readings": "Example, A. (2020), Mud", "files": [901, 902]},
         {"id": 7102, "title": "Lecture 2: Rowing", "topic": "Boats", "start": "2026-09-14T08:00:00Z", "end": "2026-09-14T10:00:00Z", "files": [903]},
         {"id": 7103, "files": []}],
       "resources": [
         {"id": 801, "name": "Tides", "items": [{"id": 901, "name": "Slides_final(2).pptx", "path": "files/a.pptx"},
                                                 {"id": 802, "name": "Older", "items": [{"id": 902, "name": "Mud", "path": "files/b.pdf"}]}]},
         {"id": 903, "name": "Rowing.pdf"},
         {"id": 904, "name": "About the exam", "text": "<p>Four hours, on paper.</p>"}],
       "posts": [{"id": 11, "by": "Tomas Example", "date": "2026-12-01T09:00:00Z", "text": "<p>Bring a pencil.</p>", "isPinned": true}],
       "updates": [{"id": 12, "by": "Ingrid Example", "date": "2026-12-02T09:00:00Z", "text": "Ingrid Example added Rowing.pdf", "file": 903}],
       "bookings": [{"id": 13, "title": "Exercises - Quay 2", "start": "2026-09-08T08:00:00Z", "end": "2026-09-08T10:00:00Z"}],
       "people": [{"id": 21, "name": "Ingrid Example", "role": "Teacher"}, {"id": 31, "name": "Søren Example"}]},
      {"id": 72, "title": "Knots, spring", "isActive": false}],
     "conversations": [{"id": 5, "name": "Crew", "people": [{"id": 31, "name": "Søren Example"}], "unread": 1,
       "messages": [{"by": 1001, "date": "2026-12-20T09:00:00Z", "text": "Ahoy"}, {"by": 31, "date": "2026-12-20T10:00:00Z", "text": "Ahoy back"}]}],
     "tasks": [{"id": 1, "title": "Tie a knot", "course": 71, "element": 905, "deadline": "2026-12-10T22:59:00Z", "status": "Completed", "text": "<p>One knot.</p>",
        "answer": {"id": 950, "submitted": "2026-12-10T17:59:00Z", "text": "<p>Tied.</p>", "files": [{"id": 951, "name": "Knot.pdf"}]}},
       {"id": 2, "title": "Untie it", "course": 71, "element": 906, "deadline": "2026-12-11T22:59:00Z", "status": "NotStarted", "late": false, "text": "<p>Again.</p>"}],
     "notifications": [{"id": 12, "course": 71, "by": "Ingrid Example", "date": "2026-12-02T09:00:00Z", "text": "Ingrid Example added Rowing.pdf", "file": 903}]}
    """#

    private struct Copy {
        let semester: SemesterFixtures
        let client: ItslearningClient
    }

    /// Runs `body` with a way to open the folder, which can be used twice, as quitting and opening again does.
    private func withFolder(_ json: String = Self.json, _ body: (() throws -> Copy) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: data.appending(path: SemesterFolder.fileName))
        try await body {
            let semester = try SemesterFixtures(folder: data, writes: SemesterWrites(folder: root.appending(path: "state")))
            return Copy(semester: semester, client: ItslearningClient(
                transport: FixtureWorld(FixtureResponses(semester: semester)), profileTimeZone: FixtureResponses.profileTimeZone))
        }
    }

    @Test func plansKeepTheirOrderDatesTopicsAndFiles() async throws {
        try await withFolder { open in
            let client = try open().client
            #expect(try await client.allCourses().items.map(\.title) == ["Harbour Studies, autumn", "Knots, spring"])
            #expect(try await client.starredCourses().items.map(\.courseId) == [71])
            let plans = try await client.plans(courseId: 71).items
            #expect(plans.map(\.planId) == [7101, 7102, 7103])
            #expect(plans[0].start == ISO8601DateFormatter().date(from: "2026-09-07T08:00:00Z"))
            #expect(plans.map { $0.topic?.name } == ["Tides", "Boats", nil])
            #expect(plans[0].elements?.map(\.title) == ["Slides_final(2).pptx", "Mud"])
            #expect(plans[2].start == nil)
            #expect(try await client.plans(courseId: 72).items.isEmpty)
        }
    }

    @Test func resourcesKeepTheirFoldersAndSearchFindsAFileOnce() async throws {
        try await withFolder { open in
            let copy = try open()
            let root = try await copy.client.rootResources(courseId: 71).items
            #expect(root.map(\.title) == ["Tides", "Rowing.pdf", "About the exam"])
            #expect(root.map(\.isFolder) == [true, false, false])
            let inner = try await copy.client.folderResources(courseId: 71, folderId: 801).items
            #expect(inner.map(\.title) == ["Slides_final(2).pptx", "Older"])
            #expect(try await copy.client.searchResources(courseId: 71, text: "mud").items.map(\.elementId) == [902])
            #expect(copy.semester.files[901]?.url?.lastPathComponent == "a.pptx")
            #expect(copy.semester.files[903]?.url == nil)
            #expect(try await copy.client.page(elementId: 904).contentBlocks?.first?.processedText == "<p>Four hours, on paper.</p>")
        }
    }

    @Test func postsUpdatesCalendarAndTasksComeFromTheFolderAlone() async throws {
        try await withFolder { open in
            let client = try open().client
            #expect(try await client.bulletins(courseId: 71).items.map(\.bulletinId) == [11])
            let request = ReadRequest(path: "/restapi/personal/courses/71/stream/v1", routeTemplate: "courses/{id}/stream/v1")
            let stream = try #require(try open().semester.body(for: request, isStarred: { $1 }))
            #expect(stream.contains("Ingrid Example added Rowing.pdf") && stream.contains("Tomas Example posted an update"))
            let calendar = ReadRequest(path: "/restapi/personal/calendar/events/v1", routeTemplate: "calendar/events/v1")
            let events = try #require(try open().semester.body(for: calendar, isStarred: { $1 }))
            #expect(events.contains("Lecture - Quay 1") && events.contains("Exercises - Quay 2") && !events.contains("7102"))
            #expect(try await client.participants(courseId: 71).items.map(\.fullName) == ["Ingrid Example", "Søren Example"])
        }
    }

    @Test func anAssignmentHoldsItsAnswerAndItsRuleForLateOnes() async throws {
        try await withFolder { open in
            let client = try open().client
            let answered = try await client.assignment(elementId: 905)
            #expect(answered.answerId == 950 && answered.isSubmissionAfterDeadlineAllowed == nil)
            let answer = try await client.assignmentAnswer(elementId: 905, personId: SemesterFolder.me)
            #expect(answer.isDraft == false && answer.submitted != nil && answer.text == "<p>Tied.</p>")
            #expect(answer.files?.map(\.name) == ["Knot.pdf"])
            let overdue = try await client.assignment(elementId: 906)
            #expect(overdue.answerId == nil && overdue.isSubmissionAfterDeadlineAllowed == false)
            await #expect(throws: APIError.notFound) { try await client.assignmentAnswer(elementId: 906, personId: SemesterFolder.me) }
        }
    }

    /// The tester sends a message with a file, reads the bell, stars a course and quits. All of it is there after.
    @Test func whatWasDoneIsStillThereAfterReopening() async throws {
        try await withFolder { open in
            let first = try open()
            #expect(try await first.client.unreadThreadCount() == 1)
            #expect(try await first.client.notifications().filter { $0.isRead == false }.count == 1)
            let upload = try #require(first.semester.answer(WriteRequest(
                method: .post, path: "/x", body: .multipart([UploadPart(fileName: "Mud.pdf", contentType: "application/pdf", data: Data("mud".utf8))]),
                routeTemplate: "instantmessages/attachment/v1")))
            let files = try JSONDecoder().decode([MessageAttachment].self, from: Data(upload.utf8))
            func send(_ body: [String: Any]) throws -> MessageThread {
                let data = try JSONSerialization.data(withJSONObject: body)
                let answer = try #require(first.semester.answer(WriteRequest(
                    method: .post, path: "/restapi/personal/instantmessages/v2", body: .json(data),
                    routeTemplate: "instantmessages/v2")))
                return try ItslearningClient.decode(MessageThread.self, from: Data(answer.utf8), route: "instantmessages/v2")
            }
            let replied = try send(["Text": "Here it is", "InstantMessageThreadId": 5, "FileIds": files.map(\.fileId)])
            #expect(replied.threadId == 5 && replied.lastMessage?.attachmentName == "Mud.pdf")
            let started = try send(["Text": "Only you", "ToPersonIds": [31]])
            #expect(started.threadId != 5)
            #expect(first.semester.answer(WriteRequest(method: .put, path: "/restapi/personal/courses/72/toggleFavorite/v1",
                                                       routeTemplate: "courses/{id}/toggleFavorite/v1")) != nil)
            #expect(first.semester.answer(WriteRequest(method: .put, path: "/restapi/personal/notifications/v2", body: .json(Data(#"[{"NotificationId": 12, "IsRead": true}]"#.utf8)),
                                                       routeTemplate: "notifications/v2")) != nil)

            let second = try open()
            #expect(try await second.client.messages(threadId: 5).messages.map(\.text) == ["Here it is", "Ahoy back", "Ahoy"])
            #expect(try await second.client.messages(threadId: started.threadId).messages.map(\.text) == ["Only you"])
            #expect(try await second.client.unreadThreadCount() == 0)
            #expect(try await second.client.notifications().filter { $0.isRead == false }.count == 0)
            #expect(try await second.client.starredCourses().items.map(\.courseId) == [71, 72])
            let address = try #require(replied.lastMessage?.attachmentUrl)
            #expect(second.semester.writes?.attachment(at: address)?.data == Data("mud".utf8))
        }
    }

    @Test func aBrokenFolderIsAnErrorAndNotAnotherSemester() async throws {
        try await withFolder(#"{"courses": [{"id": 71}]}"#) { open in
            #expect(throws: DecodingError.self) { try open() }
        }
    }
}
