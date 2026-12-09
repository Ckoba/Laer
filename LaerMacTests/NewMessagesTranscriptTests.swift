import Foundation
import LaerCore
import Testing
@testable import Laer

@MainActor
struct NewMessagesTranscriptTests {
    private typealias Fixture = MessageFixture
    private let me = MessageFixture.me

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func items(
        _ messages: [InstantMessage], isGroup: Bool = false, firstUnread: Int64? = nil
    ) -> [NewMessagesTranscript.Item] {
        NewMessagesTranscript.items(MessagePlacement.place(messages, me: me), isGroup: isGroup,
                                    firstUnread: firstUnread, calendar: calendar)
    }

    private func entries(_ items: [NewMessagesTranscript.Item]) -> [NewMessagesTranscript.Entry] {
        items.compactMap { if case .message(let entry) = $0 { entry } else { nil } }
    }

    @Test func aMessageCutByTheHeaderIsHiddenAsAWhole() {
        let frame = CGRect(x: 0, y: -8, width: 200, height: 50)
        #expect(NewMessagesTranscript.rowOpacity(frame: frame, viewportHeight: 300) == 0)
    }

    @Test func aMessageEnteringBelowTheHeaderFadesAsAWhole() {
        let frame = CGRect(x: 0, y: 20, width: 200, height: 50)
        let opacity = NewMessagesTranscript.rowOpacity(frame: frame, viewportHeight: 300)
        #expect(opacity > 0 && opacity < 1)
    }

    @Test func wholeMessagesAndMessagesTallerThanTheTranscriptStayVisible() {
        let whole = CGRect(x: 0, y: 24, width: 200, height: 50)
        let tall = CGRect(x: 0, y: -8, width: 200, height: 290)
        #expect(NewMessagesTranscript.rowOpacity(frame: whole, viewportHeight: 300) == 1)
        #expect(NewMessagesTranscript.rowOpacity(frame: tall, viewportHeight: 300) == 1)
    }

    @Test func aTranscriptThatFitsBelowTheHeaderHasNothingToFade() {
        let insets: CGFloat = 24
        #expect(!NewMessagesTranscript.overflows(contentHeight: 120, viewportHeight: 650, insetsHeight: insets))
        #expect(!NewMessagesTranscript.overflows(contentHeight: 626, viewportHeight: 650, insetsHeight: insets))
        #expect(NewMessagesTranscript.overflows(contentHeight: 627, viewportHeight: 650, insetsHeight: insets))
        // Not measured yet.
        #expect(!NewMessagesTranscript.overflows(contentHeight: 0, viewportHeight: 0, insetsHeight: insets))
    }

    @Test(arguments: [232.0, 218.0])
    func aTallFinalMessageStaysVisibleAboveTheComposerAtTheBottom(height: CGFloat) {
        let viewportHeight: CGFloat = 300
        let bottomClearance: CGFloat = 62
        let frame = CGRect(x: 0, y: viewportHeight - bottomClearance - height, width: 200, height: height)
        #expect(NewMessagesTranscript.rowOpacity(
            frame: frame, viewportHeight: viewportHeight, bottomClearance: bottomClearance
        ) == 1)
    }

    @Test func aRunOfMessagesFromOnePersonTightensTheCornersWhereBubblesMeet() {
        let run = entries(items([
            Fixture.message(1, by: 2, text: "One", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: 2, text: "Two", at: "2026-12-03T09:02:00Z"),
            Fixture.message(3, by: 2, text: "Three", at: "2026-12-03T09:03:00Z"),
            Fixture.message(4, by: me, text: "Mine", at: "2026-12-03T09:04:00Z"),
        ]))
        #expect(run.map(\.position) == [.first, .middle, .last, .only])
    }

    @Test func aQuietGapOfMoreThanFifteenMinutesStartsANewRun() {
        let run = entries(items([
            Fixture.message(1, by: 2, text: "One", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: 2, text: "Two", at: "2026-12-03T09:16:00Z"),
        ]))
        #expect(run.map(\.position) == [.only, .only])
    }

    @Test func aStampMarksTheFirstMessageAnHourOfSilenceAndANewDay() {
        let result = items([
            Fixture.message(1, by: 2, text: "One", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: me, text: "Two", at: "2026-12-03T09:40:00Z"),
            Fixture.message(3, by: 2, text: "Three", at: "2026-12-03T10:41:00Z"),
            Fixture.message(4, by: 2, text: "Four", at: "2026-12-04T00:05:00Z"),
        ])
        let stamps = result.compactMap { item -> Date? in if case .stamp(let date) = item { date } else { nil } }
        #expect(stamps == [
            try! Date("2026-12-03T09:00:00Z", strategy: .iso8601),
            try! Date("2026-12-03T10:41:00Z", strategy: .iso8601),
            try! Date("2026-12-04T00:05:00Z", strategy: .iso8601),
        ])
    }

    @Test func theNewLineSitsBeforeTheFirstUnreadMessageAndStartsAFreshRun() {
        let result = items([
            Fixture.message(1, by: 2, text: "Read", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: 2, text: "Unread", at: "2026-12-03T09:01:00Z"),
            Fixture.message(3, by: 2, text: "Unread too", at: "2026-12-03T09:02:00Z"),
        ], firstUnread: 2)
        let marks = result.map { item -> String in
            switch item {
            case .stamp: "stamp"
            case .newDivider: "new"
            case .notice: "notice"
            case .message(let entry): "m\(entry.placement.id)"
            }
        }
        #expect(marks == ["stamp", "m1", "new", "m2", "m3"])
        #expect(entries(result).map(\.position) == [.only, .first, .last])
    }

    @Test func theFirstUnreadMessageIsTheFirstOneFromSomeoneElseAfterTheLastRead() {
        let placements = MessagePlacement.place([
            Fixture.message(1, by: 2, text: "Read"),
            Fixture.message(2, by: me, text: "Mine"),
            Fixture.message(3, text: "Someone joined", system: true),
            Fixture.message(4, by: 2, text: "New"),
            Fixture.message(5, by: 2, text: "Newer"),
        ], me: me)
        #expect(NewMessagesTranscript.firstUnread(in: placements, after: 1) == 4)
        #expect(NewMessagesTranscript.firstUnread(in: placements, after: 5) == nil)
        #expect(NewMessagesTranscript.firstUnread(in: placements, after: nil) == nil)
    }

    @Test func inAGroupReceivedRunsNameTheSenderAboveAndShowThePictureOnTheLastBubble() {
        let run = entries(items([
            Fixture.message(1, by: 2, name: "Maja Holm", text: "One", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: 2, name: "Maja Holm", text: "Two", at: "2026-12-03T09:01:00Z"),
            Fixture.message(3, by: me, name: "Alex Rowe", text: "Mine", at: "2026-12-03T09:02:00Z"),
        ], isGroup: true))
        #expect(run.map(\.senderLabel) == ["Maja Holm", nil, nil])
        #expect(run.map(\.showsAvatar) == [false, true, false])
    }

    @Test func betweenTwoPeopleNobodyIsNamedAndThereAreNoPictures() {
        let run = entries(items([
            Fixture.message(1, by: 2, name: "Lars Vinter", text: "One"),
            Fixture.message(2, by: me, text: "Two"),
        ]))
        #expect(run.map(\.senderLabel) == [nil, nil])
        #expect(run.map(\.showsAvatar) == [false, false])
    }

    @Test func aNoticeFromTheSiteIsCentredAndEndsTheRunBeforeIt() {
        let result = items([
            Fixture.message(1, by: 2, text: "One", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, text: "Jonas Lind left the conversation", at: "2026-12-03T09:01:00Z", system: true),
            Fixture.message(3, by: 2, text: "Two", at: "2026-12-03T09:02:00Z"),
        ])
        #expect(entries(result).map(\.position) == [.only, .only])
        #expect(result.contains { if case .notice(let message) = $0 { message.id == 2 } else { false } })
    }
}
