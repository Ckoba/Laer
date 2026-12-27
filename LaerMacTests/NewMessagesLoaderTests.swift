import Foundation
import LaerCore
import LaerFixtures
import os
import Testing
@testable import Laer

private func messagesPage(_ ids: [Int], hasMore: Bool) -> String {
    let items = ids.sorted(by: >).map { id in
        let minute = String(format: "%02d", id)
        return #"{"MessageId": \#(id), "Text": "Message \#(id)", "CreatedBy": 2, "CreatedByName": "Maja Holm", "Created": "2026-12-03T09:\#(minute):00Z"}"#
    }.joined(separator: ",")
    return #"{"HasMore": \#(hasMore), "Messages": \#(FixtureResponses.page(items, count: ids.count))}"#
}

private func messagesTransport(failOlder: Bool = false, failAll: Bool = false) -> RecordingTransport {
    specTransport { request in
        guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
        if failAll { return .json("{}", status: 500) }
        let from = request.query.first { $0.name == "fromId" }?.value
        if from == nil { return .json(messagesPage([3, 4, 5], hasMore: true)) }
        if failOlder { return .json("{}", status: 500) }
        return .json(messagesPage([1, 2], hasMore: false))
    }
}

@Suite(.serialized)
@MainActor
struct NewMessagesLoaderTests {
    @Test func theLatestPageJoinsTheMessagesEmbeddedInTheListing() async throws {
        try await withTestModel(transport: messagesTransport()) { model in
            let loader = NewMessagesTranscriptLoader()
            let embedded = MessageFixture.message(5, by: 2, name: "Maja Holm", text: "Message 5")
            loader.show(MessageFixture.thread(7, with: ["Maja Holm", "Jonas Lind"], last: embedded), me: MessageFixture.me)
            #expect(loader.placements.map(\.id) == [5])
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [3, 4, 5])
            #expect(loader.hasMore)
            #expect(loader.state.lastSuccess != nil)
        }
    }

    @Test func earlierMessagesAreAddedAboveWithoutDuplicates() async throws {
        try await withTestModel(transport: messagesTransport()) { model in
            let loader = NewMessagesTranscriptLoader()
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"]), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            await loader.loadOlder(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [1, 2, 3, 4, 5])
            #expect(!loader.hasMore)
        }
    }

    @Test func aFailedEarlierPageKeepsWhatIsShownAndCanBeRetried() async throws {
        try await withTestModel(transport: messagesTransport(failOlder: true)) { model in
            let loader = NewMessagesTranscriptLoader()
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"]), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            await loader.loadOlder(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [3, 4, 5])
            #expect(loader.olderError != nil)
            #expect(loader.hasMore)
        }
    }

    /// Everything is on screen, so reading the newest page again leaves nothing earlier to ask for.
    @Test func readingTheNewestPageAgainDoesNotOfferEarlierMessagesAlreadyLoaded() async throws {
        try await withTestModel(transport: messagesTransport()) { model in
            let loader = NewMessagesTranscriptLoader()
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"]), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            await loader.loadOlder(using: model, threadId: 7)
            try #require(!loader.hasMore)
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [1, 2, 3, 4, 5])
            #expect(!loader.hasMore)
        }
    }

    /// More messages than one page holds came between two reads: the transcript never skips the ones between, and
    /// Load earlier messages reaches all of them. The list's own copy may be from before them too.
    @Test func messagesBetweenTwoNewestPagesAreNeverSkipped() async throws {
        let newest = OSAllocatedUnfairLock(initialState: 5)
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            let from = request.query.first { $0.name == "fromId" }?.value.flatMap { Int($0) }
            let last = from.map { $0 - 1 } ?? newest.withLock { $0 }
            let first = max(1, last - 2)
            return .json(messagesPage(Array(first...max(first, last)), hasMore: first > 1))
        }
        try await withTestModel(transport: transport) { model in
            let loader = NewMessagesTranscriptLoader()
            let embedded = MessageFixture.message(5, by: 2, name: "Maja Holm", text: "Message 5")
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"], last: embedded), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            try #require(loader.placements.map(\.id) == [3, 4, 5])
            newest.withLock { $0 = 20 }
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [18, 19, 20], "messages 6 to 17 are missing without a word")
            #expect(loader.hasMore)
            for _ in 0..<6 { await loader.loadOlder(using: model, threadId: 7) }
            #expect(loader.placements.map(\.id) == Array(1...20))
            #expect(!loader.hasMore)
        }
    }

    /// Only the newest page is read again after a delete.
    @Test func aDeletedMessageOnAnEarlierPageIsGoneAtOnceAndStaysGone() async throws {
        try await withTestModel(transport: messagesTransport()) { model in
            let loader = NewMessagesTranscriptLoader()
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"]), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            await loader.loadOlder(using: model, threadId: 7)
            var gone = try #require(loader.placements.first?.message)
            gone.isDeleted = true
            loader.changed(gone)
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.placements.filter { $0.message.isDeleted == true }.map(\.id) == [1])
        }
    }

    /// A page asked for before the star and answered after it still carries the message without one.
    @Test func anAnswerFromBeforeAStarDoesNotUndoIt() async throws {
        let transport = GatedTransport(route: "instantmessages/messagethreads/{id}/messages/v3", fallback: messagesTransport())
        try await withTestModel(transport: transport) { model in
            let loader = NewMessagesTranscriptLoader()
            let embedded = MessageFixture.message(5, by: 2, name: "Maja Holm", text: "Message 5")
            let thread = MessageFixture.thread(7, with: ["Maja Holm"], last: embedded)
            loader.show(thread, me: MessageFixture.me)
            transport.arm()
            let read = Task { await loader.loadLatest(using: model, threadId: 7) }
            await transport.gate.waitUntilStarted()
            var starred = embedded
            starred.isStarred = true
            loader.changed(starred)
            transport.gate.resume()
            await read.value
            @MainActor func isStarred() -> Bool? { loader.placements.first { $0.id == 5 }?.message.isStarred }
            #expect(loader.placements.map(\.id) == [3, 4, 5])
            #expect(isStarred() == true)
            // The list's own copy of the message may be from before it too.
            loader.show(thread, me: MessageFixture.me)
            #expect(isStarred() == true)
            // A page asked for afterwards says how it is now, on every device.
            await loader.loadLatest(using: model, threadId: 7)
            #expect(isStarred() != true)
        }
    }

    /// The first of two reads may be the last to end, with the page as it was before.
    @Test func aSlowEarlierReadDoesNotReplaceALaterOne() async throws {
        let isDeleted = OSAllocatedUnfairLock(initialState: true)
        let answers = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            let message = #"{"MessageId": 5, "Text": "Message 5", "CreatedBy": 2, "IsDeleted": \#(isDeleted.withLock { $0 })}"#
            return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(message, count: 1))}"#)
        }
        let transport = GatedTransport(route: "instantmessages/messagethreads/{id}/messages/v3", fallback: answers)
        try await withTestModel(transport: transport) { model in
            let loader = NewMessagesTranscriptLoader()
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"]), me: MessageFixture.me)
            transport.arm()
            let slow = Task { await loader.loadLatest(using: model, threadId: 7) }
            await transport.gate.waitUntilStarted()
            // Were the second read to join the first, waiting for it would never end.
            var hasEnded = false
            let later = Task { await loader.loadLatest(using: model, threadId: 7); hasEnded = true }
            for _ in 0..<100 where !hasEnded { try await Task.sleep(for: .milliseconds(5)) }
            if !hasEnded { transport.gate.resume() }
            await later.value
            try #require(hasEnded && loader.placements.map(\.message.isDeleted) == [true])
            isDeleted.withLock { $0 = false }
            transport.gate.resume()
            await slow.value
            #expect(loader.placements.map(\.message.isDeleted) == [true])
        }
    }

    /// A list already being read when a message goes may not have its conversation yet.
    @Test func theListIsReadAgainAfterASendNotJoined() async throws {
        let sent = OSAllocatedUnfairLock(initialState: false)
        let answers = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            let ids = sent.withLock { $0 } ? [9, 3] : [3]
            let items = ids.map { #"{"InstantMessageThreadId": \#($0), "SortIndex": \#($0 * 10), "LastMessage": {"MessageId": \#($0), "Text": "Hi"}}"# }
            return .json(#"{"Threads": {"EntityArray": [\#(items.joined(separator: ","))]}, "HasMore": false}"#)
        }
        let transport = GatedTransport(route: "instantmessages/messagethreads/v4", fallback: answers)
        try await withTestModel(transport: transport) { model in
            let list = ConversationLoader()
            transport.arm()
            let earlier = Task { await list.refresh(using: model) }
            await transport.gate.waitUntilStarted()
            sent.withLock { $0 = true }
            let after = Task { await list.refresh(using: model, afterSend: true) }
            for _ in 0..<200 where list.records.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(list.records.map(\.threadId) == [9, 3], "it waited for the earlier read")
            transport.gate.resume()
            _ = await (earlier.value, after.value)
            #expect(list.records.map(\.threadId) == [9, 3])
        }
    }

    @Test func aConversationFromAnEarlierPageIsReadOnceOpened() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            let id = request.query.contains { $0.name == "fromSortIndex" } ? 2 : 3
            return .json(#"""
            {"Threads": {"EntityArray": [{"InstantMessageThreadId": \#(id), "SortIndex": \#(id * 10), "LastReadInstantMessageId": 1,
             "LastMessage": {"MessageId": 5, "Text": "See you"}}]}, "HasMore": \#(id == 3)}
            """#)
        }
        try await withTestModel(transport: transport) { model in
            let list = ConversationLoader()
            await list.load(using: model)
            await list.loadMore(using: model)
            try #require(list.records.map(\.hasUnread) == [true, true])
            // One that came after the last read of the conversation has not been seen.
            list.markRead(2, through: 4)
            #expect(list.records.first { $0.threadId == 2 }?.hasUnread == true)
            list.markRead(2, through: 5)
            await list.refresh(using: model)
            #expect(list.records.first { $0.threadId == 2 }?.hasUnread == false)
        }
    }

    @Test func aFailedFirstLoadKeepsTheEmbeddedMessages() async throws {
        try await withTestModel(transport: messagesTransport(failAll: true)) { model in
            let loader = NewMessagesTranscriptLoader()
            let embedded = MessageFixture.message(5, by: 2, name: "Maja Holm", text: "Message 5")
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"], last: embedded), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.newestRead == nil)
            #expect(loader.placements.map(\.id) == [5])
            if case .failed = loader.state.phase {} else { Issue.record("Expected a failed state") }
        }
    }
}
