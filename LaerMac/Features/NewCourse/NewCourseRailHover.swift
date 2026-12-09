import CoreGraphics
import Foundation

/// Where the collapsed Plans rail's ticks sit, which plan the pointer is on, how far a tick grows and where
/// its preview goes. Pure, so it is specified without a view.
enum NewCourseRailGeometry {
    /// The rail above its first tick: the overview button, with the space around it.
    static let headerHeight: CGFloat = 34
    /// The overview button's top inside the header.
    static let buttonTop: CGFloat = 2
    /// Space above the first tick and below the last, inside the hover area.
    static let inset: CGFloat = 3
    static let tickHeight: CGFloat = 2
    /// Between two ticks, and around a gap between topics.
    static let spacing: CGFloat = 4
    static let gapHeight: CGFloat = 6

    /// How wide a tick is at rest, and the current plan's.
    static let restWidth: CGFloat = 10
    static let currentWidth: CGFloat = 18
    /// How much wider the tick under the pointer grows.
    static let growth: CGFloat = 12
    /// How much thicker it grows.
    static let thickening: CGFloat = 1
    /// The widest a tick can be: the current plan's with the pointer on it.
    static var widest: CGFloat { currentWidth + growth }
    /// The pointer's reach, in points: how quickly the growth falls off with distance.
    static let reach: CGFloat = 9

    /// The red now mark: a thin line with a topic gap's room around it, as the panel's now line, so it never
    /// reads as a plan's tick (owner, 8 Dec 2026).
    static let nowWidth: CGFloat = 18
    static let nowThickness: CGFloat = 1

    static func height(of mark: NewCourseRailMark) -> CGFloat {
        switch mark {
        case .tick: tickHeight
        case .now, .gap: gapHeight
        }
    }

    /// How thick a mark is drawn at rest, inside its slot.
    static func drawnThickness(of mark: NewCourseRailMark) -> CGFloat {
        switch mark {
        case .tick: tickHeight
        case .now: nowThickness
        case .gap: 0
        }
    }

    /// The height of the ticks column, with its inset above and below.
    static func contentHeight(of marks: [NewCourseRailMark], spacing: CGFloat = spacing) -> CGFloat {
        guard !marks.isEmpty else { return 0 }
        return inset * 2 + marks.reduce(0) { $0 + height(of: $1) } + spacing * CGFloat(marks.count - 1)
    }

    /// The space between marks: the usual one, or less when a long course's ticks would overflow the `room`
    /// the column has, so every tick stays inside it and reachable.
    static func spacing(for marks: [NewCourseRailMark], fitting room: CGFloat) -> CGFloat {
        guard marks.count > 1, contentHeight(of: marks) > room else { return spacing }
        let heights = marks.reduce(0) { $0 + height(of: $1) }
        return (room - inset * 2 - heights) / CGFloat(marks.count - 1)
    }

    /// The vertical centre of each mark in the ticks column.
    static func centers(of marks: [NewCourseRailMark], spacing: CGFloat = spacing) -> [CGFloat] {
        var top = inset
        return marks.map { mark in
            defer { top += height(of: mark) + spacing }
            return top + height(of: mark) / 2
        }
    }

    /// The plan whose tick is nearest a pointer at `y` in the ticks column, nil outside the column. Every
    /// point of the column belongs to some tick, so moving along it never crosses a dead spot.
    static func planID(atY y: CGFloat, marks: [NewCourseRailMark], spacing: CGFloat = spacing) -> Int? {
        guard y >= 0, y <= contentHeight(of: marks, spacing: spacing) else { return nil }
        var best: (id: Int, distance: CGFloat)?
        for (mark, centre) in zip(marks, centers(of: marks, spacing: spacing)) {
            guard case .tick(let id, _) = mark else { continue }
            let distance = abs(centre - y)
            if best == nil || distance < best!.distance { best = (id, distance) }
        }
        return best?.id
    }

    /// How much of its growth a tick gets: 1 under the pointer, falling smoothly to 0 a few ticks away.
    static func falloff(distance: CGFloat) -> CGFloat {
        let unit = distance / reach
        let value = exp(-unit * unit)
        return value < 0.02 ? 0 : value
    }

    /// A tick's width with the pointer on `hovered`, or at rest when it is nil.
    static func width(isCurrent: Bool, falloff: CGFloat) -> CGFloat {
        (isCurrent ? currentWidth : restWidth) + growth * falloff
    }

    static func thickness(falloff: CGFloat) -> CGFloat { tickHeight + thickening * falloff }

    /// How much growth each mark gets while the pointer is on `hovered`, one entry per mark.
    static func falloffs(of marks: [NewCourseRailMark], hovered: Int?, spacing: CGFloat = spacing) -> [CGFloat] {
        let centres = centers(of: marks, spacing: spacing)
        guard let hovered,
              let index = marks.firstIndex(where: { if case .tick(let id, _) = $0 { id == hovered } else { false } })
        else { return Array(repeating: 0, count: marks.count) }
        return centres.map { falloff(distance: abs($0 - centres[index])) }
    }

    /// The centre of the tick for `planID` in the ticks column.
    static func center(of planID: Int, marks: [NewCourseRailMark], spacing: CGFloat = spacing) -> CGFloat? {
        zip(marks, centers(of: marks, spacing: spacing)).first { mark, _ in
            if case .tick(let id, _) = mark { id == planID } else { false }
        }?.1
    }

    /// How far down its room the rail starts, so the overview button and the ticks under it sit together at
    /// the room's middle (owner, 8 Dec 2026). `ticksHeight` is the ticks column's, inset included.
    static func railTop(ticksHeight: CGFloat, room: CGFloat) -> CGFloat {
        max(0, (room - (headerHeight - buttonTop + ticksHeight)) / 2 - buttonTop)
    }

    /// The top of the preview in the room's coordinates: centred on the tick of a rail starting `railTop` down
    /// the room, kept inside the room (`available` tall) whenever the preview fits there.
    static func previewTop(tickCenter: CGFloat, previewHeight: CGFloat, available: CGFloat, railTop: CGFloat = 0) -> CGFloat {
        let wanted = railTop + headerHeight + tickCenter - previewHeight / 2
        return max(0, min(wanted, available - previewHeight))
    }
}

/// What the rail's preview says about a plan: its title, when it takes place and two or three lines of
/// what is in it. Pure text work, in the order the plan's own page gives it.
struct NewCourseRailPreview: Equatable {
    var title: String
    var when: String?
    var lines: [String]
    /// The lines are the note's, else the plan's file names.
    var isNote: Bool

    static let maxLines = 3

    init(entry: NewCoursePlanEntry, now: Date, timeZone: TimeZone, locale: Locale) {
        title = entry.oneLineTitle
        let line = NewCoursePlanTime(entry.plan, now: now, timeZone: timeZone, locale: locale).line
        when = line.isEmpty ? nil : line
        lines = Self.lines(note: entry.note, files: entry.elements.compactMap(\.title))
        isNote = !Self.noteLines(entry.note).isEmpty
    }

    private static func noteLines(_ note: String) -> [String] {
        note.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
    }

    /// The first lines of the note; else the file names, the last line counting those left out.
    static func lines(note: String, files: [String]) -> [String] {
        let paragraphs = noteLines(note)
        if !paragraphs.isEmpty { return Array(paragraphs.prefix(maxLines)) }
        let names = files.map(fileName).filter { !$0.isEmpty }
        guard names.count > maxLines else { return names }
        let more = names.count - (maxLines - 1)
        return Array(names.prefix(maxLines - 1)) + [String(localized: "+ \(more) more")]
    }

    /// A file's name without a short extension, as the file rows show it.
    static func fileName(_ title: String) -> String {
        let name = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        let ext = name[name.index(after: dot)...]
        guard (1...5).contains(ext.count), ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return name }
        return String(name[..<dot])
    }
}
