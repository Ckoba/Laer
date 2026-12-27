import Foundation
import LaerCore

/// The plain text of the loaded messages, for a search to look through. Read once per message and kept while its
/// conversation is loaded: the cache the rows draw from drops texts when there are many, and a search asks for all.
@MainActor
@Observable
final class NewMessagesSearchTexts {
    /// By the message's HTML.
    private(set) var plain: [String: String] = [:]

    func read(_ threads: [MessageThread]) async {
        let wanted = Set(threads.flatMap(NewMessagesText.messages(of:)).compactMap(\.text))
        let missing = wanted.subtracting(plain.keys)
        let read = missing.isEmpty ? [:] : await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: missing.map { ($0, ParsedRichText(html: $0).preview) })
        }.value
        guard !Task.isCancelled, !missing.isEmpty || plain.count > wanted.count else { return }
        plain = plain.filter { wanted.contains($0.key) }.merging(read) { _, new in new }
    }
}

/// What the redesigned Messages page says about a conversation: its title, its circle, who wrote the
/// last message and which conversations a search or the unread filter keeps. Rules are in
/// `docs/ui-redesign.md`, "Messages".
@MainActor
enum NewMessagesText {
    /// The circle beside a conversation is the conversation itself.
    enum Badge: Equatable {
        case person(name: String, imageURL: String?)
        case group(initials: String)
        /// An unnamed group.
        case people
    }

    static func isGroup(_ thread: MessageThread) -> Bool { (thread.participants?.count ?? 0) > 2 }

    private static func others(_ thread: MessageThread, me: Int?) -> [ParityPerson] {
        (thread.participants ?? []).filter { person in
            guard let me else { return true }
            return person.personId != me
        }
    }

    private static func name(of person: ParityPerson) -> String? {
        person.fullName.flatMap { $0.isBlank ? nil : $0 }
    }

    // MARK: Names

    /// A group is titled by its name; an unnamed group by its people's first names; a conversation
    /// between two people by the other person.
    static func title(_ thread: MessageThread, me: Int?, locale: Locale = .current) -> String {
        if let name = thread.name, !name.isBlank { return name }
        let people = others(thread, me: me)
        if isGroup(thread) {
            let names = people.compactMap { firstName(of: $0, among: thread.participants ?? []) }
            if !names.isEmpty { return names.formatted(.list(type: .and).locale(locale)) }
        } else if let name = people.compactMap(name(of:)).first {
            return name
        }
        return String(localized: "Conversation")
    }

    /// "Maja H": the first name and the last name's initial. Two people who would share it give their
    /// full names instead.
    static func shortName(of person: ParityPerson, among people: [ParityPerson]) -> String? {
        guard let full = name(of: person) else { return nil }
        let short = short(full)
        let clash = people.contains { other in
            other != person && name(of: other).map(Self.short) == short
        }
        return clash ? full : short
    }

    private static func short(_ full: String) -> String {
        let words = full.split(whereSeparator: \.isWhitespace)
        guard words.count > 1, let initial = words.last?.first else { return words.first.map(String.init) ?? full }
        return "\(words[0]) \(initial)"
    }

    /// The first name, widened to "Ida B" when two people in the thread share it.
    private static func firstName(of person: ParityPerson, among people: [ParityPerson]) -> String? {
        guard let full = name(of: person), let first = full.split(whereSeparator: \.isWhitespace).first else { return nil }
        let clash = people.contains { other in
            other != person && name(of: other)?.split(whereSeparator: \.isWhitespace).first == first
        }
        return clash ? (shortName(of: person, among: people) ?? full) : String(first)
    }

    // MARK: Circle and header

    static func badge(_ thread: MessageThread, me: Int?, locale: Locale = .current) -> Badge {
        if !isGroup(thread), let person = others(thread, me: me).first ?? thread.participants?.first {
            return .person(name: name(of: person) ?? title(thread, me: me, locale: locale), imageURL: person.imageURLString)
        }
        if let name = thread.name, !name.isBlank {
            return .group(initials: NewHomeNames.initials(name, locale: locale))
        }
        return .people
    }

    /// Under the title: how many people an unnamed group has; who is in a named group.
    static func subtitle(_ thread: MessageThread, me: Int?, locale: Locale = .current) -> String? {
        guard isGroup(thread) else { return nil }
        let names = others(thread, me: me).compactMap(name(of:))
        if thread.name?.isBlank != false {
            return String(localized: "\(thread.participants?.count ?? names.count) people")
        }
        guard !names.isEmpty else { return nil }
        let shown = names.count > 3 ? Array(names.prefix(2)) + [String(localized: "\(names.count - 2) others")] : names
        return shown.formatted(.list(type: .and).locale(locale))
    }

    // MARK: Preview

    /// Who wrote the last message, then what it says. Nothing before the text between two people.
    static func preview(_ thread: MessageThread, me: Int?) -> String? {
        guard let message = thread.lastMessage else { return nil }
        return preview(of: message, in: thread, me: me)
    }

    /// The newest message that mentions `query`, written the same way.
    static func preview(_ thread: MessageThread, me: Int?, matching query: String, in texts: [String: String]) -> String? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return preview(thread, me: me) }
        let folded = TextFold.fold(query)
        return messages(of: thread).reversed()
            .first { TextFold.fold(searchText(of: $0, in: texts)).contains(folded) }
            .flatMap { preview(of: $0, in: thread, me: me) }
    }

    private static func preview(of message: InstantMessage, in thread: MessageThread, me: Int?) -> String? {
        let body = body(of: message)
        guard !body.isEmpty else { return nil }
        if message.isSystemMessage == true || message.isDeleted == true { return body }
        if let me, message.createdBy == me { return String(localized: "You: \(body)") }
        guard isGroup(thread) else { return body }
        let people = thread.participants ?? []
        let sender = people.first { $0.personId != nil && $0.personId == message.createdBy }
        let label = sender.flatMap { shortName(of: $0, among: people) }
            ?? message.createdByName.flatMap { $0.isBlank ? nil : short($0) }
        return label.map { "\($0): \(body)" } ?? body
    }

    /// The message's own words, else its file or link.
    private static func body(of message: InstantMessage) -> String {
        if message.isDeleted == true { return String(localized: "Message deleted") }
        return text(RichTextCache.preview(message.text ?? ""), or: message)
    }

    private static func text(_ text: String, or message: InstantMessage) -> String {
        if !text.isEmpty { return text }
        if let file = message.attachmentName, !file.isBlank { return attachmentTitle(file) }
        if let link = message.linkTitle, !link.isBlank { return link }
        return message.link ?? ""
    }

    /// A file's name without its extension: the icon says the kind.
    static func attachmentTitle(_ name: String) -> String {
        NewMaterialFileRow.displayName(name)
    }

    static func messages(of thread: MessageThread) -> [InstantMessage] {
        var all = thread.recentMessages?.items ?? []
        if let last = thread.lastMessage, !all.contains(where: { $0.messageId == last.messageId }) { all.append(last) }
        return all.sorted { $0.messageId < $1.messageId }
    }

    private static func searchText(of message: InstantMessage, in texts: [String: String]) -> String {
        let body = message.isDeleted == true ? body(of: message) : text(message.text.flatMap { texts[$0] } ?? "", or: message)
        return [body, message.attachmentName, message.linkTitle].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: Search and filter

    /// The conversations a search and the unread filter leave, in the order given. The conversation
    /// being read stays in the unread filter until the person leaves it.
    static func visible(
        _ threads: [MessageThread], query: String, in texts: [String: String] = [:], unreadOnly: Bool, keeping keptID: Int?,
        me: Int?, locale: Locale = .current
    ) -> [MessageThread] {
        let query = TextFold.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return threads.filter { thread in
            if unreadOnly, !thread.hasUnread, thread.threadId != keptID { return false }
            guard !query.isEmpty else { return true }
            if TextFold.fold(title(thread, me: me, locale: locale)).contains(query) { return true }
            // Also the people in a named group, and one who wrote there and has left.
            let people = others(thread, me: me).compactMap(name(of:))
                + messages(of: thread).filter { me == nil || $0.createdBy != me }.compactMap(\.createdByName)
            if Set(people).contains(where: { TextFold.fold($0).contains(query) }) { return true }
            return messages(of: thread).contains { TextFold.fold(searchText(of: $0, in: texts)).contains(query) }
        }
    }

    // MARK: Composer and transcript

    /// The field's placeholder names who gets the message, so no receipt line is needed.
    static func placeholder(_ thread: MessageThread, me: Int?, locale: Locale = .current) -> String {
        if let name = thread.name, !name.isBlank { return String(localized: "Message \(name)") }
        if isGroup(thread) { return String(localized: "Message the group") }
        return String(localized: "Message \(title(thread, me: me, locale: locale))")
    }

    /// Everyone who gets a message sent here, for VoiceOver on the Send button.
    static func recipients(_ thread: MessageThread, me: Int?, locale: Locale = .current) -> String {
        let names = others(thread, me: me).compactMap(name(of:))
        return names.isEmpty ? title(thread, me: me, locale: locale) : names.formatted(.list(type: .and).locale(locale))
    }

    /// A time stamp between messages: the day, then the time. "Today 7:01", "Yesterday 16:02".
    static func stamp(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let (day, time) = dayAndTime(date, now: now, calendar: calendar, locale: locale)
        return "\(day ?? relativeDay(0, calendar: calendar, locale: locale)) \(time)"
    }

    /// "Today" or "Yesterday" in the locale's own language (`offset` 0 or -1), capitalised as a lead word.
    private static func relativeDay(_ offset: Int, calendar: Calendar, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.formattingContext = .beginningOfSentence
        formatter.locale = locale
        formatter.calendar = calendar
        return formatter.localizedString(from: DateComponents(day: offset))
    }

    /// A conversation row's stamp, in the same locale and calendar as `stamp`: the time today, else the day
    /// alone ("Yesterday", the weekday within six days, a short date).
    static func listStamp(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let (day, time) = dayAndTime(date, now: now, calendar: calendar, locale: locale)
        return day ?? time
    }

    /// The day word (nil for today) and the clock time.
    private static func dayAndTime(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> (String?, String) {
        var calendar = calendar
        calendar.locale = locale
        // The same clock as Home, Calendar and Updates: `.shortened` drops the hour's leading zero in some locales.
        let time = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0:
            return (nil, time)
        case 1:
            return (relativeDay(-1, calendar: calendar, locale: locale), time)
        case 2...6:
            return (date.formatted(Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                                    timeZone: calendar.timeZone).weekday(.wide)), time)
        default:
            var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                         timeZone: calendar.timeZone).day().month(.abbreviated)
            if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
            return (date.formatted(style), time)
        }
    }
}
