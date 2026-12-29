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

    // Row frames are in the scroll view's space: y 0 is the content margin's edge, just below the header fade.

    @Test func aMessageCutByTheHeaderIsHiddenAsAWhole() {
        let frame = CGRect(x: 0, y: -8, width: 200, height: 50)
        #expect(NewMessagesTranscript.rowOpacity(frame: frame, visibleHeight: 300) == 0)
    }

    @Test func aMessageEnteringBelowTheHeaderFadesAsAWhole() {
        let frame = CGRect(x: 0, y: -4, width: 200, height: 50)
        #expect(NewMessagesTranscript.rowOpacity(frame: frame, visibleHeight: 300) == 0.5)
    }

    @Test func aTimeStampClearOfTheHeaderIsNotFaded() {
        // The Yesterday stamp of the half-width Messages snapshot: 19.5 pt below the margin edge, so well clear of
        // the 16 pt header fade, yet it used to be drawn at 43% because the margin was counted twice.
        let stamp = CGRect(x: 20, y: 19.466, width: 624, height: 39)
        #expect(NewMessagesTranscript.rowOpacity(frame: stamp, visibleHeight: 752, bottomClearance: 60) == 1)
        let atTheEdge = CGRect(x: 20, y: 0, width: 624, height: 39)
        #expect(NewMessagesTranscript.rowOpacity(frame: atTheEdge, visibleHeight: 752, bottomClearance: 60) == 1)
    }

    @Test func messagesTallerThanTheRoomAboveTheComposerStayVisible() {
        let room: CGFloat = 300 - 62
        let tall = CGRect(x: 0, y: -8, width: 200, height: room + 1)
        #expect(NewMessagesTranscript.rowOpacity(frame: tall, visibleHeight: 300, bottomClearance: 62) == 1)
    }

    /// One that fits the room goes as a whole, but only when no more than a short row's height of it is left.
    @Test func aLongMessageStaysWhileMostOfItIsInView() {
        func opacity(left: CGFloat) -> Double {
            NewMessagesTranscript.rowOpacity(frame: CGRect(x: 0, y: left - 200, width: 200, height: 200), visibleHeight: 300, bottomClearance: 62)
        }
        let short = NewMessagesTranscript.wholeRowFadeHeight
        #expect(opacity(left: 192) == 1)
        #expect(opacity(left: short) == 1)
        #expect(opacity(left: short - 4) == 0.5)
        #expect(opacity(left: short - 8) == 0)
    }

    @Test func aTranscriptThatFitsBelowTheHeaderHasNothingToFade() {
        let insets: CGFloat = 24
        #expect(!NewMessagesTranscript.overflows(contentHeight: 120, viewportHeight: 650, insetsHeight: insets))
        #expect(!NewMessagesTranscript.overflows(contentHeight: 626, viewportHeight: 650, insetsHeight: insets))
        #expect(NewMessagesTranscript.overflows(contentHeight: 627, viewportHeight: 650, insetsHeight: insets))
        // Not measured yet.
        #expect(!NewMessagesTranscript.overflows(contentHeight: 0, viewportHeight: 0, insetsHeight: insets))
    }

    @Test(arguments: [238.0, 218.0])
    func aTallFinalMessageStaysVisibleAboveTheComposerAtTheBottom(height: CGFloat) {
        let visibleHeight: CGFloat = 300
        let bottomClearance: CGFloat = 62
        let frame = CGRect(x: 0, y: visibleHeight - bottomClearance - height, width: 200, height: height)
        #expect(NewMessagesTranscript.rowOpacity(
            frame: frame, visibleHeight: visibleHeight, bottomClearance: bottomClearance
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

    @Test func theNewLineTakesTheTimeStampThatWouldStandUnderIt() {
        let result = items([
            Fixture.message(1, by: 2, text: "Read", at: "2026-12-03T09:00:00Z"),
            Fixture.message(2, by: 2, text: "Unread", at: "2026-12-04T09:00:00Z"),
        ], firstUnread: 2)
        let marks = result.map { item -> String in
            switch item {
            case .stamp(let date): "stamp \(date.ISO8601Format())"
            case .newDivider(let date): "new \(date?.ISO8601Format() ?? "-")"
            case .notice: "notice"
            case .message(let entry): "m\(entry.placement.id)"
            }
        }
        #expect(marks == ["stamp 2026-12-03T09:00:00Z", "m1", "new 2026-12-04T09:00:00Z", "m2"])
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

    /// The newest messages are built at once. One on the page never changes sides, whatever is loaded.
    @Test func theRowsBuiltAtOnceNeverLoseAMessageOnThePage() {
        let limit = Int64(NewMessagesTranscript.builtAtOnce)
        func from(_ current: Int64?, _ shown: ClosedRange<Int64>, before: ClosedRange<Int64>?) -> Int64? {
            NewMessagesTranscript.builtFrom(current, shown: Array(shown), before: before.map(Array.init) ?? [])
        }
        // Short, and growing to the limit: all.
        #expect(from(nil, 1_001...1_030, before: nil) == nil)
        #expect(from(nil, 1_001...1_000 + limit, before: 1_031...1_000 + limit) == nil)
        // Past it: what was on the page, or the newest ones when that was next to nothing.
        #expect(from(nil, 1_001...1_510, before: 1_510...1_510) == 1_511 - limit)
        #expect(from(nil, 971...1_000 + limit, before: 1_001...1_000 + limit) == 1_001)
        #expect(from(nil, 1_000...1_000 + limit, before: 1_000...999 + limit) == 1_000)
        #expect(from(nil, 971...970 + limit + 15, before: 1_001...970 + limit + 15) == 1_001)
        // Settled: earlier and newer pages change nothing.
        #expect(from(1_001, 941...1_000 + limit, before: 971...1_000 + limit) == 1_001)
        #expect(from(1_001, 971...1_300, before: 971...1_000 + limit) == 1_001)
        // A gap leaves only newer messages.
        #expect(from(1_001, 2_001...2_030, before: 971...1_300) == nil)
    }
}
