import Foundation
import Testing
@testable import LaerCore
import LaerFixtures

/// The rules every saved collection follows, through `SnapshotCollection` against the synthetic routes.
@Suite struct SnapshotCollectionTests {
    private static let world = ItslearningClient(transport: FixtureWorld(), profileTimeZone: FixtureResponses.profileTimeZone)

    private static func store(account: String = "1-1001") throws -> SnapshotStore {
        SnapshotStore(rootDirectory: try makeTemporaryRoot(), accountKey: account)
    }

    private static func read<R>(_ collection: SnapshotCollection<R>, from client: ItslearningClient = world) async throws -> PagedResult<R> {
        try await collection.read(client)
    }

    /// Page zero claiming more records than it holds, so the read stops short.
    private static let partialPage = #"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#

    @Test func savedCopyShowsUntilAReadReplacesIt() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.folder(courseId: 11, folderId: nil)
        let fresh = try await Self.read(collection)
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        _ = try #require(await store.commit(PagedResult(items: Array(fresh.items.prefix(1)), isComplete: true), to: collection, at: then))

        let saved = try #require(await store.saved(collection))
        #expect(saved.records.map(\.elementId) == [fresh.items[0].elementId])
        #expect(saved.lastSuccess == then)
        #expect(saved.isDue())

        let now = Date()
        let committed = try #require(await store.commit(fresh, to: collection, at: now))
        #expect(committed.records == fresh.items)
        #expect(await store.saved(collection)?.records == fresh.items)
        #expect(await store.saved(collection)?.lastSuccess == now)
    }

    @Test func failedReadLeavesTheSavedCopy() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection<Course>.courses
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        _ = try #require(await store.commit(try await Self.read(collection), to: collection, at: then))

        let refusing = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in .json("{}", status: 403) })
        await #expect(throws: APIError.forbidden) { try await Self.read(collection, from: refusing) }
        #expect(await store.saved(collection)?.lastSuccess == then)
        #expect(await store.saved(collection)?.records.count == 3)
    }

    @Test(arguments: [nil, 1] as [Int?])
    func legacyAssignmentDeadlineIsDueUntilSuccessfullyRefreshed(recordVersion: Int?) async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.assignment(elementId: 1)
        let body = #"{"ElementId":1,"Deadline":"2030-01-15T14:00:00","Files":[]}"#
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let transport = RecordingTransport(routes: ["assignments/{id}/v1": body])
        let client = ItslearningClient(transport: transport, profileTimeZone: zone)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = APIDate.Rule.profileZone(.gmt).decoding
        let legacy = try decoder.decode(Assignment.self, from: Data(body.utf8))
        let oldDeadline = try #require(legacy.deadline)
        let now = oldDeadline + 60
        try await store.save(
            [legacy], collection: collection.key, coverage: .complete, checkpoint: nil, at: now - 60,
            recordVersion: recordVersion
        )

        let saved = try #require(await store.saved(collection))
        #expect(saved.records == [legacy])
        #expect(saved.isDue(now: now))

        let refusing = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in .json("{}", status: 403) })
        await #expect(throws: APIError.forbidden) { try await collection.read(refusing) }
        #expect(await store.saved(collection)?.records == [legacy])
        #expect(await store.saved(collection)?.isDue(now: now) == true)

        let unknownZone = ItslearningClient(transport: transport)
        await #expect(throws: APIError.schema("assignments/{id}/v1: invalid value at Deadline")) {
            try await collection.read(unknownZone)
        }
        #expect(await store.saved(collection)?.records == [legacy])
        #expect(await store.saved(collection)?.isDue(now: now) == true)

        let refreshed = try await collection.read(client)
        let deadline = try #require(refreshed.items.first?.deadline)
        #expect(deadline > now)
        _ = try #require(await store.commit(refreshed, to: collection, at: now))
        #expect(await store.saved(collection)?.records == refreshed.items)
        #expect(await store.saved(collection)?.isDue(now: now) == false)
    }

    @Test func assignmentWithAnExplicitOffsetCanRefreshWithoutAProfileZone() async throws {
        let collection = SnapshotCollection.assignment(elementId: 1)
        let body = #"{"ElementId":1,"Deadline":"2030-01-15T14:00:00+02:00"}"#
        let client = ItslearningClient(transport: RecordingTransport(routes: ["assignments/{id}/v1": body]))
        let result = try await collection.read(client)
        let expected = try Date("2030-01-15T12:00:00Z", strategy: .iso8601)
        #expect(result.items.first?.deadline == expected)
    }

    @Test func pageSnapshotDoesNotStoreSignedAttachmentURLs() async throws {
        let store = try Self.store()
        let resource = Resource(elementId: 10, elementType: "LearningToolElement", title: "Page")
        let collection = SnapshotCollection.page(for: resource)
        let body = #"""
            {"elementId":10,"contentBlocks":[{"contentBlockId":1,"files":[
              {"name":"Fixture.pdf","url":"https://example.itslearning.com/file/11?document=one&Signature=fixture-signature"},
              {"name":"Plain.pdf","url":"/file/12"}
            ]}]}
            """#
        let client = ItslearningClient(transport: RecordingTransport(routes: ["pages/{id}/v1": body]))
        let result = try await collection.read(client)
        let liveFiles = try #require(result.items.first?.contentBlocks?.first?.files)
        #expect(liveFiles[0].url?.contains("fixture-signature") == true)
        _ = try #require(await store.commit(result, to: collection, at: Date()))
        let snapshotURL = await store.fileURL(for: collection.key)
        let disk = try String(contentsOf: snapshotURL, encoding: .utf8)
        #expect(!disk.contains("fixture-signature"))
        let cachedFiles = try #require(await store.saved(collection)?.records.first?.contentBlocks?.first?.files)
        #expect(cachedFiles.map(\.name) == ["Fixture.pdf", "Plain.pdf"])
        #expect(cachedFiles[1].url == "/file/12")

        let legacy = #"""
            {"schemaVersion":1,"accountKey":"1-1001","collectionKey":"page-10","records":[\#(body)],"lastSuccess":0,"coverage":"complete"}
            """#
        try Data(legacy.utf8).write(to: snapshotURL)
        #expect(await store.saved(collection)?.records.count == 1)
        #expect(try !String(contentsOf: snapshotURL, encoding: .utf8).contains("fixture-signature"))
    }

    @Test func pageSnapshotRedactsSignedLinksInBothHTMLFieldsAndRewritesLegacyCopies() async throws {
        let store = try Self.store()
        let resource = Resource(elementId: 10, elementType: "LearningToolElement", title: "Page")
        let collection = SnapshotCollection.page(for: resource)
        let body = #"""
            {"elementId":10,"contentBlocks":[{"contentBlockId":1,
              "processedText":"<a href='https://example.itslearning.com/file/11?document=one&amp;Signature=fixture-rendered'>Read</a><a href='/help?language=en'>Help</a>",
              "rawText":"<img src=/file/12&#63;document=two&#38;%74oken=fixture-raw><a href='/file/13&quest;sig=fixture-named'>Read</a>"}]}
            """#
        let client = ItslearningClient(transport: RecordingTransport(routes: ["pages/{id}/v1": body]))
        let result = try await collection.read(client)
        let liveBlock = try #require(result.items.first?.contentBlocks?.first)
        #expect(liveBlock.processedText?.contains("fixture-rendered") == true)
        #expect(liveBlock.rawText?.contains("fixture-raw") == true)

        let snapshotURL = await store.fileURL(for: collection.key)
        _ = try #require(await store.commit(result, to: collection, at: Date()))
        let disk = try String(contentsOf: snapshotURL, encoding: .utf8)
        #expect(!disk.contains("fixture-rendered"))
        #expect(!disk.contains("fixture-raw"))
        #expect(!disk.contains("fixture-named"))

        let legacy = #"""
            {"schemaVersion":1,"accountKey":"1-1001","collectionKey":"page-10","records":[\#(body)],"lastSuccess":0,"coverage":"complete"}
            """#
        try Data(legacy.utf8).write(to: snapshotURL)
        let cached = try #require(await store.saved(collection)?.records.first?.contentBlocks?.first)
        #expect(cached.processedText?.contains("fixture-rendered") == false)
        #expect(cached.rawText?.contains("fixture-raw") == false)
        #expect(cached.processedText?.contains("document=one") == true)
        #expect(cached.processedText?.contains("/help?language=en") == true)
        let rewritten = try String(contentsOf: snapshotURL, encoding: .utf8)
        #expect(!rewritten.contains("fixture-rendered"))
        #expect(!rewritten.contains("fixture-raw"))
        #expect(!rewritten.contains("fixture-named"))
    }

    /// A read that cannot be written still shows, keeps the previous file, and says it is not saved.
    @Test func failedWriteStillReturnsTheReadUnsaved() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection<Course>.courses
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        _ = try #require(await store.commit(PagedResult(items: [], isComplete: true), to: collection, at: then))
        let file = await store.fileURL(for: collection.key)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)

        let read = try await Self.read(collection)
        let committed = try #require(await store.commit(read, to: collection, at: Date()))
        #expect(committed.records == read.items)
        #expect(!committed.isSaved)
        #expect(await store.saved(collection) == nil)
    }

    /// A login page sent as 200 is a signed-out session, never records.
    @Test func loginPageSentAsSuccessIsSignedOut() async throws {
        let login = ReadResponse(status: 200, contentType: "text/html", body: Data("<html><form></form></html>".utf8))
        let client = ItslearningClient(transport: RecordingTransport(fallback: nil) { _ in login })
        await #expect(throws: APIError.signedOut) { try await Self.read(SnapshotCollection<StudyTask>.tasks, from: client) }
        await #expect(throws: APIError.signedOut) { try await Self.read(SnapshotCollection.plans(courseId: 11), from: client) }
    }

    @Test func partialReadCannotDisplaceACompleteCopy() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection<StudyTask>.tasks
        let complete = try await Self.read(collection)
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        _ = try #require(await store.commit(complete, to: collection, at: then))

        let client = ItslearningClient(transport: RecordingTransport(routes: ["tasks/v1": Self.partialPage]))
        let partial = try await Self.read(collection, from: client)
        try #require(!partial.isComplete)

        #expect(await store.commit(partial, to: collection, at: Date()) == nil)
        let saved = try #require(await store.saved(collection))
        #expect(saved.records == complete.items)
        #expect(saved.coverage == .complete)
        #expect(saved.lastSuccess == then)
    }

    @Test func partialReadReplacesAnIncompleteCopy() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection<StudyTask>.tasks
        let partial = PagedResult<StudyTask>(items: [], isComplete: false)
        _ = try #require(await store.commit(partial, to: collection, at: Date(timeIntervalSinceReferenceDate: 1_000)))

        let now = Date()
        let committed = try #require(await store.commit(partial, to: collection, at: now))
        #expect(committed.isIncomplete)
        #expect(await store.saved(collection)?.lastSuccess == now)
        #expect(await store.saved(collection)?.isIncomplete == true)
    }

    @Test func legacyConversationCheckpointRestoresAsIncomplete() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.conversations()
        let threads = try await Self.read(collection).items
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        try await store.save(threads, collection: collection.key, coverage: .recentWindow, checkpoint: "30", at: then)

        let saved = try #require(await store.saved(collection))
        #expect(saved.isIncomplete)
        #expect(saved.checkpoint == "30")

        let page = SnapshotCollection.conversations(before: 30)
        #expect(page.key == collection.key)
        #expect(page.readKey != collection.readKey)
        let next = PagedResult(items: threads, isComplete: false)
        _ = try #require(await store.commit(next, to: page, at: Date(), checkpoint: "20"))
        #expect(await store.saved(collection)?.checkpoint == "20")
    }

    /// The fixture's course 13 has no files. Empty is an answer: saved, complete and not due.
    @Test func emptyReadIsAnAnswer() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.folder(courseId: 13, folderId: nil)
        let result = try await Self.read(collection)
        try #require(result.items.isEmpty && result.isComplete)

        let committed = try #require(await store.commit(result, to: collection, at: Date()))
        #expect(committed.records.isEmpty)
        #expect(!committed.isIncomplete)
        let saved = try #require(await store.saved(collection))
        #expect(saved.records.isEmpty)
        #expect(saved.coverage == .complete)
        #expect(!saved.isDue())
    }

    @Test func markDueKeepsRecordsReadableWhileRequiringRefresh() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.plans(courseId: 11)
        let result = try await Self.read(collection)
        let now = Date()
        _ = try #require(await store.commit(result, to: collection, at: now))
        #expect(await store.saved(collection)?.isDue(now: now) == false)

        await store.markDue(collection)
        let invalidated = try #require(await store.saved(collection))
        #expect(invalidated.records == result.items)
        #expect(invalidated.lastSuccess == nil)
        #expect(invalidated.isDue(now: now))
    }

    @Test func dueAfterFiveMinutes() {
        let then = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(SnapshotFreshness.isDue(lastSuccess: nil))
        #expect(!SnapshotFreshness.isDue(lastSuccess: then, now: then))
        #expect(!SnapshotFreshness.isDue(lastSuccess: then, now: then + 5 * 60))
        #expect(SnapshotFreshness.isDue(lastSuccess: then, now: then + 5 * 60, includingBoundary: true))
        #expect(SnapshotFreshness.isDue(lastSuccess: then, now: then + 5 * 60 + 0.001))
        let snapshot = CollectionSnapshot<Int>(records: [], coverage: .complete, lastSuccess: then)
        #expect(!snapshot.isDue(now: then + 5 * 60))
        #expect(snapshot.isDue(now: then + 5 * 60 + 0.001))
    }

    /// A store retired by an account switch takes no read that finishes afterwards.
    @Test func retiredStoreTakesNoRead() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection<Course>.courses
        let result = try await Self.read(collection)
        try await store.retire()

        #expect(await store.commit(result, to: collection, at: Date()) == nil)
        #expect(await store.saved(collection) == nil)
    }

    @Test func otherAccountSeesNothing() async throws {
        let root = try makeTemporaryRoot()
        let first = SnapshotStore(rootDirectory: root, accountKey: "1-1001")
        let collection = SnapshotCollection<Course>.courses
        _ = try #require(await first.commit(try await Self.read(collection), to: collection, at: Date()))

        #expect(await SnapshotStore(rootDirectory: root, accountKey: "1-2002").saved(collection) == nil)
    }

    /// Updates are a recent window: an update that left it is kept, one read again is replaced.
    @Test func recentWindowKeepsWhatLeftIt() async throws {
        let store = try Self.store()
        let collection = SnapshotCollection.updates(courseId: 11)
        let read = try await Self.read(collection).items
        try #require(read.map(\.notificationId) == [501, 502])
        var older = read[1]
        older.notificationId = 400
        older.published = read[1].published?.addingTimeInterval(-86_400)
        var stale = read[0]
        stale.text = "Before the edit"
        _ = try #require(await store.commit(PagedResult(items: [stale, older], isComplete: true), to: collection, at: Date()))

        let committed = try #require(await store.commit(PagedResult(items: read, isComplete: true), to: collection, at: Date()))
        #expect(committed.records.map(\.notificationId) == [501, 502, 400])
        #expect(committed.records[0].text == read[0].text)
        #expect(committed.coverage == .recentWindow)
        #expect(await store.saved(collection)?.records.map(\.notificationId) == [501, 502, 400])
    }

    /// Plans saved before the format had a version show, but are due for a read.
    @Test func olderRecordFormatIsDue() async throws {
        let store = try Self.store()
        let plans = try await Self.read(SnapshotCollection.plans(courseId: 11)).items
        try await store.save(plans, collection: "plans-11", coverage: .complete, checkpoint: nil, at: Date())

        let saved = try #require(await store.saved(.plans(courseId: 11)))
        #expect(saved.records == plans)
        #expect(saved.lastSuccess == nil)
        #expect(saved.isDue())
    }
}
