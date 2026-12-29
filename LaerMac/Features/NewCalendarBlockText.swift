import SwiftUI

/// The words in a timed block of Calendar's Day and Week. Its hours grow with the window, so the block fills with
/// what the lecture is: the course's whole name, its time range and room, then the plan's title for as many lines as
/// are left. Home's blocks, all-day chips and blocks under three lines keep the schedule's short form.
struct NewCalendarBlockText: View {
    let title: String
    let time: String
    let compactTime: String
    let room: String?
    let planTitle: String?
    let symbol: String?
    /// The space inside the block's own padding.
    let size: CGSize
    let ink: Color
    let secondary: Color

    /// The least width names are shown at: nine letters or so. Under it ("Mathe…") initials say as much, and every
    /// day of a week has the same width, so one week never mixes the two (the Month council's rule, 16 Dec 2026).
    static let minimumNameWidth: CGFloat = 64
    /// From this width and height the name is drawn at content size, as a row's title is.
    static let roomy = CGSize(width: 110, height: 72)

    /// `text` at the largest of `sizes` where every word fits `width`. A word too long even at the smallest is cut at
    /// its end, since it would otherwise break in the middle without a hyphen.
    static func fit(
        _ text: String, width: CGFloat, sizes: [NewUITokens.TextSize],
        measure: (String, NewUITokens.TextSize) -> CGFloat
    ) -> (text: String, size: NewUITokens.TextSize) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if let size = sizes.first(where: { size in words.allSatisfy { measure($0, size) <= width } }) { return (text, size) }
        let size = sizes[sizes.count - 1]
        let cut = words.map { word -> String in
            guard measure(word, size) > width else { return word }
            var start = word
            while start.count > 1, measure(start + "…", size) > width { start.removeLast() }
            return start + "…"
        }
        return (cut.joined(separator: " "), size)
    }

    private func fit(_ text: String, sizes: [NewUITokens.TextSize], weight: NSFont.Weight) -> (text: String, size: NewUITokens.TextSize) {
        Self.fit(text, width: size.width, sizes: sizes) { word, size in
            ceil((word as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size.rawValue, weight: weight)]).width)
        }
    }

    /// A narrow day sets everything under the name a step smaller, so the name leads and the time clears the edge.
    private var detail: NewUITokens.TextSize { size.width >= Self.roomy.width ? .caption : .micro }

    private var isRoomy: Bool { size.width >= Self.roomy.width && size.height >= Self.roomy.height }

    var body: some View {
        let name = fit(title, sizes: isRoomy ? [.body, .control] : [.caption, .micro], weight: .medium)
        let plan = planTitle.map { fit($0, sizes: isRoomy ? [.control, .caption] : [detail], weight: .regular) }
        let most = isRoomy ? 3 : 4
        ViewThatFits(in: .vertical) {
            if let plan { lines(name, limit: most, plan: plan) }
            lines(name, limit: most, plan: nil)
            lines(name, limit: 2, plan: nil)
            lines(name, limit: 1, plan: nil)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func lines(_ name: (text: String, size: NewUITokens.TextSize), limit: Int, plan: (text: String, size: NewUITokens.TextSize)?) -> some View {
        VStack(alignment: .leading, spacing: isRoomy ? Space.s2 : 1) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: GlyphSize.micro, weight: .medium))
                        .foregroundStyle(secondary)
                        .accessibilityHidden(true)
                }
                Text(name.text)
                    .font(NewUITokens.font(name.size, .medium))
                    .foregroundStyle(ink)
                    .lineLimit(limit)
                    .fixedSize(horizontal: false, vertical: true)
                    .scheduleTextBounds()
            }
            .layoutPriority(1)
            timeAndRoom
                .font(NewUITokens.font(detail))
                .monospacedDigit()
                .foregroundStyle(secondary)
                .layoutPriority(1)
            if let plan {
                let font = NSFont.systemFont(ofSize: plan.size.rawValue)
                GeometryReader { left in
                    let count = max(Int((left.size.height + 1) / Self.lineHeight(font)), 1)
                    Text(verbatim: WholeWordText.cut(plan.text, font: font, width: size.width, lines: count))
                        .font(NewUITokens.font(plan.size))
                        .foregroundStyle(planInk)
                        .lineLimit(count)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scheduleTextBounds()
                }
                // One line is enough to be shown; it takes as many as the block has left.
                .frame(minHeight: 0, idealHeight: Self.lineHeight(font))
                .padding(.top, Space.s2)
            }
        }
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// What the lecture is about, between the course's name and the time and room, whose ink it shared.
    private var planInk: Color {
        let base = NSColor(ink)
        return Color(nsColor: base.blended(withFraction: 0.5, of: NSColor(secondary)) ?? base)
    }

    private var timeAndRoom: some View {
        ViewThatFits(in: .horizontal) {
            if let room, isRoomy {
                HStack(spacing: 9) {
                    clockText(time)
                    NewScheduleRoom(room: room)
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    clockText(time).fixedSize()
                    clockText(compactTime)
                }
                if let room { NewScheduleRoom(room: room) }
            }
        }
    }

    private func clockText(_ time: String) -> some View {
        Text(time)
            .lineLimit(1)
            .frame(height: NewHomeScheduleLayout.lineHeight)
            .scheduleTextBounds()
    }
}
