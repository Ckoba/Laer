import AppKit
import SwiftUI

/// Prose that ends on a whole word where it is cut: SwiftUI cuts between any two letters, which left stray ones before
/// the "…". The font comes from around it; `native` is the same one, to measure by.
struct WholeWordText: View {
    let text: String
    let native: NSFont
    var lines = 1
    @State private var width: CGFloat?

    var body: some View {
        Text(verbatim: width.map { Self.cut(text, font: native, width: $0, lines: lines) } ?? text)
            .lineLimit(lines)
            .accessibilityLabel(text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The text if it fits `lines` lines, else as many whole words as do, and "…".
    static func cut(_ text: String, font: NSFont, width: CGFloat, lines: Int = 1) -> String {
        // Text can come out a hair wider on screen than in AppKit.
        let room = width - 2, end = "…"
        guard room > 0, lines > 0 else { return text }
        // No line holds more letters than this, and a post can be pages long.
        let most = Int(room / font.pointSize * 6) * lines
        let head = text.count > most ? String(text.prefix(most)) : text
        let string = NSAttributedString(string: head, attributes: [.font: font])
        let setter = CTTypesetterCreateWithAttributedString(string)
        var start = 0
        for _ in 1..<lines where start < string.length { start += max(CTTypesetterSuggestLineBreak(setter, start, room), 1) }
        guard start < string.length, start + CTTypesetterSuggestLineBreak(setter, start, room) < string.length else { return text }
        let mark = NSAttributedString(string: end, attributes: [.font: font]).size().width
        guard room > mark else { return text }
        let last = CTTypesetterSuggestLineBreak(setter, start, room - mark)
        var kept = (head as NSString).substring(to: start + last)
        // "markets -…" and four dots in a row read as slips.
        while let final = kept.last, final.isWhitespace || "-–—,;:.".contains(final) { kept.removeLast() }
        return kept + end
    }
}

/// A name in the room its line leaves it, no wider than itself, that ends on a whole word where it is cut. A word too long
/// for the room is cut inside. `drawn` draws what fits and says the whole name to VoiceOver where nothing around it does.
/// Font comes from around it; `native` is the same font, to measure by.
struct WholeWordName<Drawn: View>: View {
    let name: String
    let native: NSFont
    /// What stands before the name on its line and is never cut.
    var lead = ""
    var lines = 1
    var reservesSpace = false
    var alignment = Alignment.topLeading
    @ViewBuilder let drawn: (String) -> Drawn

    var body: some View {
        // The whole name takes the room and the baseline, so what is cut never decides how much there is to cut it to.
        Text(verbatim: lead + name)
            .lineLimit(lines, reservesSpace: reservesSpace)
            .hidden()
            .frame(maxWidth: WholeWordText.whole(lead + name, font: native), alignment: alignment)
            .overlay {
                GeometryReader { room in
                    drawn(WholeWordText.fit(name, lead: lead, font: native, width: room.size.width, lines: lines))
                        .lineLimit(lines, reservesSpace: reservesSpace)
                        .frame(width: room.size.width, height: room.size.height, alignment: alignment)
                }
            }
    }
}

@MainActor extension WholeWordText {
    /// The width of a whole text on one line.
    static func whole(_ text: String, font: NSFont) -> CGFloat { ceil(NewCoursePlanWidth.of(text, font)) + 1 }

    /// The name as it is where it fits, which takes no more than its kept width to tell; else cut.
    static func fit(_ name: String, lead: String = "", font: NSFont, width: CGFloat, lines: Int = 1) -> String {
        guard width < whole(lead + name, font: font) else { return name }
        let room = width - (lead.isEmpty ? 0 : NewCoursePlanWidth.of(lead, font)), words = cut(name, font: font, width: room, lines: lines)
        // "Marine…" can be two courses. Where a long word would leave much of a line empty, some of its letters say which.
        guard lines == 1, NewCoursePlanWidth.of(words, font) < room * 0.6 else { return words }
        let letters = CTTypesetterSuggestClusterBreak(
            CTTypesetterCreateWithAttributedString(NSAttributedString(string: name, attributes: [.font: font])), 0,
            room - 2 - NewCoursePlanWidth.of("…", font)
        )
        let kept = (name as NSString).substring(to: letters)
        return kept.count > words.count + 3 ? kept.trimmingCharacters(in: .whitespaces) + "…" : words
    }
}
