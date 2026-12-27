import Foundation
import LaerCore
import Testing
@testable import Laer

/// Hand-written threads and messages with made-up names, in the shape the site returns.
@MainActor
enum MessageFixture {
    static let me = 1
    static let british = Locale(identifier: "en_GB")

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func people(_ names: [String]) -> String {
        let all = ["Alex Rowe"] + names
        return all.enumerated().map { index, name in
            #"{"PersonId": \#(index + 1), "FullName": "\#(name)"}"#
        }.joined(separator: ",")
    }

    static func message(
        _ id: Int, by sender: Int? = nil, name: String? = nil, text: String? = nil, at time: String = "2026-12-03T09:00:00Z",
        attachment: String? = nil, link: String? = nil, system: Bool = false, deleted: Bool = false
    ) -> InstantMessage {
        var fields = [#""MessageId": \#(id)"#, #""Created": "\#(time)""#]
        if let sender { fields.append(#""CreatedBy": \#(sender)"#) }
        if let name { fields.append(#""CreatedByName": "\#(name)""#) }
        if let text { fields.append(#""Text": "\#(text)""#) }
        if let attachment { fields.append(#""AttachmentName": "\#(attachment)""#) }
        if let link { fields.append(#""LinkTitle": "\#(link)", "Link": "https://example.itslearning.com/l""#) }
        if system { fields.append(#""IsSystemMessage": true"#) }
        if deleted { fields.append(#""IsDeleted": true"#) }
        return try! decoder.decode(InstantMessage.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
    }

    /// Parsing a message's text is asynchronous; the specs wait until a preview can read it.
    /// Returns the texts as a search reads them.
    @discardableResult
    static func warm(_ threads: [MessageThread]) async -> [String: String] {
        for thread in threads {
            for message in [thread.lastMessage].compactMap({ $0 }) + (thread.recentMessages?.items ?? []) {
                guard let html = message.text else { continue }
                _ = await RichTextCache.loadBlocks(html, key: RichTextCache.key(for: html))
            }
        }
        for _ in 0..<5 { await Task.yield() }
        let texts = NewMessagesSearchTexts()
        await texts.read(threads)
        return texts.plain
    }

    static func thread(
        _ id: Int = 1, name: String? = nil, with others: [String], last: InstantMessage? = nil, lastRead: Int64? = nil,
        recent: [InstantMessage] = []
    ) -> MessageThread {
        var fields = [#""InstantMessageThreadId": \#(id)"#, #""Participants": [\#(people(others))]"#]
        if let name { fields.append(#""Name": "\#(name)""#) }
        if let lastRead { fields.append(#""LastReadInstantMessageId": \#(lastRead)"#) }
        var thread = try! decoder.decode(MessageThread.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
        thread.lastMessage = last
        if !recent.isEmpty { thread.recentMessages = MessageBatch(items: recent) }
        return thread
    }
}

@MainActor
struct NewMessagesTextTests {
    private typealias Fixture = MessageFixture
    private let me = MessageFixture.me
    private let locale = MessageFixture.british

    @Test(arguments: [("Week 3.1", "Week 3.1"), ("Report v1.2", "Report v1.2"), ("A/B notes.pdf", "A/B notes"), ("Outline.pdf", "Outline")])
    func anAttachmentLosesOnlyItsFileExtension(name: String, shown: String) {
        #expect(NewMessagesText.attachmentTitle(name) == shown)
    }

    @Test func aNamedGroupIsTitledByItsName() {
        let thread = Fixture.thread(name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
        #expect(NewMessagesText.title(thread, me: me, locale: locale) == "Seminar group 3")
    }

    @Test func anUnnamedGroupIsTitledByItsPeoplesFirstNames() {
        let thread = Fixture.thread(with: ["Ida Berg", "Jonas Lind", "Tove Bakke"])
        #expect(NewMessagesText.title(thread, me: me, locale: locale) == "Ida, Jonas and Tove")
    }

    @Test func firstNamesThatCollideGainTheLastNameInitial() {
        let thread = Fixture.thread(with: ["Ida Berg", "Ida Koch", "Tove Bakke"])
        #expect(NewMessagesText.title(thread, me: me, locale: locale) == "Ida B, Ida K and Tove")
    }

    @Test func aConversationBetweenTwoPeopleIsTitledByTheOtherPersonsFullName() {
        let thread = Fixture.thread(with: ["Lars Vinter"])
        #expect(NewMessagesText.title(thread, me: me, locale: locale) == "Lars Vinter")
    }

    @Test func aThreadWithNoNameOrPeopleIsJustAConversation() {
        let thread = Fixture.thread(with: [])
        #expect(NewMessagesText.title(thread, me: me, locale: locale) == "Conversation")
    }

    @Test func aSenderInAGroupIsAFirstNameAndTheLastInitial() async {
        let thread = Fixture.thread(name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind", "Sara Ek"],
                                    last: Fixture.message(9, by: 2, name: "Maja Holm", text: "We meet Thursday."))
        await Fixture.warm([thread])
        #expect(NewMessagesText.preview(thread, me: me) == "Maja H: We meet Thursday.")
    }

    @Test func aSenderWhoSharesFirstNameAndInitialIsGivenInFull() async {
        let thread = Fixture.thread(name: "Reading circle", with: ["Maja Holm", "Maja Haug", "Sara Ek"],
                                    last: Fixture.message(9, by: 2, name: "Maja Holm", text: "Hello."))
        await Fixture.warm([thread])
        #expect(NewMessagesText.preview(thread, me: me) == "Maja Holm: Hello.")
    }

    @Test func myOwnMessageStartsWithYou() async {
        let group = Fixture.thread(with: ["Ida Berg", "Jonas Lind"],
                                   last: Fixture.message(9, by: 1, name: "Alex Rowe", text: "On my way."))
        let pair = Fixture.thread(with: ["Lars Vinter"],
                                  last: Fixture.message(9, by: 1, name: "Alex Rowe", text: "Thanks."))
        await Fixture.warm([group, pair])
        #expect(NewMessagesText.preview(group, me: me) == "You: On my way.")
        #expect(NewMessagesText.preview(pair, me: me) == "You: Thanks.")
    }

    @Test func betweenTwoPeopleThePreviewIsOnlyTheText() async {
        let thread = Fixture.thread(with: ["Lars Vinter"], last: Fixture.message(9, by: 2, name: "Lars Vinter", text: "No office hours."))
        await Fixture.warm([thread])
        #expect(NewMessagesText.preview(thread, me: me) == "No office hours.")
    }

    @Test func aFileOnlyMessageShowsTheFileNameWithoutItsExtension() {
        let thread = Fixture.thread(with: ["Nils Aronsen"], last: Fixture.message(9, by: 2, attachment: "notes_week47.docx"))
        #expect(NewMessagesText.preview(thread, me: me) == "notes_week47")
    }

    @Test func aLinkOnlyMessageShowsTheLinkTitle() {
        let thread = Fixture.thread(with: ["Tove Bakke"], last: Fixture.message(9, by: 2, link: "Group room 3"))
        #expect(NewMessagesText.preview(thread, me: me) == "Group room 3")
    }

    @Test func aDeletedMessageHasNoSenderPrefix() {
        let thread = Fixture.thread(with: ["Ida Berg", "Jonas Lind"], last: Fixture.message(9, by: 1, deleted: true))
        #expect(NewMessagesText.preview(thread, me: me) == "Message deleted")
    }

    @Test func aNoticeFromTheSiteHasNoSenderPrefix() async {
        let thread = Fixture.thread(with: ["Ida Berg", "Jonas Lind"],
                                    last: Fixture.message(9, text: "Jonas Lind left the conversation", system: true))
        await Fixture.warm([thread])
        #expect(NewMessagesText.preview(thread, me: me) == "Jonas Lind left the conversation")
    }

    @Test func theCircleIsThePersonTheGroupsInitialsOrAPeopleGlyph() {
        let pair = Fixture.thread(with: ["Lars Vinter"])
        let named = Fixture.thread(name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
        let unnamed = Fixture.thread(with: ["Maja Holm", "Jonas Lind"])
        #expect(NewMessagesText.badge(pair, me: me) == .person(name: "Lars Vinter", imageURL: nil))
        #expect(NewMessagesText.badge(named, me: me, locale: locale) == .group(initials: "SG"))
        #expect(NewMessagesText.badge(unnamed, me: me, locale: locale) == .people)
    }

    @Test func theHeaderSaysHowManyPeopleAnUnnamedGroupHasAndNamesThoseInANamedOne() {
        let pair = Fixture.thread(with: ["Lars Vinter"])
        let unnamed = Fixture.thread(with: ["Maja Holm", "Jonas Lind", "Sara Ek"])
        let small = Fixture.thread(name: "Study group", with: ["Maja Holm", "Jonas Lind"])
        let large = Fixture.thread(name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind", "Sara Ek", "Ida Berg", "Oda Moen"])
        #expect(NewMessagesText.subtitle(pair, me: me, locale: locale) == nil)
        #expect(NewMessagesText.subtitle(unnamed, me: me, locale: locale) == "4 people")
        #expect(NewMessagesText.subtitle(small, me: me, locale: locale) == "Maja Holm and Jonas Lind")
        #expect(NewMessagesText.subtitle(large, me: me, locale: locale) == "Maja Holm, Jonas Lind and 3 others")
    }

    @Test func searchFindsATitleOrAnyEmbeddedMessageAndShowsTheMatchingMessage() async {
        let first = Fixture.message(10, by: 2, name: "Maja Holm", text: "The reading list is in the folder.")
        let second = Fixture.message(11, by: 3, name: "Jonas Lind", text: "Thanks!")
        let threads = [
            Fixture.thread(1, name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"], last: second, recent: [first, second]),
            Fixture.thread(2, with: ["Lars Vinter"], last: Fixture.message(20, by: 2, text: "Office hours moved.")),
        ]
        let texts = await Fixture.warm(threads)
        let byText = NewMessagesText.visible(threads, query: "reading", in: texts, unreadOnly: false, keeping: nil, me: me, locale: locale)
        #expect(byText.map(\.threadId) == [1])
        #expect(NewMessagesText.preview(threads[0], me: me, matching: "reading", in: texts) == "Maja H: The reading list is in the folder.")
        let byTitle = NewMessagesText.visible(threads, query: "  lars ", unreadOnly: false, keeping: nil, me: me, locale: locale)
        #expect(byTitle.map(\.threadId) == [2])
        #expect(NewMessagesText.visible(threads, query: "", unreadOnly: false, keeping: nil, me: me, locale: locale).count == 2)
        #expect(NewMessagesText.visible(threads, query: "zebra", in: texts, unreadOnly: false, keeping: nil, me: me, locale: locale).isEmpty)
    }

    /// A named group shows its writers in the list, so a search for one of them must not say there is nothing.
    @Test func searchFindsThePeopleInAGroupButNotOneself() {
        let left = Fixture.message(10, by: 9, name: "Emil Tang", text: "Same here")
        let threads = [
            Fixture.thread(1, name: "Reading circle", with: ["Maja Holm", "Jonas Lind"], last: left),
            Fixture.thread(2, name: "Lab partners", with: ["Sara Ek", "Ida Berg"], last: Fixture.message(20, by: 1, name: "Alex Rowe", text: "On my way")),
        ]
        func found(_ query: String) -> [Int] {
            NewMessagesText.visible(threads, query: query, unreadOnly: false, keeping: nil, me: me, locale: locale).map(\.threadId)
        }
        #expect(found("jonas") == [1])
        #expect(found("emil") == [1], "the last writer has left the group")
        #expect(found("ida") == [2])
        #expect(found("alex rowe").isEmpty)
    }

    /// More texts than the cache the rows draw from holds. Searching that cache read the dropped ones again on every
    /// pass, without end, and found nothing.
    @Test func aSearchFindsEveryMessageHoweverManyAreLoaded() async {
        let threads = (1...700).map {
            Fixture.thread($0, with: ["Lars Vinter"], last: Fixture.message($0, by: 2, text: "Tide table \($0) settles"))
        }
        let texts = NewMessagesSearchTexts()
        await texts.read(threads)
        let found = NewMessagesText.visible(threads, query: "settles", in: texts.plain, unreadOnly: false, keeping: nil, me: me, locale: locale)
        #expect(found.count == threads.count)
        // What is no longer loaded is not kept.
        await texts.read([threads[0]])
        #expect(texts.plain.count == 1)
    }

    @Test(arguments: ["andre", "soren", "Søren", "aero"]) func searchFindsAnAccentedNameTypedPlain(query: String) async {
        let thread = Fixture.thread(1, with: ["André Lind", "Søren Kær", "Aase Lie"], last: Fixture.message(10, by: 2, text: "See the résumé for Ærø."))
        let texts = await Fixture.warm([thread])
        #expect(NewMessagesText.visible([thread], query: query, in: texts, unreadOnly: false, keeping: nil, me: me, locale: locale).count == 1)
        for word in ["resume", "aero"] {
            #expect(NewMessagesText.preview(thread, me: me, matching: word, in: texts)?.contains("résumé for Ærø") == true)
        }
    }

    @Test func theUnreadFilterKeepsTheConversationYouAreReading() {
        let unread = Fixture.thread(1, with: ["Lars Vinter"], last: Fixture.message(30, by: 2, text: "New"), lastRead: 5)
        let read = Fixture.thread(2, with: ["Ida Berg"], last: Fixture.message(31, by: 2, text: "Old"), lastRead: 31)
        let threads = [unread, read]
        #expect(NewMessagesText.visible(threads, query: "", unreadOnly: true, keeping: nil, me: me).map(\.threadId) == [1])
        #expect(NewMessagesText.visible(threads, query: "", unreadOnly: true, keeping: 2, me: me).map(\.threadId) == [1, 2])
    }

    @Test func theFieldNamesWhoGetsTheMessage() {
        let pair = Fixture.thread(with: ["Lars Vinter"])
        let named = Fixture.thread(name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
        let unnamed = Fixture.thread(with: ["Maja Holm", "Jonas Lind"])
        #expect(NewMessagesText.placeholder(pair, me: me, locale: locale) == "Message Lars Vinter")
        #expect(NewMessagesText.placeholder(named, me: me, locale: locale) == "Message Seminar group 3")
        #expect(NewMessagesText.placeholder(unnamed, me: me, locale: locale) == "Message the group")
        #expect(NewMessagesText.recipients(named, me: me, locale: locale) == "Maja Holm and Jonas Lind")
    }

    @Test func aTranscriptStampKeepsTheTimeAndNamesTodayAndYesterday() {
        let locale = Locale(identifier: "en_US")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try! Date("2026-12-07T09:42:00Z", strategy: .iso8601)
        func stamp(_ iso: String) -> String {
            NewMessagesText.stamp(try! Date(iso, strategy: .iso8601), now: now, calendar: calendar, locale: locale)
        }
        #expect(stamp("2026-12-07T07:01:00Z") == "Today \(time("7:01 AM"))")
        #expect(stamp("2026-12-06T16:02:00Z") == "Yesterday \(time("4:02 PM"))")
        #expect(stamp("2026-12-03T10:00:00Z").hasPrefix("Thursday "))
        #expect(stamp("2026-11-20T10:00:00Z").hasPrefix("Nov 20"))
        #expect(stamp("2025-11-20T10:00:00Z").contains("2025"))
        // The conversation list uses the same locale and calendar: the time alone today, else the day alone.
        func listStamp(_ iso: String) -> String {
            NewMessagesText.listStamp(try! Date(iso, strategy: .iso8601), now: now, calendar: calendar, locale: locale)
        }
        #expect(listStamp("2026-12-07T07:01:00Z") == time("7:01 AM"))
        #expect(listStamp("2026-12-06T16:02:00Z") == "Yesterday")
        #expect(listStamp("2026-11-20T10:00:00Z") == "Nov 20")
    }

    @Test func todayAndYesterdayFollowTheLocaleNotEnglish() {
        let locale = Locale(identifier: "da_DK")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try! Date("2026-12-07T09:42:00Z", strategy: .iso8601)
        let yesterday = try! Date("2026-12-06T16:02:00Z", strategy: .iso8601)
        let today = try! Date("2026-12-07T07:01:00Z", strategy: .iso8601)
        #expect(NewMessagesText.listStamp(yesterday, now: now, calendar: calendar, locale: locale).lowercased() == "i går")
        #expect(NewMessagesText.stamp(yesterday, now: now, calendar: calendar, locale: locale).lowercased().hasPrefix("i går "))
        #expect(NewMessagesText.stamp(today, now: now, calendar: calendar, locale: locale).lowercased().hasPrefix("i dag "))
        // The clock matches Home's and Calendar's, which keep the hour's leading zero.
        #expect(NewMessagesText.listStamp(today, now: now, calendar: calendar, locale: locale)
            == today.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).hour().minute()))
        // An older day still takes its weekday in the locale's language.
        let thursday = try! Date("2026-12-03T10:00:00Z", strategy: .iso8601)
        #expect(NewMessagesText.listStamp(thursday, now: now, calendar: calendar, locale: locale).lowercased() == "torsdag")
    }

    /// The system's time format uses a narrow no-break space before AM and PM.
    private func time(_ text: String) -> String { text.replacingOccurrences(of: " ", with: "\u{202F}") }
}
