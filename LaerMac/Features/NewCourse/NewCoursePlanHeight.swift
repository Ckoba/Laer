import AppKit
import LaerCore
import SwiftUI

/// A plan's height worked out from its texts, without laying the plan out.
///
/// Laying out a hidden copy of every plan was most of the time a course took to open (measured 26 Dec 2026). Nearly
/// every height is a sum of whole lines, so only the number of lines each text takes has to be found. What a line
/// takes is asked of the same views once (`Lines`), so it follows the system's own type. Where the answer is not certain
/// it is nil, and the plan is laid out as before: a height is exact or not given at all.
@MainActor struct NewCoursePlanHeight {
    let block: NewCoursePlanBlock
    /// The actual width available to the plan's text inside the scroll document (after any visible legacy scroll bar).
    let width: CGFloat
    let isExpanded: Bool
    let lines: Lines

    private var entry: NewCoursePlanEntry { block.entry }

    private typealias Look = NewCoursePlanLook

    var value: CGFloat? {
        guard let title, let description, let materials else { return nil }
        let caption = block.topicAbove
        let words = caption + (block.hasDateLine ? Look.dateLine : 0) + title + description + materials
        return Self.wholePixels(max(words, block.leastHeight + caption), scale: lines.scale)
    }

    /// The room a plan of this height gets. A title beside its buttons can end on half a point, which a screen of scale 1
    /// does not have: AppKit then rounded the plan's view by where it stood, half of them to a point less than was drawn.
    nonisolated static func wholePixels(_ height: CGFloat, scale: CGFloat) -> CGFloat {
        // Less a hair, or what adding leaves behind the last digit would take a pixel of its own.
        (height * scale - 0.01).rounded(.up) / scale
    }

    private var title: CGFloat? {
        let isStrong = block.isTitleStrong
        return count(entry.displayTitle, font: .systemFont(ofSize: Look.titleSize, weight: isStrong ? .semibold : .medium), room: width - block.titleReserve)
            .map { lines.height(.title(strong: isStrong), $0) }
    }

    private var description: CGFloat? {
        let text = entry.descriptionText
        guard !text.isEmpty else { return 0 }
        guard block.arrangement.noteFolds, isExpanded || entry.revealsDescription else {
            return Self.isPlain(text) ? Look.aboveNote + lines.height(.body, 1) : nil
        }
        let isFoldable = !entry.revealsDescription && block.slot != nil
        return count(isFoldable ? text + NewCourseDescription.less : text, font: Look.font, room: min(width, Look.noteMeasure)).map { Look.aboveNote + lines.height(.body, $0) }
    }

    private var materials: CGFloat? {
        let materials = entry.materials
        if materials.isEmpty, entry.noteLink == nil {
            guard entry.showsEmptyLine else { return 0 }
            return block.aboveEmptyLine + Look.line
        }
        let arrangement = block.arrangement
        var sum = Look.aboveMaterials, isCertain = true
        func add(_ height: CGFloat?) {
            if let height { sum += height } else { isCertain = false }
        }
        if entry.noteLink != nil { add(row(.init(name: String(localized: "Open link"), icon: nil, isHomework: false, reserve: block.nameReserve), room: width)) }
        for reading in materials.readings {
            add(row(.init(reading, icon: nil, slot: block.nameReserve), room: width))
            let room = width - Look.aroundIcon
            if reading.partsShareLine {
                add(flow(reading.parts, lines: arrangement.parts[reading.id] ?? [], room: room))
            } else {
                for part in reading.parts { add(row(name(part), room: room)) }
            }
        }
        if !materials.files.isEmpty, !materials.readings.isEmpty || entry.noteLink != nil { sum += Look.betweenGroups }
        for (place, set) in materials.files.enumerated() {
            let file = NewCoursePlanMaterials.Part(element: set.element, label: entry.name(ofElement: set.element))
            add(set.others.isEmpty ? row(name(file), room: width) : flow([file] + set.others, lines: arrangement.sets[place], room: width))
        }
        return isCertain ? sum : nil
    }

    private func name(_ part: NewCoursePlanMaterials.Part, reserve: CGFloat? = nil) -> NewCoursePlanLine {
        .init(name: part.label, icon: nil, isHomework: entry.elements[part.element].isHomework == true, reserve: reserve ?? block.nameReserve)
    }

    /// Files beside one another: each has the room its name asks for, but one longer than the plan is wide.
    private func flow(_ parts: [NewCoursePlanMaterials.Part], lines: [Int], room: CGFloat) -> CGFloat? {
        var sum: CGFloat = 0, from = 0
        for count in lines {
            let parts = parts[from..<(from + count)]
            from += count
            guard parts.allSatisfy({ Self.isPlain($0.label) }) else { return nil }
            if count > 1 || entry.piece(parts[parts.startIndex]) <= room - Self.slack {
                sum += self.lines.height(.body, 1) + 2 * Look.filePad
            } else {
                // Its row reaches past the words on either side.
                guard let row = row(name(parts[parts.startIndex], reserve: block.pieceReserve), room: room) else { return nil }
                sum += row
            }
        }
        return sum
    }

    /// A material's row, whose words start after the icon.
    private func row(_ line: NewCoursePlanLine, room: CGFloat) -> CGFloat? {
        let room = room - (line.isOnTitleEdge ? 0 : Look.aroundIcon) - line.reserve
        let words = line.words
        guard let count = count(words, longest: line.isHomework ? words + "\u{00A0}\u{00A0}WW" : nil, font: Look.font, room: room, limit: line.limit) else { return nil }
        let total = line.total == nil ? 0 : Look.aboveTotal(ofSeveral: line.totalsSeveral) + lines.height(.body, 1), height = lines.height(line.isSource ? .source : .body, count)
        return height + total + 2 * line.pad
    }

    // MARK: Lines

    /// Text can come out a hair wider on screen than in AppKit.
    private static let slack: CGFloat = 2

    /// How many lines a text takes, or nil when a hair more or less room would change it. `longest`: the text with the
    /// widest mark that may follow it.
    private func count(
        _ text: String, longest: String? = nil, font: NSFont, room: CGFloat, limit: Int? = nil
    ) -> Int? {
        let longest = longest ?? text
        guard Self.isPlain(text) else { return nil }
        let low = room - Self.slack, high = room + Self.slack
        guard low > 0 else { return nil }
        let most = Self.count(longest, font: font, width: low, limit: limit ?? .max)
        return most == 1 || most == Self.count(text, font: font, width: high, limit: limit ?? .max) ? most : nil
    }

    private static func count(_ text: String, font: NSFont, width: CGFloat, limit: Int) -> Int {
        var count = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            // The widest letter `isPlain` lets through is 1.56 times as wide as its type is high.
            if CGFloat(line.utf16.count) * font.pointSize * 1.7 <= width { count += 1 } else {
                let string = NSAttributedString(string: String(line), attributes: [.font: font])
                let setter = typesetter(for: string)
                var start = 0
                while start < string.length, count < limit {
                    start += max(CTTypesetterSuggestLineBreak(setter, start, width), 1)
                    count += 1
                }
            }
            if count >= limit { return limit }
        }
        return count
    }

    /// The same texts are counted at every step of a resize, and most of that went to preparing them.
    private static let typesetters = {
        let cache = NSCache<NSAttributedString, CTTypesetter>()
        cache.countLimit = 256
        return cache
    }()

    private static func typesetter(for string: NSAttributedString) -> CTTypesetter {
        if let made = typesetters.object(forKey: string) { return made }
        let setter = CTTypesetterCreateWithAttributedString(string)
        typesetters.setObject(setter, forKey: string)
        return setter
    }

    /// Letters the system's own font draws, which all stand on lines of one height: Latin, Greek and Cyrillic, with the
    /// usual punctuation. An emoji, combining mark or another script brings a font, and a height, of its own.
    static func isPlain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            switch $0.value {
            case 0x0A, 0x20...0x7E, 0xA0...0xAC, 0xAE...0x24F, 0x370...0x52F, 0x1E00...0x1EFF,
                 0x2010...0x2015, 0x2018...0x201E, 0x2022, 0x2026, 0x202F, 0x2060, 0x20AC: true
            default: false
            }
        }
    }

    /// What lines of each kind of text take, laid out once by SwiftUI in the list's own type and language.
    @MainActor final class Lines {
        enum Kind: Hashable {
            case title(strong: Bool)
            case body
            case source
        }

        private struct Key: Hashable {
            var kind: Kind
            var count: Int
        }

        private struct Setting: Hashable {
            var typeSize: DynamicTypeSize
            var locale: Locale
            var scale: CGFloat
        }

        private static var latest: (setting: Setting, lines: Lines)?

        /// Kept for the latest type size, language and screen scale only.
        static func shared(typeSize: DynamicTypeSize, locale: Locale, scale: CGFloat) -> Lines {
            let setting = Setting(typeSize: typeSize, locale: locale, scale: scale)
            if let latest, latest.setting == setting { return latest.lines }
            let lines = Lines(setting)
            latest = (setting, lines)
            return lines
        }

        private let setting: Setting
        private var known: [Key: CGFloat] = [:]
        var scale: CGFloat { setting.scale }

        private init(_ setting: Setting) { self.setting = setting }

        /// From the third line on, each adds the same.
        func height(_ kind: Kind, _ count: Int) -> CGFloat {
            guard count > 3 else { return measured(kind, count) }
            let three = measured(kind, 3)
            return three + CGFloat(count - 3) * (three - measured(kind, 2))
        }

        private func measured(_ kind: Kind, _ count: Int) -> CGFloat {
            let key = Key(kind: kind, count: count)
            if let height = known[key] { return height }
            let text = Array(repeating: "Ag", count: count).joined(separator: "\n")
            let sample = Magnified { view(kind, text: text).frame(width: 400, alignment: .leading) }
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.dynamicTypeSize, setting.typeSize)
                .environment(\.locale, setting.locale)
                .environment(\.displayScale, setting.scale)
            let height = NSHostingView(rootView: sample).fittingSize.height / Magnified.times
            known[key] = height
            return height
        }

        /// A hosting view gives its size in whole pixels, and a plan adds its parts up before it is rounded: this one says it
        /// is many times as high, so that the fraction comes through.
        private struct Magnified: Layout {
            static let times: CGFloat = 64

            func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
                let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
                return CGSize(width: size.width, height: size.height * Self.times)
            }

            func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
                subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
            }
        }

        @ViewBuilder private func view(_ kind: Kind, text: String) -> some View {
            switch kind {
            case .title(let strong):
                Text(verbatim: text).font(.system(size: NewCoursePlanLook.titleSize, weight: strong ? .semibold : .medium))
                    .lineSpacing(2).padding(.vertical, 1)
            case .body: Text(verbatim: text).font(.system(size: TypeScale.control))
            case .source: Text(verbatim: text).font(.system(size: TypeScale.control)).lineSpacing(NewCoursePlanLook.sourceSpacing)
            }
        }
    }
}
