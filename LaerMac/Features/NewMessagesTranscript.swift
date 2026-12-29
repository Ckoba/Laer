import Foundation
import LaerCore

/// How a conversation's messages are laid out on the redesigned Messages page: runs of bubbles, the
/// time stamps between them and the line where the new messages start.
enum NewMessagesTranscript {
    static let headerFadeHeight: CGFloat = 16
    static let rowFadeDistance: CGFloat = 8
    /// The most of a row that may go while it is still in view: a time stamp or a message of two lines.
    static let wholeRowFadeHeight: CGFloat = 64

    /// Whether the messages are taller than the room under the header, so some can pass beneath it. When they all
    /// fit, nothing can pass under the header and the rows stay opaque: a short transcript is pushed down to the
    /// bottom, but the frames the rows report ignore that shift and would fade rows that sit well clear of the header.
    static func overflows(contentHeight: CGFloat, viewportHeight: CGFloat, insetsHeight: CGFloat) -> Bool {
        viewportHeight > 0 && contentHeight > viewportHeight - insetsHeight
    }

    /// Fade whole rows only if they fit between the header fade and the floating composer.
    /// Taller rows stay opaque while the reader scrolls through them.
    /// A row of many lines goes only when its last `wholeRowFadeHeight` is left. By its top alone, a long message was
    /// gone with most of it still in view, and the conversation seemed to start after an empty space.
    ///
    /// `frame` and `visibleHeight` are in the scroll view's own space, which starts below the content margin
    /// (`headerFadeHeight + rowFadeDistance`), not at the view's top edge. A row at `minY == 0` is therefore already
    /// clear of the header fade and fully opaque; it ramps to nothing over `rowFadeDistance` as its top crosses
    /// that line, which is where the header fade ends. The margin is already out of `visibleHeight` too.
    static func rowOpacity(frame: CGRect, visibleHeight: CGFloat, bottomClearance: CGFloat = 0) -> Double {
        guard frame.height <= visibleHeight - bottomClearance else { return 1 }
        let top = max(frame.minY, frame.maxY - wholeRowFadeHeight)
        return Double(min(1, max(0, (top + rowFadeDistance) / rowFadeDistance)))
    }

    /// Where a bubble sits in its run; its corners tighten where it meets a neighbour.
    enum Position: Equatable { case only, first, middle, last }

    struct Entry: Identifiable {
        let placement: MessagePlacement
        let position: Position
        /// The sender's full name above a received run in a group.
        let senderLabel: String?
        /// The sender's picture beside the last bubble of a received run in a group.
        let showsAvatar: Bool
        let inGroup: Bool

        var id: Int64 { placement.id }
    }

    enum Item: Identifiable {
        case stamp(Date)
        /// Before the first unread message, with the time stamp that would stand under it.
        case newDivider(Date?)
        case notice(InstantMessage)
        case message(Entry)

        /// The message it shows; nil for a stamp and the New line.
        var messageID: Int64? {
            switch self {
            case .stamp, .newDivider: nil
            case .notice(let message): message.id
            case .message(let entry): entry.id
            }
        }

        var id: String {
            switch self {
            case .stamp(let date): "stamp-\(date.timeIntervalSinceReferenceDate)"
            case .newDivider: "new"
            case .notice(let message): NewMessagesTranscript.rowID(of: message)
            case .message(let entry): NewMessagesTranscript.rowID(of: entry.placement.message)
            }
        }
    }

    /// The identity of the row that shows `message`.
    static func rowID(of message: InstantMessage) -> String {
        message.isSystemMessage == true ? "notice-\(message.id)" : "message-\(message.id)"
    }

    /// How many of the newest messages have their rows built at once. Those scroll smoothest, and most conversations
    /// are no longer than this. Coming back from far up builds them all in one go, so not many more.
    static let builtAtOnce = 60

    /// The first message whose row is built at once with all after it; the rows before it are built near the screen
    /// only. Nil for all of them. `current` is what it was, with the messages in `before` on the page.
    ///
    /// A message on the page stays on its side, or loading earlier ones would build it anew under the reader. A
    /// conversation opens with one page and does not say how long it is, so this is settled when it outgrows the limit:
    /// at the oldest message on the page then, which is the one being read when earlier ones load.
    static func builtFrom(_ current: Int64?, shown: [Int64], before: [Int64]) -> Int64? {
        guard shown.count > builtAtOnce, let oldest = shown.first else { return nil }
        if let current, current >= oldest { return current }
        if before.count >= builtAtOnce / 2, let first = before.first, first >= oldest { return first }
        return shown[shown.count - builtAtOnce]
    }

    /// The first of `items` that is built at once: the row of `message`, with the stamp and the New line above it.
    static func firstBuilt(_ items: [Item], from message: Int64?) -> Int {
        guard let message, var index = items.firstIndex(where: { ($0.messageID ?? .min) >= message }) else { return 0 }
        while index > 0, items[index - 1].messageID == nil { index -= 1 }
        return index
    }

    /// A pause this long between messages of one person starts a new run.
    static let runGap: TimeInterval = 15 * 60
    /// A pause this long, or a new day, puts a time stamp between messages.
    static let stampGap: TimeInterval = 60 * 60

    /// The first message from someone else after the one the person had read.
    static func firstUnread(in placements: [MessagePlacement], after lastRead: Int64?) -> Int64? {
        guard let lastRead else { return nil }
        return placements.first { !$0.isMine && $0.message.isSystemMessage != true && $0.id > lastRead }?.id
    }

    static func items(
        _ placements: [MessagePlacement], isGroup: Bool, firstUnread: Int64?, calendar: Calendar
    ) -> [Item] {
        var result: [Item] = []
        var previous: MessagePlacement?
        for (index, placement) in placements.enumerated() {
            let message = placement.message
            let next = placements.indices.contains(index + 1) ? placements[index + 1] : nil
            var breaks = false
            let stamp = message.created.flatMap { startsStamp($0, after: previous?.message.created, calendar: calendar) ? $0 : nil }
            if placement.id == firstUnread {
                result.append(.newDivider(stamp))
                breaks = true
            } else if let stamp {
                result.append(.stamp(stamp))
                breaks = true
            }
            if message.isSystemMessage == true {
                result.append(.notice(message))
                previous = placement
                continue
            }
            let starts = breaks || !continues(placement, previous)
            let ends = next.map { next in
                next.id == firstUnread || !continues(next, placement)
                    || next.message.created.map { startsStamp($0, after: message.created, calendar: calendar) } == true
            } ?? true
            let position: Position = starts && ends ? .only : starts ? .first : ends ? .last : .middle
            let showsName = isGroup && !placement.isMine && starts
            result.append(.message(Entry(
                placement: placement, position: position,
                senderLabel: showsName ? message.createdByName?.nonEmpty : nil,
                showsAvatar: isGroup && !placement.isMine && ends, inGroup: isGroup
            )))
            previous = placement
        }
        return result
    }

    private static func startsStamp(_ date: Date, after previous: Date?, calendar: Calendar) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous) || date.timeIntervalSince(previous) >= stampGap
    }

    /// True when `placement` goes on in the run that `previous` is in.
    private static func continues(_ placement: MessagePlacement, _ previous: MessagePlacement?) -> Bool {
        guard let previous, previous.message.isSystemMessage != true, placement.message.isSystemMessage != true,
              previous.isMine == placement.isMine, sender(previous.message) == sender(placement.message) else { return false }
        guard let a = previous.message.created, let b = placement.message.created else { return true }
        return b.timeIntervalSince(a) <= runGap
    }

    private static func sender(_ message: InstantMessage) -> String {
        if let id = message.createdBy { return "id:\(id)" }
        return "name:\(message.createdByName ?? "")"
    }
}
