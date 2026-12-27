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
    let model: AppModel

    private var entry: NewCoursePlanEntry { block.entry }

    var value: CGFloat? {
        guard let title, let time, let description, let materials else { return nil }
        return Self.wholePixels(title + time + description + materials, scale: lines.scale)
    }

    /// The room a plan of this height gets. A title beside its buttons can end on half a point, which a screen of scale 1
    /// does not have: AppKit then rounded the plan's view by where it stood, half of them to a point less than was drawn.
    nonisolated static func wholePixels(_ height: CGFloat, scale: CGFloat) -> CGFloat {
        // Less a hair, or what adding leaves behind the last digit would take a pixel of its own.
        (height * scale - 0.01).rounded(.up) / scale
    }

    private var title: CGFloat? {
        let buttons = CGFloat(block.titleButtons) * (Size.controlSmall + block.titleGap)
        let size = block.titleSize
        return count(entry.displayTitle, font: .systemFont(ofSize: size, weight: block.isTitleStrong ? .semibold : .medium), less: buttons)
            .map { lines.height(.title(size: size, strong: block.isTitleStrong, buttons: block.titleButtons, gap: block.titleGap), $0) }
    }

    private var time: CGFloat? {
        let time = entry.when
        guard !time.line.isEmpty, !(block.showsSpine && time.time == nil) else { return 0 }
        guard let count = count(block.showsSpine ? time.time ?? "" : time.line,
                                font: .monospacedDigitSystemFont(ofSize: TypeScale.caption, weight: .regular)),
              count == 1 || !block.isNarrow else { return nil }
        return Space.s4 + lines.height(.caption, count)
    }

    private var description: CGFloat? {
        let text = entry.descriptionText
        guard !text.isEmpty else { return 0 }
        guard isExpanded || entry.revealsDescription else {
            return Self.isPlain(text) ? Space.s4 + lines.height(.foldedDescription, 1) : nil
        }
        let font = NewUITokens.nativeFont(.body)
        if !text.contains(where: \.isNewline) {
            let wide = Self.width(text, font)
            if wide <= NewUITokens.proseMeasure {
                // It may stand on one line of the plan's own width; see `NewCourseDescription.fitsOneLineAtMost`.
                if wide <= width - Self.slack, Self.isPlain(text) {
                    return Space.s4 + NewCourseDescription.rowHeight
                }
                guard wide > width + Self.slack else { return nil }
            }
        }
        let folds = !entry.revealsDescription && block.slot != nil
        let insets = (folds ? NewCourseDescription.textLeading : Space.rowInset) + Space.rowInset
        return count(text, font: font, less: insets - 2 * Space.rowInset, atMost: NewUITokens.proseMeasure)
            .map { Space.s4 + lines.height(.openDescription(folds: folds), $0) }
    }

    private var materials: CGFloat? {
        if entry.elements.isEmpty, entry.noteLink == nil, entry.readings.isEmpty {
            guard entry.showsEmptyLine else { return 0 }
            return count(String(localized: "No materials posted."), font: NewUITokens.nativeFont(.body)).map { Space.s8 + lines.height(.body, $0) }
        }
        var sum = Space.s8
        func add(_ height: CGFloat?) -> Bool {
            guard let height else { return false }
            sum += height
            return true
        }
        if entry.noteLink != nil, !add(row(String(localized: "Open link"), limit: block.fileLines)) { return nil }
        for (index, reading) in entry.readings.enumerated() {
            if reading.isLabel {
                let height = count(reading.title, font: NewUITokens.nativeFont(.body)).map {
                    (index == 0 ? 0 : Space.s8) + lines.height(.body, $0) + Space.s2
                }
                guard add(height) else { return nil }
            } else if !add(row(reading.title, limit: nil)) { return nil }
        }
        for element in entry.elements where !add(file(element)) { return nil }
        return sum
    }

    /// A link's or reading's row: a name beside an icon.
    private func row(_ name: String, limit: Int?, longest: String? = nil, less: CGFloat = 0) -> CGFloat? {
        count(name, longest: longest, font: NewUITokens.nativeFont(.body), less: NewCourseMaterialLabel.aroundName + less - 2 * Space.rowInset, limit: limit)
            .map { lines.height(.row, $0) }
    }

    private func file(_ element: PlanPreview.Element) -> CGFloat? {
        let resource = Resource(planElement: element, courseId: block.course.courseId)
        let room = NewCourseFileRow.Room(resource.id, model: model)
        // Whether a saved file is still there takes a look at the disk, and a download's wheel comes and goes.
        guard !room.isSaved, !room.isSaving, !room.isDownloading else { return nil }
        let file = NewCourseFile(resource: resource, element: element)
        let name = NewCourseFileRow.title(of: file, resource, isSaved: false)
        let hasSave = element.isResource != false && NewFileSaveActions.isOffered(for: resource, isSaved: false, model: model)
        return row(name, limit: block.fileLines, longest: file.isHomework ? name + "\u{00A0}\u{00A0}WW" : nil,
                   less: hasSave ? NewFileSaveActions.width : 0)
    }

    // MARK: Lines

    /// Text can come out a hair wider on screen than in AppKit.
    private static let slack: CGFloat = 2

    /// How many lines a text takes, or nil when a hair more or less room would change it. `longest`: the text with the
    /// widest mark that may follow it.
    private func count(
        _ text: String, longest: String? = nil, font: NSFont, less: CGFloat = 0, atMost: CGFloat = .infinity, limit: Int? = nil
    ) -> Int? {
        let longest = longest ?? text
        guard Self.isPlain(text) else { return nil }
        let room = min(width - less, atMost)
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

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Letters the system's own font draws, which all stand on lines of one height: Latin, Greek and Cyrillic, with the
    /// usual punctuation. An emoji, combining mark or another script brings a font, and a height, of its own.
    static func isPlain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            switch $0.value {
            case 0x0A, 0x20...0x7E, 0xA0...0xAC, 0xAE...0x24F, 0x370...0x52F, 0x1E00...0x1EFF,
                 0x2010...0x2015, 0x2018...0x201E, 0x2022, 0x2026, 0x202F, 0x20AC: true
            default: false
            }
        }
    }

    /// What lines of each kind of text take, laid out once by SwiftUI in the list's own type and language.
    @MainActor final class Lines {
        enum Kind: Hashable {
            case title(size: CGFloat, strong: Bool, buttons: Int, gap: CGFloat)
            case caption, body, row, foldedDescription
            case openDescription(folds: Bool)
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
            case .title(let size, let strong, let buttons, let gap):
                HStack(alignment: .firstTextBaseline, spacing: gap) {
                    Text(verbatim: text).font(.system(size: size, weight: strong ? .semibold : .medium))
                    NewCoursePlanBlock.ButtonRoom(count: buttons, gap: gap)
                }
            case .caption: Text(verbatim: text).font(NewUITokens.font(.caption)).monospacedDigit()
            case .body: Text(verbatim: text).font(NewUITokens.font(.body))
            case .row: NewCourseMaterialLabel(title: text, symbol: Symbol.course, tint: .primary, titleLines: nil)
            case .foldedDescription, .openDescription:
                NewCourseDescription(
                    planID: 0, text: text, ink: .primary, strongInk: .primary, isOpen: kind != .foldedDescription, hover: nil,
                    toggle: kind == .openDescription(folds: false) ? nil : {}
                )
            }
        }
    }
}
