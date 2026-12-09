import Foundation
import LaerCore
import LaerFixtures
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

    @Test func aFailedFirstLoadKeepsTheEmbeddedMessages() async throws {
        try await withTestModel(transport: messagesTransport(failAll: true)) { model in
            let loader = NewMessagesTranscriptLoader()
            let embedded = MessageFixture.message(5, by: 2, name: "Maja Holm", text: "Message 5")
            loader.show(MessageFixture.thread(7, with: ["Maja Holm"], last: embedded), me: MessageFixture.me)
            await loader.loadLatest(using: model, threadId: 7)
            #expect(loader.placements.map(\.id) == [5])
            if case .failed = loader.state.phase {} else { Issue.record("Expected a failed state") }
        }
    }
}
