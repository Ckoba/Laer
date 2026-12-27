import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

/// Write tests make no reads. One that does fails here.
private struct NoReads: ReadTransport {
    func send(_ request: ReadRequest) async throws -> ReadResponse {
        Issue.record("A write test made a read")
        return ReadResponse(status: 404, contentType: "application/json", body: Data())
    }
}

/// Records writes and answers each route with a canned response. Never touches a network.
private func recorder(_ answers: [String: ReadResponse]) -> RecordingTransport {
    RecordingTransport(writes: answers, reads: NoReads())
}

private func jsonObject(_ request: WriteRequest?) throws -> Any {
    guard case .json(let data)? = request?.body else { throw APIError.notJSON }
    return try JSONSerialization.jsonObject(with: data)
}

private let emptyOK = ReadResponse(status: 200, contentType: "application/json", body: Data())

@Suite struct WriteTests {
    let thread = #"{"InstantMessageThreadId": 300, "LastMessage": {"MessageId": 13, "Text": "Hi"}}"#

    @Test func replyPostsToThreadWithAttachments() async throws {
        let transport = recorder(["instantmessages/v2": .json(thread)])
        let result = try await ItslearningWriter(transport: transport)
            .sendMessage(text: "Hi", threadId: 300, attachmentIds: ["guid-1"])
        #expect(result.threadId == 300)
        let write = try #require(transport.writes.first)
        #expect(write.method == .post)
        #expect(write.path == "/restapi/personal/instantmessages/v2")
        let body = try #require(try jsonObject(write) as? [String: Any])
        #expect(body["Text"] as? String == "Hi")
        #expect(body["InstantMessageThreadId"] as? Int == 300)
        #expect(body["FileIds"] as? [String] == ["guid-1"])
        #expect(body["ToPersonIds"] == nil)
    }

    @Test func messageWithoutTargetIsRefusedBeforeSending() async throws {
        let transport = recorder([:])
        let part = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("draft".utf8))
        await #expect(throws: WriteError.missingTarget) {
            try await ItslearningWriter(transport: transport).sendMessage(text: "Hi", attachments: [part])
        }
        #expect(transport.writes.isEmpty)
    }

    @Test func failedWriteIsNotRetried() async throws {
        let transport = recorder([
            "instantmessages/attachment/v1": .json(#"[{"Item1":"draft-1"}]"#),
            "instantmessages/v2": .json("{}", status: 503),
        ])
        let part = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("draft".utf8))
        await #expect(throws: APIError.server(status: 503)) {
            try await ItslearningWriter(transport: transport).sendMessage(text: "Hi", threadId: 1, attachments: [part])
        }
        #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/attachment/v1", "instantmessages/v2"])
        #expect(ItslearningWriter.failureMessage(for: APIError.server(status: 503)) ==
            "The service had a problem. Check whether it went through before trying again.")
    }

    /// The server took the message, so an answer Laer can't read must not read as "not sent".
    @Test(arguments: ["{}", "", "not json"])
    func anAcceptedWriteWithAnUnreadableAnswerIsUnconfirmed(body: String) async throws {
        let transport = recorder([
            "instantmessages/v2": .json(body), "assignments/{id}/answers/v1": .json(body),
        ])
        let writer = ItslearningWriter(transport: transport)
        await #expect(throws: WriteError.unconfirmed) { try await writer.sendMessage(text: "Hi", threadId: 1) }
        await #expect(throws: WriteError.unconfirmed) { try await writer.submitAnswer(elementId: 70, text: "Hi", files: []) }
        #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/v2", "assignments/{id}/answers/v1"])
    }

    /// An attachment goes to temporary storage first. Without a readable answer the message is never sent.
    @Test func anUnreadableUploadAnswerStopsBeforeTheMessage() async throws {
        let transport = recorder(["instantmessages/attachment/v1": .json("{}"), "instantmessages/v2": .json(thread)])
        let part = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("draft".utf8))
        await #expect(throws: APIError.self) {
            try await ItslearningWriter(transport: transport).sendMessage(text: "Hi", threadId: 1, attachments: [part])
        }
        #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/attachment/v1"])
    }

    @Test func loginPageAnswerIsSignedOut() async throws {
        let transport = recorder(["notifications/v2": ReadResponse(status: 200, contentType: "text/html", body: Data("<html>".utf8))])
        await #expect(throws: APIError.signedOut) {
            try await ItslearningWriter(transport: transport).markNotificationsRead([1])
        }
    }

    @Test func writeThatCannotReachTheServerSaysNothingWasSent() async throws {
        // Nothing listens on port 1, so the connection is refused before any byte of the write leaves.
        let transport = BearerTransport(
            baseURL: URL(string: "https://127.0.0.1:1")!,
            box: TokenBox(tokens: OAuthTokens(accessToken: "synthetic", refreshToken: "synthetic", expiresAt: .distantFuture)))
        do {
            _ = try await transport.sendWrite(WriteRequest(method: .post, path: "/restapi/personal/x/v1", routeTemplate: "x/v1"))
            Issue.record("A refused connection must fail")
        } catch {
            #expect(ItslearningWriter.failureMessage(for: error) == "You appear to be offline. Nothing was sent.")
        }
    }

    @Test func lostWriteResponseReportsAnUnknownOutcome() {
        let errors: [any Error] = [
            URLError(.timedOut),
            URLError(.networkConnectionLost),
            URLError(.badServerResponse),
            URLError(.cannotParseResponse),
            URLError(.cannotDecodeRawData),
            URLError(.cannotDecodeContentData),
            URLError(.zeroByteResource),
            URLError(.httpTooManyRedirects),
        ]
        for error in errors {
            #expect(ItslearningWriter.failureMessage(for: error) ==
                "Laer couldn't confirm whether this went through. Check on the website before trying again.")
        }
        let preSendOffline: [any Error] = [
            APIError.offline,
            URLError(.notConnectedToInternet),
            URLError(.cannotFindHost),
            URLError(.cannotConnectToHost),
            URLError(.dnsLookupFailed),
        ]
        for error in preSendOffline {
            #expect(ItslearningWriter.failureMessage(for: error) == "You appear to be offline. Nothing was sent.")
        }
    }

    @Test func markReadSendsOnlyReadTrue() async throws {
        let transport = recorder(["notifications/v2": emptyOK])
        try await ItslearningWriter(transport: transport).markNotificationsRead([4, 5])
        let write = try #require(transport.writes.first)
        #expect(write.method == .put)
        let body = try #require(try jsonObject(write) as? [[String: Any]])
        #expect(body.map { $0["NotificationId"] as? Int } == [4, 5])
        #expect(body.allSatisfy { $0["IsRead"] as? Bool == true })
    }

    @Test(arguments: ["[]", #"[{"m_Item1":"","m_Item2":"notes.pdf"}]"#])
    func refusedMessageAttachmentPreventsSend(body: String) async throws {
        let transport = recorder([
            "instantmessages/attachment/v1": .json(body),
            "instantmessages/v2": .json(#"{"InstantMessageThreadId":12}"#),
        ])
        let part = UploadPart(fileName: "notes.pdf", contentType: "application/pdf", data: Data("%PDF".utf8))
        await #expect(throws: WriteError.uploadRejected) {
            try await ItslearningWriter(transport: transport)
                .sendMessage(text: "Draft", threadId: 12, attachments: [part])
        }
        #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/attachment/v1"])
    }

    @Test func attachmentUploadIsMultipartAndDecodesTuples() async throws {
        let transport = recorder(["instantmessages/attachment/v1": .json(#"[{"m_Item1": "guid-1", "m_Item2": "notes.pdf"}]"#)])
        let part = UploadPart(fileName: "notes \"final\".pdf", contentType: "application/pdf", data: Data("%PDF".utf8))
        let attachments = try await ItslearningWriter(transport: transport).uploadMessageAttachment(part)
        #expect(attachments == [MessageAttachment(fileId: "guid-1", name: "notes.pdf")])

        let encoded = try #require(transport.writes.first?.encodedBody(boundary: "B"))
        #expect(encoded.contentType == "multipart/form-data; boundary=B")
        let text = String(decoding: encoded.data, as: UTF8.self)
        #expect(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes 'final'.pdf\"\r\n"))
        #expect(text.contains("Content-Type: application/pdf\r\n\r\n%PDF\r\n"))
        #expect(text.hasSuffix("--B--\r\n"))
    }

    @Test func deleteAndStarUseDocumentedRoutes() async throws {
        let message = #"{"MessageId": 12, "IsDeleted": true, "IsStarred": true}"#
        let transport = recorder([
            "instantmessages/{id}/v1": .json(message),
            "instantmessages/togglemessagestar/{id}/v1": .json(message),
        ])
        let writer = ItslearningWriter(transport: transport)
        #expect(try await writer.deleteMessage(messageId: 12).isDeleted == true)
        #expect(try await writer.toggleMessageStar(messageId: 12).isStarred == true)
        #expect(transport.writes.map(\.method) == [.delete, .put])
        #expect(transport.writes.map(\.path) == [
            "/restapi/personal/instantmessages/12/v1",
            "/restapi/personal/instantmessages/togglemessagestar/12/v1",
        ])
    }

    /// Windows and old Mac line breaks become the same paragraphs and line breaks.
    @Test(arguments: [
        ("First\r\nContinued\r\n\r\nSecond & last", "<p>First<br>Continued</p><p>Second &amp; last</p>"),
        ("First\rContinued\r\rSecond", "<p>First<br>Continued</p><p>Second</p>"),
    ])
    func assignmentAnswerFormatsWindowsAndOldMacLineBreaks(_ text: String, _ html: String) async throws {
        let transport = recorder(["assignments/{id}/answers/v1": .json(#"{"AnswerId":55}"#)])
        _ = try await ItslearningWriter(transport: transport).submitAssignment(
            elementId: 70, text: text, attachments: [])
        let body = try #require(try jsonObject(transport.writes.first) as? [String: Any])
        #expect(body["Text"] as? String == html)
    }

    @Test func fileOnlyAnswerOmitsText() async throws {
        let transport = recorder([
            "fileupload/temp/v1": .json(#"{"FileRepoId": "repo-1", "SignedFileRepoId": "signed-1", "Name": "essay.pdf", "MimeType": "application/pdf", "SourceType": "Dropbox"}"#),
            "assignments/{id}/answers/v1": .json(#"{"AnswerId": 55}"#),
        ])
        let part = UploadPart(fileName: "essay.pdf", contentType: "application/pdf", data: Data("%PDF".utf8))
        let answerId = try await ItslearningWriter(transport: transport)
            .submitAssignment(elementId: 70, text: " \n", attachments: [part])
        #expect(answerId == 55)
        let body = try #require(try jsonObject(transport.writes.last) as? [String: Any])
        let files = try #require(body["Files"] as? [[String: Any]])
        #expect(files.first?["FileRepoId"] as? String == "repo-1")
        #expect(files.first?["SourceType"] == nil)
        #expect(body["Text"] == nil)
    }

    @Test func assignmentDeadlinePassedWhileOpenPreventsAllWrites() async throws {
        let assignment = try ItslearningClient.decode(Assignment.self, from: Data(#"""
            {"ElementId":70,"Deadline":"2026-01-01T12:00:00Z","IsSubmissionAfterDeadlineAllowed":false}
            """#.utf8), route: "assignments/{id}/v1")
        let deadline = try #require(assignment.deadline)
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: deadline.addingTimeInterval(-1)) == nil)
        let transport = recorder([
            "fileupload/temp/v1": .json(#"{"FileRepoId":"fixture"}"#),
            "assignments/{id}/answers/v1": .json("{}", status: 400),
        ])
        let part = UploadPart(fileName: "essay.txt", contentType: "text/plain", data: Data("Fixture".utf8))

        await #expect(throws: WriteError.assignmentUnavailable("The deadline has passed and late answers are not accepted")) {
            try await ItslearningWriter(transport: transport)
                .submitAssignment(for: assignment, text: "Draft", attachments: [part])
        }
        #expect(transport.writes.map(\.routeTemplate).isEmpty)
    }

    @Test func refusedUploadStopsSubmission() async {
        let transport = recorder(["fileupload/temp/v1": .json("{}", status: 400)])
        let part = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("draft".utf8))
        await #expect(throws: WriteError.refused) {
            try await ItslearningWriter(transport: transport)
                .submitAssignment(elementId: 70, text: "Draft", attachments: [part, part])
        }
        #expect(transport.writes.map(\.routeTemplate) == ["fileupload/temp/v1"])
        #expect(ItslearningWriter.failureMessage(for: WriteError.refused) == "itslearning refused this. Nothing changed.")
    }

    @Test func assignmentSubmissionRespectsDeadlineAndPermissions() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var assignment = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId":70}"#.utf8))
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == nil)

        assignment.deadline = now
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == nil)

        // Laer says late answers are refused only where itslearning does; the form stays closed either way.
        assignment.deadline = now.addingTimeInterval(-1)
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == "The deadline has passed")
        assignment.isSubmissionAfterDeadlineAllowed = false
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) ==
            "The deadline has passed and late answers are not accepted")

        assignment.isSubmissionAfterDeadlineAllowed = true
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == nil)

        // A past active-to date closes the assignment even when late answers are allowed.
        assignment.activeTo = now
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == nil)
        assignment.activeTo = Date(timeIntervalSince1970: 221_845_392_000) // Year 9000 placeholder
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) == nil)
        assignment.activeTo = now.addingTimeInterval(-1)
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) ==
            "This assignment is no longer open for submissions")

        assignment.activeTo = nil
        assignment.isSubmissionAfterDeadlineAllowed = false
        assignment.canParticipate = false
        #expect(ItslearningWriter.assignmentSubmissionUnavailableReason(for: assignment, now: now) ==
            "You can't submit an answer to this assignment")
    }

    @Test(arguments: [false, true])
    func assignmentBeforeOpeningPreventsAllWrites(isActive: Bool) async throws {
        let assignment = try ItslearningClient.decode(Assignment.self, from: Data("""
            {"ElementId":70,"IsActive":\(isActive),"ActiveFrom":"2099-01-01T10:00:00Z"}
            """.utf8), route: "assignments/{id}/v1")
        let transport = recorder([
            "fileupload/temp/v1": .json(#"{"FileRepoId":"fixture"}"#),
            "assignments/{id}/answers/v1": .json(#"{"AnswerId":55}"#),
        ])
        let part = UploadPart(fileName: "notes.pdf", contentType: "application/pdf", data: Data("%PDF".utf8))
        await #expect(throws: WriteError.assignmentUnavailable("This assignment isn't open for submissions yet")) {
            try await ItslearningWriter(transport: transport)
                .submitAssignment(for: assignment, text: "Draft", attachments: [part])
        }
        #expect(transport.writes.isEmpty)
    }

    @Test func assignmentPastActiveToPreventsAllWrites() async throws {
        let assignment = try ItslearningClient.decode(Assignment.self, from: Data(#"""
            {"ElementId":70,"ActiveTo":"2026-01-01T12:00:00Z","IsSubmissionAfterDeadlineAllowed":true}
            """#.utf8), route: "assignments/{id}/v1")
        let transport = recorder([
            "fileupload/temp/v1": .json(#"{"FileRepoId":"fixture"}"#),
            "assignments/{id}/answers/v1": .json("{}", status: 400),
        ])
        let part = UploadPart(fileName: "essay.txt", contentType: "text/plain", data: Data("Fixture".utf8))

        await #expect(throws: WriteError.assignmentUnavailable("This assignment is no longer open for submissions")) {
            try await ItslearningWriter(transport: transport)
                .submitAssignment(for: assignment, text: "Draft", attachments: [part])
        }
        #expect(transport.writes.map(\.routeTemplate).isEmpty)
    }

    @Test func taskStatusPathDependsOnElementKind() async throws {
        let transport = recorder([
            "assignments/{id}/tasks/status/v1": emptyOK,
            "element/embedded/{id}/tasks/status/v1": emptyOK,
        ])
        let writer = ItslearningWriter(transport: transport)
        try await writer.setTaskStatus(elementId: 70, personId: 1001, status: .completed, isAssignment: true)
        try await writer.setTaskStatus(elementId: 71, personId: 1001, status: .completed, isAssignment: false)
        #expect(transport.writes.map(\.path) == [
            "/restapi/personal/assignments/70/tasks/status/v1",
            "/restapi/personal/element/embedded/71/tasks/status/v1",
        ])
        let body = try #require(try jsonObject(transport.writes.first) as? [String: Any])
        #expect(body["TaskStatus"] as? String == "Completed")
        #expect(body["PersonIds"] as? [Int] == [1001])
    }

    @Test func commentsPostEditDelete() async throws {
        let transport = recorder([
            "lightbulletins/{id}/comments/v2": .json(#"{"Id": 9, "CommentText": "Thanks", "AllowEditComment": true, "Author": {"FullName": "Alex Example"}}"#),
            "lightbulletins/comments/{id}/v2": emptyOK,
            "lightbulletins/comments/{id}/v1": emptyOK,
        ])
        let writer = ItslearningWriter(transport: transport)
        let comment = try await writer.postComment(bulletinId: 5, text: "Thanks")
        #expect(comment.commentId == 9)
        try await writer.editComment(commentId: 9, text: "Thanks again")
        try await writer.deleteComment(commentId: 9)
        #expect(transport.writes.map(\.method) == [.post, .put, .delete])
        let edit = try #require(try jsonObject(transport.writes[1]) as? [String: String])
        #expect(edit == ["Comment": "Thanks again"])
    }

    @Test func favoriteToggleHasNoBody() async throws {
        let transport = recorder(["courses/{id}/toggleFavorite/v1": emptyOK])
        try await ItslearningWriter(transport: transport).toggleFavorite(courseId: 11)
        #expect(transport.writes.first?.body == WriteBody.none)
        #expect(transport.writes.first?.encodedBody() == nil)
    }

    @Test func personalUploadSavesIntoFolder() async throws {
        let transport = recorder([
            "yourfiles/files/temp/v1": .json(#"{"Id": "u1", "Name": "cv.pdf", "MimeType": "application/pdf", "SignedFileRepoId": "s1", "Signature": "sig"}"#),
            "yourfiles/private/folders/{id}/files/v1": .json(#"[{"FileId": 6, "Name": "cv.pdf", "FileSize": 12, "FolderId": 3}]"#),
        ])
        let saved = try await ItslearningWriter(transport: transport)
            .uploadPersonalFile(UploadPart(fileName: "cv.pdf", contentType: "application/pdf", data: Data("%PDF".utf8)), folderId: 3)
        #expect(saved.first?.fileId == 6)
        let body = try #require(try jsonObject(transport.writes.last) as? [[String: Any]])
        #expect(body.first?["Id"] as? String == "u1")
    }

    @Test func rejectedPersonalUploadStopsBeforeSaving() async throws {
        let transport = recorder([
            "yourfiles/files/temp/v1": .json(#"[{"Id": "u1", "Error": "Too large"}]"#),
        ])
        await #expect(throws: WriteError.uploadRejected) {
            try await ItslearningWriter(transport: transport)
                .uploadPersonalFile(UploadPart(fileName: "big.bin", contentType: "application/octet-stream", data: Data([1])), folderId: 3)
        }
        #expect(transport.writes.count == 1)
    }
}

@Suite struct WriteRefusalTests {
    @Test func completionModeRefusalIsDistinct() {
        let response = ReadResponse(status: 400, contentType: "text/plain", body: Data("Can't set task status, student can only set task status when completion mode is ManualByStudent.".utf8))
        #expect(throws: WriteError.notStudentCompletable) { try response.validatedWrite() }
    }

    @Test func otherBadRequestIsRefused() {
        let response = ReadResponse(status: 400, contentType: "text/plain", body: Data("Invalid".utf8))
        #expect(throws: WriteError.refused) { try response.validatedWrite() }
    }
}
