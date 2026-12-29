import AppKit
import LaerCore
import SwiftUI

/// The measurements a plan is drawn and its height worked out by.
enum NewCoursePlanLook {
    /// An icon's column and the space to its words.
    static let icon: CGFloat = 16
    static let iconGap: CGFloat = 10
    static let aroundIcon = icon + iconGap
    static let line: CGFloat = 16
    static let titleLine: CGFloat = 20
    /// Above and below a row's words: a file's row is 22 pt, a long source's a little more.
    static let filePad: CGFloat = 3
    static let sourcePad: CGFloat = 4
    /// Between a citation's own lines, which are the longest in the list.
    static let sourceSpacing: CGFloat = 2
    /// After a name, where a file says it is saved and offers to be.
    static let slot: CGFloat = 20
    /// The least of it in a narrow pane, where names use the line to its end: the control then stands in the margin.
    static let leastSlot: CGFloat = 8
    /// From one file's name to the icon of the file beside it: room for the save control and for the next file's fill.
    static let betweenPieces = slot + Space.rowInset + Space.s4
    /// The widest a count of pages is kept on the line of its pages.
    static let pages: CGFloat = 176
    static let aboveNote: CGFloat = 2
    static let aboveMaterials: CGFloat = 8
    /// Between what to read and the other files.
    static let betweenGroups: CGFloat = 8
    /// A total stands clear of the reading it was written after, and further from it where it counts them all.
    static func aboveTotal(ofSeveral: Bool) -> CGFloat { ofSeveral ? 8 : 4 }
    /// The widest an open description's lines get.
    static let noteMeasure: CGFloat = 560
    /// A topic over the title.
    static let caption: CGFloat = 17
    /// A plan's date over its title, where there is no margin for it.
    static let dateLine: CGFloat = 20
    /// The pin and the tick beside the date.
    static let mark = CGSize(width: 17, height: 20)
    static let marks = 2 * mark.width

    /// The raised card's edge past the plan's text and dates, and the room above and below for it and the thin line.
    static let bleed: CGFloat = 16
    /// The room above and below the thin line between two plans with nothing under their names.
    static let tightBleed: CGFloat = 10
    /// The card's edge past the text where the pane has no more room beside it: clear of the pane's edge.
    static let slimBleed: CGFloat = 10
    /// The same in a narrow pane.
    static let leastBleed: CGFloat = 8
    static var font: NSFont { .systemFont(ofSize: TypeScale.control) }
    static let titleSize = TypeScale.lecture
    /// The time under the date, and the topic at the end of a title's line: a step below what is read first.
    static let timeSize = TypeScale.caption
    /// The most of its line a topic takes from a title.
    static let topicMost: CGFloat = 220
    static let topicGap: CGFloat = 24
    /// Smaller than the title, centred in its line they would stand above its baseline.
    static let topicDrop: CGFloat = 1.5
    static let dateDrop: CGFloat = 1
    /// "Next" is no third line of the date.
    static let aboveNext: CGFloat = 4
}

/// What lines up through a whole course, whichever plans are on screen.
struct NewCoursePlanGuides: Equatable {
    /// The width of the dates and times in the margin.
    /// Wide enough for most courses' longest, so the titles stay put from one course to the next.
    var dates: CGFloat = 120
    /// Where the answers start beside their exercises.
    var answers: CGFloat = 0
    /// The dates' column and the space to the plans' text.
    var margin: CGFloat { dates + Space.s24 }

    /// An exercise with a longer name than this does not push the others' answers away.
    private static let longestExercise: CGFloat = 240

    @MainActor static func make(_ entries: [NewCoursePlanEntry]) -> Self {
        var guides = Self()
        let digits = NSFont.monospacedDigitSystemFont(ofSize: NewCoursePlanLook.timeSize, weight: .regular)
        let strong = NSFont.monospacedDigitSystemFont(ofSize: TypeScale.control, weight: .semibold)
        for entry in entries {
            if let time = entry.when.time { guides.dates = max(guides.dates, ceil(NewCoursePlanWidth.of(time, digits)) + 1) }
            if let date = entry.when.date {
                guides.dates = max(guides.dates, ceil(NewCoursePlanWidth.of(date, strong)) + Space.s4 + NewCoursePlanLook.marks)
            }
            for set in entry.materials.files where !set.others.isEmpty {
                let width = entry.piece(set.element)
                if width < longestExercise { guides.answers = max(guides.answers, width) }
            }
        }
        return guides
    }
}

/// Widths of texts on one line, kept: the same are asked for at every step of a resize.
@MainActor enum NewCoursePlanWidth {
    private static let cache: NSCache<NSAttributedString, NSNumber> = {
        let cache = NSCache<NSAttributedString, NSNumber>()
        cache.countLimit = 2048
        return cache
    }()

    static func of(_ text: String, _ font: NSFont) -> CGFloat {
        let string = NSAttributedString(string: text, attributes: [.font: font])
        if let hit = cache.object(forKey: string) { return CGFloat(hit.doubleValue) }
        let width = string.size().width
        cache.setObject(NSNumber(value: Double(width)), forKey: string)
        return width
    }
}

/// Files that stand beside one another, and how many of them each line has room for.
@MainActor enum NewCoursePlanFlow {
    /// A file's icon and name, up to the next file's.
    static func piece(_ name: String, isHomework: Bool = false) -> CGFloat {
        nameEnd(name, isHomework: isHomework) + NewCoursePlanLook.betweenPieces
    }

    static func nameEnd(_ name: String, isHomework: Bool) -> CGFloat {
        NewCoursePlanLook.aroundIcon + ceil(NewCoursePlanWidth.of(name, NewCoursePlanLook.font)) + 1 + (isHomework ? NewCoursePlanLook.slot : 0)
    }

    static func lines(_ widths: [CGFloat], room: CGFloat) -> [Int] {
        var lines: [Int] = [], used: CGFloat = 0
        for width in widths {
            if let last = lines.indices.last, used + width <= room {
                lines[last] += 1
                used += width
            } else {
                lines.append(1)
                used = width
            }
        }
        return lines
    }
}

/// How a plan's parts stand: all that its width decides besides where the lines break.
struct NewCoursePlanArrangement: Equatable {
    var datesBeside: Bool
    var noteFolds: Bool
    /// What of the line over the title has room, where the date has no margin.
    var dateLine = DateLine()
    /// How many files each line of a set holds, by the set's place.
    var sets: [[Int]]
    /// The same for a source in several files.
    var parts: [Int: [Int]]

    /// The date always stands. A line too long would push the whole plan out of its pane, so the end of the time goes first,
    /// then "Next", which the raised card says too, then the start, the day of the week, and the pin and the tick last.
    struct DateLine: Equatable {
        /// The date as it is shown, cut only where not even the day and month have room.
        var date: String?
        var showsMarks = true
        var time: String?
        var saysNext = false
        /// The topic has room for more than a few letters. How much is not said here: a plan is drawn anew whenever its
        /// arrangement changes, which would be at every step of a resize.
        var saysTopic = false

        init() {}

        @MainActor init(_ when: NewCoursePlanTime, isNext: Bool, room: CGFloat) {
            let regular = NSFont.monospacedDigitSystemFont(ofSize: NewCoursePlanLook.timeSize, weight: .regular)
            // Each text with the gap after it.
            func width(_ text: String?, _ font: NSFont) -> CGFloat { text.map { ceil(NewCoursePlanWidth.of($0, font)) + 1 + Space.s8 } ?? 0 }
            // Only the next plan's date is semibold.
            let dateFont = NSFont.monospacedDigitSystemFont(ofSize: TypeScale.control, weight: isNext ? .semibold : .regular)
            // The pin and the tick stand closer to what is before them, as beside a date in the margin.
            let marks = NewCoursePlanLook.marks - Space.s8 + Self.beforeMarks
            date = width(when.date, dateFont) + marks <= room ? when.date : when.day
            showsMarks = width(date, dateFont) + marks <= room
            let left = room - width(date, dateFont) - (showsMarks ? marks : 0)
            let next = isNext ? width(Self.next, .systemFont(ofSize: NewCoursePlanLook.timeSize, weight: .medium)) : 0
            let ways = [(when.time, isNext), (when.start, isNext), (when.start, false), (nil, isNext)]
            (time, saysNext) = ways.first { width($0.0, regular) + ($0.1 ? next : 0) <= left } ?? (nil, false)
            saysTopic = left - width(time, regular) - (saysNext ? next : 0) >= Self.leastTopic
        }

        static let next = String(localized: "Next")
        static let beforeMarks = Space.s4
        private static let leastTopic: CGFloat = 64
    }
}

/// One plan: what it is, when, the teacher's words and everything in it, readings first. The next plan is the one
/// raised card. The pin and the tick show on hover, or once set.
struct NewCoursePlanBlock: View {
    let entry: NewCoursePlanEntry
    let course: Course
    var guides = NewCoursePlanGuides()
    /// The date stands in a margin of its own beside the plan, else over the title.
    var datesBeside = true
    /// The pane has no more room beside the list than its page edge.
    var isSlim = false
    /// The width of the plan's text.
    var textWidth: CGFloat
    /// A thin line parts it from the plan above.
    var isDivided = false
    /// It and the plan above say no more than what and when.
    var isTight = false
    /// The list the plan sits in, which makes its text selectable once the pointer reaches it.
    var positions: NewCoursePlanPositions?
    var slot: NewCoursePlanSlot?
    /// The keyboard's place in the list's files.
    var cursor: NewCourseListCursor?
    /// In search results: leaves the search for the plan's own place in the course.
    var showInCourse: (() -> Void)?
    /// Gathers a topic's plans from all over the course.
    var showTopic: ((String) -> Void)?

    var margin: CGFloat { datesBeside ? guides.margin : 0 }
    /// How far a plan draws past its text.
    var leadingReach: CGFloat { margin + NewCoursePlanLook.bleed }
    var trailingReach: CGFloat { NewCoursePlanLook.bleed }

    /// What stays free after a name for the control that saves its file.
    var nameReserve: CGFloat { datesBeside ? NewCoursePlanLook.slot : NewCoursePlanLook.leastSlot }
    /// The same after one of several files beside one another.
    var pieceReserve: CGFloat { min(NewCoursePlanLook.pieceReserve, nameReserve) }
    private var cardReach: CGFloat { !datesBeside ? NewCoursePlanLook.leastBleed : isSlim ? NewCoursePlanLook.slimBleed : NewCoursePlanLook.bleed }

    var isTitleStrong: Bool { !entry.title.isEmpty && !entry.isCancelled }
    var hasDateLine: Bool { !datesBeside && !entry.when.line.isEmpty }
    /// Beside the title: the way to the plan's place in the course and, with no date to stand by, the pin and the tick.
    var titleReserve: CGFloat {
        topicReserve + (showInCourse == nil ? 0 : Size.controlSmall) + (datesBeside || hasDateLine ? 0 : NewCoursePlanLook.marks + Space.s4)
    }

    /// With the dates in a margin of their own the topic ends the title's line, so the titles make one column; without, it
    /// follows the time. Only a plan with no date has it over the title.
    var topicAbove: CGFloat { entry.caption == nil || datesBeside || hasDateLine ? 0 : NewCoursePlanLook.caption }
    /// The topic's width at the end of the title's line.
    private var topicWidth: CGFloat? {
        guard datesBeside, let caption = entry.caption else { return nil }
        return min(ceil(NewCoursePlanWidth.of(caption, .systemFont(ofSize: NewCoursePlanLook.timeSize))) + 1, NewCoursePlanLook.topicMost)
    }
    private var topicReserve: CGFloat { topicWidth.map { $0 + NewCoursePlanLook.topicGap } ?? 0 }

    /// What the dates beside a plan need, for one with nothing in it.
    var leastHeight: CGFloat {
        guard datesBeside, entry.when.date != nil else { return NewCoursePlanLook.titleLine }
        return NewCoursePlanLook.titleLine + (entry.when.time == nil ? 0 : NewCoursePlanLook.line) + (entry.phase == .next ? NewCoursePlanLook.aboveNext + NewCoursePlanLook.line : 0)
    }

    /// "No materials posted." stands on the time's line, or under the teacher's words.
    var aboveEmptyLine: CGFloat { entry.descriptionText.isEmpty ? 0 : NewCoursePlanLook.aboveMaterials }

    var isNoteOpen: Bool { entry.revealsDescription || slot?.showsDescription == true }

    var arrangement: NewCoursePlanArrangement {
        let materials = entry.materials, text = entry.oneLineDescription
        // Never a hair short of what is drawn.
        let room = textWidth - 2
        let partsRoom = room - NewCoursePlanLook.aroundIcon
        return NewCoursePlanArrangement(
            datesBeside: datesBeside,
            noteFolds: !text.isEmpty && NewCoursePlanWidth.of(text, NewCoursePlanLook.font) > room,
            dateLine: hasDateLine ? .init(entry.when, isNext: entry.phase == .next, room: textWidth) : .init(),
            sets: materials.files.map { set in
                guard !set.others.isEmpty else { return [] }
                return NewCoursePlanFlow.lines([max(entry.piece(set.element), guides.answers)] + set.others.map(entry.piece), room: room)
            },
            parts: Dictionary(uniqueKeysWithValues: materials.readings.filter(\.partsShareLine).map {
                ($0.id, NewCoursePlanFlow.lines($0.parts.map(entry.piece), room: partsRoom))
            })
        )
    }

    /// What the list decides about a plan's drawing.
    struct Shape: Equatable {
        var entry: NewCoursePlanEntry
        var courseId: Int
        var guides: NewCoursePlanGuides
        var arrangement: NewCoursePlanArrangement
        var isDivided: Bool
        var isTight: Bool
        var isSlim: Bool
        var isResult: Bool
    }

    var shape: Shape {
        Shape(entry: entry, courseId: course.courseId, guides: guides, arrangement: arrangement, isDivided: isDivided, isTight: isTight, isSlim: isSlim,
              isResult: showInCourse != nil)
    }

    var body: some View { Interactive(block: self) }

    /// The same layout and height without buttons, focus responders, hover tracking, menus or accessibility nodes,
    /// for measuring an offscreen plan.
    var measuringOnly: some View { Measuring(block: self, shape: shape).equatable().accessibilityHidden(true) }

    /// The list redraws a few times while a course opens; a plan that is still the same is not measured again.
    private struct Measuring: View, Equatable {
        let block: NewCoursePlanBlock
        nonisolated let shape: Shape

        nonisolated static func == (one: Self, other: Self) -> Bool { one.shape == other.shape }

        var body: some View { Content(block: block, hover: nil) }
    }

    private struct Interactive: View {
        /// Written on hover and read only by the pin, so the pointer passing over a plan redraws the pin alone.
        @StateObject private var hover = NewHoverHolder()
        let block: NewCoursePlanBlock

        var body: some View {
            Content(block: block, hover: hover.flag)
                // The whole plan, its dates, gaps and empty width included, is the pin's hover area: hover over text alone
                // dropped in the gap on the way to the pin (owner, 8 Dec 2026).
                .padding(.leading, block.margin)
                .contentShape(Rectangle())
                .onHover { over in
                    hover.flag.isOn = over
                    if over { block.positions?.holdText(hover.flag) }
                }
                .padding(.leading, -block.margin)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("course.plan.\(block.entry.id)")
        }
    }

    private struct Content: View {
        @Environment(AppModel.self) private var model
        @Environment(\.colorScheme) private var scheme

        let block: NewCoursePlanBlock
        /// Nil while the plan is only measured.
        let hover: NewHoverFlag?

        private typealias Look = NewCoursePlanLook
        private var entry: NewCoursePlanEntry { block.entry }
        private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
        private var isNext: Bool { entry.phase == .next }

        var body: some View {
            let _ = NewCourseRenders.note(hover == nil ? .planMeasure : .plan, item: String(entry.id))
            let arrangement = block.arrangement
            let core = VStack(alignment: .leading, spacing: 0) {
                if let caption = entry.caption, block.topicAbove > 0 { topic(caption) }
                if block.hasDateLine { dateLine(arrangement.dateLine) }
                title
                if !entry.descriptionText.isEmpty {
                    NewCourseDescription(
                        tokens: tokens, planID: entry.id, text: entry.descriptionText, oneLine: entry.oneLineDescription,
                        ink: Self.tells(entry.descriptionText) ? tokens.text : tokens.muted, quietInk: isNext ? tokens.muted : tokens.coursePastMuted,
                        marks: entry.marks, folds: arrangement.noteFolds, isOpen: block.isNoteOpen, hover: hover,
                        toggle: entry.revealsDescription ? nil : block.slot.map { slot in { slot.showsDescription.toggle() } }
                    )
                    .padding(.top, Look.aboveNote)
                }
                NewCoursePlanMaterialsView(block: block, arrangement: arrangement, hover: hover, tokens: tokens)
            }
            .frame(maxWidth: .infinity, minHeight: block.leastHeight + block.topicAbove, alignment: .topLeading)

            if hover != nil {
                core
                    .coordinateSpace(.named(NewCoursePlanLook.space))
                    .background {
                        if isNext {
                            tokens.planCard
                                .padding(.leading, -block.margin)
                                .padding(.horizontal, -block.cardReach)
                                .padding(.vertical, 1 - NewCoursePlanLook.bleed)
                        }
                    }
                    .overlay(alignment: .topLeading) { if block.datesBeside { dates } }
                    .overlay(alignment: .top) {
                        if block.isDivided {
                            Rectangle().fill(tokens.planLine).frame(height: 0.5)
                                .padding(.leading, -block.margin)
                                .offset(y: block.isTight ? -Look.tightBleed : -Look.bleed)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                core
            }
        }

        // MARK: What it is

        @ViewBuilder private func topic(_ name: String, after lead: String = "") -> some View {
            let label = WholeWordName(name: name, native: .systemFont(ofSize: Look.timeSize), lead: lead,
                                      alignment: block.datesBeside ? .topTrailing : .topLeading) { shown in
                Text(AttributedString(lead) + marked(name, shown: shown))
            }
                .font(.system(size: Look.timeSize))
                .foregroundStyle(tokens.muted)
                .frame(width: block.topicWidth, alignment: .trailing)
                .frame(height: Look.caption - 1)
            if hover != nil, let showTopic = block.showTopic {
                NewHomeButton(radius: Radius.chip, action: { showTopic(name) }) {
                    label.padding(.horizontal, Space.s6)
                }
                .padding(.horizontal, -Space.s6)
                .padding(.bottom, 1)
                .help("Show every plan in \(name)")
                .accessibilityLabel(name)
                .accessibilityIdentifier("course.caption.\(entry.id)")
            } else {
                label.padding(.bottom, 1)
            }
        }

        /// What a search found in the whole name, in as much of it as is shown.
        private func marked(_ name: String, shown: String) -> AttributedString {
            let whole = tokens.marking(entry.marks?.places(in: name), in: name)
            guard shown != name else { return whole }
            return AttributedString(whole[..<whole.index(whole.startIndex, offsetByCharacters: shown.count - 1)]) + AttributedString("…")
        }

        private var title: some View {
            EvenLines {
                Text(tokens.marking(entry.marks?.places(in: entry.displayTitle), in: entry.displayTitle))
                    .font(.system(size: Look.titleSize, weight: block.isTitleStrong ? .semibold : .medium))
                    .foregroundStyle(entry.title.isEmpty || entry.isCancelled ? tokens.coursePastMuted : tokens.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(NewCourseSelectableOnceHovered(hover: hover))
                    .accessibilityAddTraits(.isHeader)
            }
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, block.titleReserve)
                .overlay(alignment: .topTrailing) {
                    if let hover, block.titleReserve > 0 {
                        HStack(spacing: 0) {
                            if block.datesBeside, let caption = entry.caption { topic(caption).frame(height: Look.titleLine).offset(y: Look.topicDrop) }
                            if !block.datesBeside, !block.hasDateLine { marks(hover) }
                            if let showInCourse = block.showInCourse {
                                NewCoursePlanTitleButton(
                                    planID: entry.id, symbol: Symbol.showInCourse, label: "Show in course", ink: tokens.muted,
                                    size: CGSize(width: Size.controlSmall, height: Look.titleLine), hover: hover, action: showInCourse
                                )
                                .accessibilityIdentifier("course.showInCourse.\(entry.id)")
                            }
                        }
                    }
                }
        }

        /// A day or a time in the teacher's words is what they are there for.
        private static func tells(_ note: String) -> Bool {
            note.range(of: #"\b\d{1,2}/\d{1,2}\b|\bkl\.? ?\d|\b\d{1,2}:\d\d\b|\b\d{1,2} ?[ap]\.?m\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }

        // MARK: When

        private func date(_ shown: String?) -> some View {
            Text(tokens.marking(shown.flatMap { entry.marks?.places(inDate: $0) }, in: shown ?? ""))
                .font(.system(size: TypeScale.control, weight: isNext ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(tokens.text)
                .lineLimit(1)
        }

        private func time(_ time: String) -> some View {
            Text(time)
                .font(.system(size: Look.timeSize))
                .monospacedDigit()
                .foregroundStyle(tokens.muted)
                .lineLimit(1)
                .fixedSize()
        }

        private var next: some View {
            Text(NewCoursePlanArrangement.DateLine.next)
                .font(.system(size: Look.timeSize, weight: .medium))
                .foregroundStyle(tokens.text)
                .lineLimit(1)
                .fixedSize()
        }

        private func marks(_ hover: NewHoverFlag) -> some View {
            HStack(spacing: 0) {
                NewCoursePlanMark(
                    .pin, planID: entry.id, key: CoursePreference.pinnedPlans.key(courseId: block.course.courseId, account: model.accountKey),
                    ink: tokens.courseColors(for: block.course.courseId).hue, muted: tokens.muted, hover: hover
                )
                // Grey once set too: that a plan is over with is the least of what the list has to say.
                NewCoursePlanMark(
                    .done, planID: entry.id, key: CoursePreference.donePlans.key(courseId: block.course.courseId, account: model.accountKey),
                    ink: tokens.muted, muted: tokens.muted, hover: hover
                )
            }
        }

        /// In the margin, the date on the title's line and the time under it.
        private var dates: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.s4) {
                    date(entry.when.date).fixedSize()
                    if let hover { marks(hover) }
                }
                .frame(height: Look.titleLine)
                .offset(y: Look.dateDrop)
                if let clock = entry.when.time { time(clock).frame(height: Look.line) }
                // The raised card alone could be a selection.
                if isNext { next.frame(height: Look.line).padding(.top, Look.aboveNext) }
            }
            .frame(width: block.guides.dates, alignment: .leading)
            .offset(x: -block.margin)
        }

        private func dateLine(_ line: NewCoursePlanArrangement.DateLine) -> some View {
            HStack(spacing: Space.s8) {
                date(line.date).layoutPriority(1).accessibilityLabel([entry.when.date, line.saysNext || !isNext ? nil : NewCoursePlanArrangement.DateLine.next]
                    .compactMap { $0 }.joined(separator: ", "))
                if let clock = line.time { time(clock).accessibilityLabel(entry.when.time ?? clock) }
                if line.saysNext { next }
                if line.saysTopic, let caption = entry.caption {
                    topic(caption, after: "·  ").offset(y: 0.5).layoutPriority(-1)
                }
                // No spacer: it would take a gap of its own, which the time has better use for.
                if let hover, line.showsMarks {
                    marks(hover)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.leading, NewCoursePlanArrangement.DateLine.beforeMarks - Space.s8)
                        .layoutPriority(-2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Look.dateLine)
        }
    }
}

// MARK: Materials

/// Everything in a plan: what to read, then the other files.
private struct NewCoursePlanMaterialsView: View {
    let block: NewCoursePlanBlock
    let arrangement: NewCoursePlanArrangement
    let hover: NewHoverFlag?
    let tokens: NewUITokens

    private typealias Look = NewCoursePlanLook
    private var entry: NewCoursePlanEntry { block.entry }

    var body: some View {
        let materials = entry.materials
        if materials.isEmpty, entry.noteLink == nil {
            if entry.showsEmptyLine {
                Text("No materials posted.")
                    .font(.system(size: Look.timeSize))
                    .foregroundStyle(tokens.quiet)
                    .lineLimit(1)
                    .frame(height: Look.line)
                    .padding(.top, block.aboveEmptyLine)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let link = entry.noteLink {
                    let file = NewCoursePlanEntry.webFile(String(localized: "Open link"), link: link)
                    row(file, id: entry.noteLinkRowID, line: line(named: file.resource.title, file: file))
                }
                ForEach(materials.readings) { reading($0) }
                if !materials.files.isEmpty, !materials.readings.isEmpty || entry.noteLink != nil {
                    Color.clear.frame(height: Look.betweenGroups).accessibilityHidden(true)
                }
                ForEach(Array(materials.files.enumerated()), id: \.element.id) { place, set in
                    if set.others.isEmpty { file(set.element) } else { self.set(set, lines: arrangement.sets[place]) }
                }
            }
            .padding(.horizontal, -Space.rowInset)
            .padding(.top, Look.aboveMaterials)
        }
    }

    // MARK: Readings

    @ViewBuilder private func reading(_ reading: NewCoursePlanMaterials.Reading) -> some View {
        if let first = reading.files.first {
            let file = entry.file(element: first, courseId: block.course.courseId)
            let line = NewCoursePlanLine(reading, icon: icon(of: file), marks: entry.marks, slot: block.nameReserve)
            // Which of several files is open shows on that file.
            row(file, id: entry.fileRowID(first), line: line, slot: .trailing,
                reference: reading.text, selects: reading.parts.isEmpty)
                .overlayPreferenceValue(Text.LayoutKey.self) { texts in
                    if let link = reading.link, hover != nil, let words = texts.first {
                        // Right after the citation's last word, in the room the row keeps for it before the save control's.
                        GeometryReader { row in
                            let end = words.layout.last?.typographicBounds.rect ?? .zero, origin = row[words.origin]
                            NewCoursePlanLinkButton(link: link, tokens: tokens)
                                .position(x: origin.x + end.maxX + Look.slot / 2 + Space.s4, y: origin.y + end.midY)
                        }
                    }
                }
            if !reading.parts.isEmpty { parts(reading) }
        } else if let link = reading.link {
            row(NewCoursePlanEntry.webFile(reading.text, link: link), id: entry.readingRowID(reading), line: NewCoursePlanLine(reading, icon: Self.link(tokens), marks: entry.marks),
                reference: reading.text)
        } else {
            let words = NewCoursePlanLine(reading, icon: reading.mark == .book ? .init(symbol: Symbol.course, tint: tokens.muted) : nil,
                                          marks: entry.marks)
            if let hover {
                NewCoursePlanLineView(line: words, tokens: tokens, hover: hover)
                    .accessibilityAddTraits(.isStaticText)
                    .contentShape(Rectangle())
                    .help(reading.runs.map(\.text).joined() == reading.text ? "" : reading.text)
                    .contextMenu { if !reading.isLabel { ReadingActions(reference: reading.text) } }
            } else {
                NewCoursePlanLineView(line: words, tokens: tokens, hover: nil)
            }
        }
    }

    private static func link(_ tokens: NewUITokens) -> NewCoursePlanLine.Icon {
        .init(symbol: Symbol.link, tint: tokens.courseKindColor(.link))
    }

    /// A source in several files: each under it, in the order of its pages.
    @ViewBuilder private func parts(_ reading: NewCoursePlanMaterials.Reading) -> some View {
        Group {
            if reading.partsShareLine {
                pieces(reading.parts.map { ($0, nil) }, lines: arrangement.parts[reading.id] ?? [])
            } else {
                ForEach(reading.parts) { part in
                    let file = entry.file(element: part.element, courseId: block.course.courseId)
                    row(file, id: entry.partRowID(part.element), line: line(named: part.label, file: file), slot: .afterName(part.label))
                }
            }
        }
        .padding(.leading, Look.aroundIcon)
    }

    // MARK: Files

    private func icon(of file: NewCourseFile) -> NewCoursePlanLine.Icon {
        let resource = file.resource
        let isLink = file.web != nil || (!resource.isFolder && !FileOpen.Classification(resource).showsFileActions)
        return .init(symbol: Symbol.file(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink),
                     tint: tokens.fileKindColor(fileName: resource.title, isFolder: resource.isFolder, isLink: isLink))
    }

    private func line(named name: String, file: NewCourseFile, reserve: CGFloat? = nil) -> NewCoursePlanLine {
        var line = NewCoursePlanLine(name: name, icon: icon(of: file), isHomework: file.isHomework, reserve: reserve ?? block.nameReserve)
        // "Open link" is the app's own name for a file of the web.
        if file.web == nil { (line.marks, line.source) = (entry.marks, file.resource.title) }
        return line
    }

    private func file(_ element: Int) -> some View {
        let file = entry.file(element: element, courseId: block.course.courseId), name = entry.name(ofElement: element)
        return row(file, id: entry.fileRowID(element), line: line(named: name, file: file), slot: .afterName(name))
    }

    private func set(_ set: NewCoursePlanMaterials.FileSet, lines: [Int]) -> some View {
        let main = NewCoursePlanMaterials.Part(element: set.element, label: entry.name(ofElement: set.element))
        return pieces([(main, block.guides.answers)] + set.others.map { ($0, nil) }, lines: lines)
    }

    /// Files beside one another. Each is as wide as its name, so what is under the pointer is one of them.
    private func pieces(_ pieces: [(part: NewCoursePlanMaterials.Part, least: CGFloat?)], lines: [Int]) -> some View {
        var from = 0
        let ranges = lines.map { count in
            defer { from += count }
            return from..<(from + count)
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(ranges, id: \.lowerBound) { range in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(pieces[range], id: \.part.id) { piece in
                        let file = entry.file(element: piece.part.element, courseId: block.course.courseId)
                        let width = entry.piece(piece.part)
                        row(file, id: entry.partRowID(piece.part.element), line: line(named: piece.part.label, file: file, reserve: block.pieceReserve),
                            slot: .afterName(piece.part.label))
                            .frame(maxWidth: width)
                            .padding(.trailing, max((piece.least ?? 0) - width, 0))
                    }
                }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder private func row(
        _ file: NewCourseFile, id: String, line: NewCoursePlanLine, slot: NewCoursePlanFileRow.Slot = .none, reference: String? = nil,
        selects: Bool = true
    ) -> some View {
        if hover != nil {
            NewCoursePlanFileRow(file: file, courseId: block.course.courseId, plan: file.element == nil ? nil : entry.plan, line: line, slot: slot,
                                 reference: reference, selects: selects, keys: block.cursor.map { ($0, id) }, tokens: tokens)
                .onGeometryChange(for: ClosedRange<CGFloat>.self) {
                    let row = $0.frame(in: .named(NewCoursePlanLook.space))
                    return row.minY...row.maxY
                } action: { [weak slot = block.slot, weak positions = block.positions] place in
                    slot?.rows[id] = place
                    positions?.rowMoved(id)
                }
        } else {
            NewCoursePlanLineView(line: line, tokens: tokens, hover: nil)
        }
    }
}

extension NewCoursePlanLook {
    /// The plan its rows have their places in.
    static let space = "course-plan"
    /// A file's name keeps to this many lines; a citation keeps every word.
    static let nameLines = 3
    /// After the name of a file that has others beside it. With the fill's own inset it holds the save control whole and
    /// some room after it: with less, the control is pushed onto the name.
    static let pieceReserve = slot - Space.rowInset + Space.s4
}

// MARK: One line

/// What a material's row says.
struct NewCoursePlanLine: Equatable {
    struct Icon: Equatable {
        var symbol: String
        var tint: Color
        /// The slides' symbol is two frames wide: a step smaller, it weighs as much as a page or a book.
        var size: CGFloat { symbol == Symbol.slides ? GlyphSize.control - 2 : GlyphSize.control }
    }

    var icon: Icon?
    var runs: [NewCoursePlanMaterials.Run]
    var pages = ""
    var total: String?
    var totalsSeveral = false
    /// A teacher's remark, or the heading over a list.
    var isQuiet = false
    var isLabel = false
    /// The words start on the title's edge, with no room kept for an icon.
    var isOnTitleEdge = false
    var isHomework = false
    var spoken: String
    /// What is kept free of words at the line's end.
    var reserve: CGFloat = 0
    /// A citation long enough to break: its lines stand a little apart.
    var isSource = false
    var pad: CGFloat { isSource ? NewCoursePlanLook.sourcePad : NewCoursePlanLook.filePad }
    var limit: Int?
    /// What a search found, and the text it was looked for in, of which the row may say less.
    var marks: NewCourseSearchMarks?
    var source: String?

    /// The words as they break, with the pages after them.
    var words: String {
        let words = runs.map(\.text).joined()
        return pages.isEmpty ? words : words + joint + pages
    }
    /// Between the words and the pages after them.
    var joint: String {
        let end = runs.last?.text.last { !"’'‘”\"".contains($0) }
        return end.map { ".,:;!?".contains($0) } == true ? " " : ", "
    }
}

extension NewCoursePlanLine {
    /// - Parameter icon: Nil also where only the height is asked for: its room is there regardless.
    @MainActor init(_ reading: NewCoursePlanMaterials.Reading, icon: Icon?, marks: NewCourseSearchMarks? = nil, slot: CGFloat = NewCoursePlanLook.slot) {
        self.init(
            icon: icon, runs: reading.runs, pages: Self.kept(reading.pages), total: reading.total.map(Self.spelledOut),
            totalsSeveral: reading.totalsSeveral,
            isQuiet: reading.isLabel || reading.mark == .none, isLabel: reading.isLabel,
            isOnTitleEdge: reading.isLabel || reading.standsAlone, spoken: reading.text,
            reserve: reading.files.isEmpty ? 0 : slot + (reading.link == nil ? 0 : NewCoursePlanLook.slot),
            isSource: reading.text.count > 60, marks: marks, source: reading.text
        )
    }

    /// How many pages stays on the line of which pages, where the two are short.
    @MainActor private static func kept(_ pages: String) -> String {
        guard let count = pages.range(of: " (", options: .backwards) else { return pages }
        let from = pages[..<count.lowerBound].range(of: ", ", options: .backwards)?.upperBound ?? pages.startIndex
        guard NewCoursePlanWidth.of(String(pages[from...]), NewCoursePlanLook.font) < NewCoursePlanLook.pages - 4 else { return pages }
        return pages.replacingCharacters(in: count, with: "\u{A0}(")
    }

    /// "T 36p" is short for what the readings come to together.
    private static func spelledOut(_ total: String) -> String {
        let pages = total.filter(\.isNumber)
        return pages.isEmpty ? total : String(localized: "Total \(pages) pp.")
    }

    init(name: String, icon: Icon?, isHomework: Bool, reserve: CGFloat = NewCoursePlanLook.slot) {
        self.init(icon: icon, runs: [.init(text: name)], isHomework: isHomework,
                  spoken: isHomework ? "\(name), \(String(localized: "Homework"))" : name, reserve: reserve, limit: NewCoursePlanLook.nameLines)
    }
}

struct NewCoursePlanLineView: View {
    let line: NewCoursePlanLine
    let tokens: NewUITokens
    let hover: NewHoverFlag?
    /// As wide as its words, which break where they would in the whole width.
    var hugs = false
    /// The words keep only the line's reserve free. What is left of the line after them goes to the control, up to this.
    var slot: CGFloat = 0

    private typealias Look = NewCoursePlanLook

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !line.isOnTitleEdge {
                Group {
                    if let icon = line.icon {
                        Image(systemName: icon.symbol).font(.system(size: icon.size)).foregroundStyle(icon.tint)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: Look.icon, height: Look.line)
                .padding(.trailing, Look.iconGap)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                words
                // Under the whole reading: beside a line of it, it would be that reading's own length.
                // The sum of several starts under their icons, on the title's edge, so it does not read as the last one's end.
                if let total = line.total {
                    self.total(total)
                        .padding(.top, Look.aboveTotal(ofSeveral: line.totalsSeveral))
                        .padding(.leading, line.totalsSeveral && !line.isOnTitleEdge ? -Look.aroundIcon : 0)
                }
            }
            .frame(maxWidth: hugs ? nil : .infinity, alignment: .leading)
            .layoutPriority(1)
            Color.clear.frame(minWidth: line.reserve, maxWidth: max(line.reserve, slot), maxHeight: 0)
        }
        .padding(.vertical, line.pad)
        .padding(.horizontal, Space.rowInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
    }

    private var words: some View {
        (line.isHomework ? Text("\(Text(styled))\u{A0}\u{A0}\(Text(Image(systemName: Symbol.homework)).font(.system(size: GlyphSize.micro)).foregroundColor(tokens.muted))") : Text(styled))
            .font(.system(size: TypeScale.control))
            .lineSpacing(line.isSource ? Look.sourceSpacing : 0)
            .lineLimit(line.limit)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(NewCourseSelectableOnceHovered(hover: hover, hasMenu: !line.isLabel))
    }

    private func total(_ text: String) -> some View {
        Text(marked(AttributedString(text)))
            .font(.system(size: TypeScale.control))
            .monospacedDigit()
            .foregroundStyle(tokens.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var styled: AttributedString { line.styled(ink: tokens.text, quiet: tokens.muted, tokens: tokens) }

    private func marked(_ words: AttributedString) -> AttributedString { line.marked(words, tokens: tokens) }
}

extension NewCoursePlanLine {
    /// The words in their inks: what a student looks for in full, where to read quiet. Home's rows draw them too.
    func styled(ink: Color, quiet: Color, tokens: NewUITokens) -> AttributedString {
        func piece(_ text: String, _ ink: Color) -> AttributedString {
            var piece = AttributedString(text)
            piece.foregroundColor = ink
            return piece
        }
        var words = runs.reduce(into: AttributedString()) { $0 += piece($1.text, $1.isQuiet || isQuiet ? quiet : ink) }
        if !pages.isEmpty { words += piece(joint + pages, quiet) }
        return marked(words, tokens: tokens)
    }

    fileprivate func marked(_ words: AttributedString, tokens: NewUITokens) -> AttributedString {
        guard let marks else { return words }
        return tokens.marking(marks.places(in: String(words.characters), of: source), in: words)
    }
}

// MARK: A row that opens something

/// A plan's reading, file or link. A file says it is saved, and offers to be, right after its name. What opens it, and what is
/// filled under the pointer, is its icon, its words and that control, not the empty rest of the line (owner, 28 Dec 2026).
struct NewCoursePlanFileRow: View {
    enum Slot: Equatable {
        case none
        case afterName(String)
        /// At the row's end.
        case trailing
    }

    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    /// Written on hover and read only by the save control, so hovering neither redraws the row nor looks for its file on
    /// disk again.
    @StateObject private var hover = NewHoverHolder()

    let file: NewCourseFile
    let courseId: Int
    let plan: PlanPreview?
    let line: NewCoursePlanLine
    let slot: Slot
    /// The citation, for a reading.
    let reference: String?
    /// The row is marked while the reader shows its file.
    let selects: Bool
    let keys: (cursor: NewCourseListCursor, id: String)?
    let tokens: NewUITokens

    var body: some View {
        let _ = NewCourseRenders.note(.file, item: "\(file.resource.id) \(file.element?.id ?? 0) \(file.web?.absoluteString ?? "")")
        let isFile = file.web == nil && file.element?.isResource != false
        let local = file.web == nil ? model.account?.files.localFileURL(for: file.resource.id) : nil
        // A link has no control, and so no room for one inside its fill.
        let spare = isFile ? 0 : line.reserve
        NewCourseFileOpenButton(resourceID: file.web == nil && selects ? file.resource.id : nil, keys: keys, radius: Radius.small, action: { openURL in
            if let keys {
                keys.cursor.move(to: keys.id, reveals: false)
                keys.cursor.opened = keys.id
                // Return on a web link closes no file, so what it asked for would wait for this one.
                keys.cursor.returnsFocus = false
            }
            file.open(courseId: courseId, plan: plan, navigation: navigation, openURL: openURL)
        }) {
            NewCoursePlanLineView(line: line, tokens: tokens, hover: nil, hugs: true, slot: isFile ? NewCoursePlanLook.slot : 0).padding(.trailing, -spare)
        }
        .help(reference ?? file.resource.title)
        .contextMenu { NewCourseFileMenu(file: file, courseId: courseId, local: local, reference: reference) }
        .accessibilityIdentifier("course.file.\(file.resource.id)")
        .overlay(alignment: .top) { if isFile { save(isSaved: local != nil) } }
        .onHover { over in
            hover.flag.isOn = over
            // Rows sliding under a still pointer while the person scrolls do not start looking up their links.
            if file.web == nil, !(over && NewCourseScrolling.isLive) { model.account?.files.links.pointer(file.resource, isOver: over) }
        }
        .padding(.trailing, spare)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func save(isSaved: Bool) -> some View {
        let control = NewFileSaveActionsOnHover(resource: file.resource, hover: hover.flag, isSaved: isSaved, deferControls: false, isCompact: true)
            .padding(.top, line.pad - NewCoursePlanLook.filePad)
        HStack(spacing: 0) {
            switch slot {
            case .none: EmptyView()
            case .afterName(let name):
                let before = Space.rowInset + NewCoursePlanFlow.nameEnd(name, isHomework: file.isHomework)
                Color.clear.frame(minWidth: 0, idealWidth: before, maxWidth: before, maxHeight: 0)
                control
                Spacer(minLength: 0)
            case .trailing:
                Spacer(minLength: 0)
                control.padding(.trailing, line.reserve < NewCoursePlanLook.slot ? 0 : Space.s4)
            }
        }
    }
}

/// A source's address, where its row opens the file.
struct NewCoursePlanLinkButton: View {
    @Environment(\.openURL) private var openURL
    let link: URL
    let tokens: NewUITokens

    var body: some View {
        NewHomeButton(radius: Radius.chip, action: { if !NewHomeInput.isRepeatedClick { openURL(link) } }) {
            Image(systemName: Symbol.link)
                .font(.system(size: GlyphSize.micro))
                .foregroundStyle(tokens.courseKindColor(.link))
                .frame(width: NewCoursePlanLook.slot, height: NewCoursePlanLook.slot)
        }
        .help("Open link")
        .accessibilityLabel("Open link")
    }
}

// MARK: What opens

extension NewCoursePlanEntry {
    var noteLinkRowID: String { "\(id)/link" }
    // The arrow keys hold a row by its id, so it names what the row opens, not its place: a refresh can put others before it.
    func readingRowID(_ reading: NewCoursePlanMaterials.Reading) -> String {
        let same = materials.readings.prefix { $0.id != reading.id }.count { $0.link == reading.link }
        return "\(id)/reading-\(reading.link?.absoluteString ?? "")#\(same)"
    }
    func fileRowID(_ index: Int) -> String { "\(id)/file-\(elementKey(index))" }
    /// The first of a source's files is also under it, by its own name.
    func partRowID(_ index: Int) -> String { "\(id)/part-\(elementKey(index))" }

    /// The file itself, by kind and number as `Resource.id` has it, and which of its appearances in the plan this is.
    private func elementKey(_ index: Int) -> String {
        func key(_ element: PlanPreview.Element) -> String { Resource(planElement: element, courseId: nil).id }
        let element = elements[index], own = key(element)
        return "\(own)#\(elements[..<index].count { $0.id == element.id && key($0) == own })"
    }

    static func webFile(_ title: String, link: URL) -> NewCourseFile {
        NewCourseFile(resource: Resource(elementId: 0, elementType: "WebLink", title: title), web: link)
    }

    func file(element index: Int, courseId: Int) -> NewCourseFile {
        NewCourseFile(resource: Resource(planElement: elements[index], courseId: courseId), element: elements[index])
    }

    /// A file's name as its row says it.
    func name(ofElement index: Int) -> String {
        let element = elements[index]
        let name = NewCourseText.oneLine(element.title)
        return element.isFolder == true ? name : NewMaterialFileRow.displayName(name)
    }

    @MainActor func piece(_ element: Int) -> CGFloat { piece(.init(element: element, label: name(ofElement: element))) }
    @MainActor func piece(_ part: NewCoursePlanMaterials.Part) -> CGFloat {
        NewCoursePlanFlow.piece(part.label, isHomework: elements[part.element].isHomework == true)
    }

    /// The plan's rows that open something, in the order it draws them.
    func files(courseId: Int) -> [(id: String, file: NewCourseFile)] {
        var files: [(id: String, file: NewCourseFile)] = []
        if let noteLink { files.append((noteLinkRowID, Self.webFile(String(localized: "Open link"), link: noteLink))) }
        for reading in materials.readings {
            if let first = reading.files.first {
                files.append((fileRowID(first), file(element: first, courseId: courseId)))
                files += reading.parts.map { (partRowID($0.element), file(element: $0.element, courseId: courseId)) }
            } else if let link = reading.link {
                files.append((readingRowID(reading), Self.webFile(reading.text, link: link)))
            }
        }
        for set in materials.files {
            files.append((set.others.isEmpty ? fileRowID(set.element) : partRowID(set.element), file(element: set.element, courseId: courseId)))
            files += set.others.map { (partRowID($0.element), file(element: $0.element, courseId: courseId)) }
        }
        return files
    }
}
