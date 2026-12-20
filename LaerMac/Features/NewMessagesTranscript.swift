import Foundation
import LaerCore

/// How a conversation's messages are laid out on the redesigned Messages page: runs of bubbles, the
/// time stamps between them and the line where the new messages start.
enum NewMessagesTranscript {
    static let headerFadeHeight: CGFloat = 16
    static let rowFadeDistance: CGFloat = 8

    /// Whether the messages are taller than the room under the header, so some can pass beneath it. When they all
    /// fit, nothing can pass under the header and the rows stay opaque: a short transcript is pushed down to the
    /// bottom, but the frames the rows report ignore that shift and would fade rows that sit well clear of the header.
    static func overflows(contentHeight: CGFloat, viewportHeight: CGFloat, insetsHeight: CGFloat) -> Bool {
        viewportHeight > 0 && contentHeight > viewportHeight - insetsHeight
    }

    /// Fade whole rows only if they fit between the header fade and the floating composer.
    /// Taller rows stay opaque while the reader scrolls through them.
    ///
    /// `frame` and `visibleHeight` are in the scroll view's own space, which starts below the content margin
    /// (`headerFadeHeight + rowFadeDistance`), not at the view's top edge. A row at `minY == 0` is therefore already
    /// clear of the header fade and fully opaque; it ramps to nothing over `rowFadeDistance` as its top crosses
    /// that line, which is where the header fade ends. The margin is already out of `visibleHeight` too.
    static func rowOpacity(frame: CGRect, visibleHeight: CGFloat, bottomClearance: CGFloat = 0) -> Double {
        guard frame.height <= visibleHeight - bottomClearance else { return 1 }
        return Double(min(1, max(0, (frame.minY + rowFadeDistance) / rowFadeDistance)))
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
        case newDivider
        case notice(InstantMessage)
        case message(Entry)

        var id: String {
            switch self {
            case .stamp(let date): "stamp-\(date.timeIntervalSinceReferenceDate)"
            case .newDivider: "new"
            case .notice(let message): "notice-\(message.id)"
            case .message(let entry): "message-\(entry.id)"
            }
        }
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
            if placement.id == firstUnread {
                result.append(.newDivider)
                breaks = true
            }
            if let date = message.created, startsStamp(date, after: previous?.message.created, calendar: calendar) {
                result.append(.stamp(date))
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
