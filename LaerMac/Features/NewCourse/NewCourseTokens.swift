import SwiftUI

/// What kind of thing a file row is, which picks its icon and the one restrained hue it may take.
enum NewCourseFileKind: Equatable {
    case folder, link, slides, sheet, video, pdf, document, page, other

    init(fileName: String, isFolder: Bool = false, isLink: Bool = false) {
        if isFolder { self = .folder; return }
        if isLink { self = .link; return }
        switch (fileName as NSString).pathExtension.lowercased() {
        case "ppt", "pptx", "key", "odp": self = .slides
        case "xls", "xlsx", "csv", "numbers", "ods": self = .sheet
        case "mp4", "mov", "m4v", "mkv", "webm", "avi": self = .video
        case "pdf": self = .pdf
        case "doc", "docx", "pages", "odt", "rtf", "txt", "md": self = .document
        case "": self = .page
        default: self = .other
        }
    }

    /// The shared file-kind icon, so Course matches Home, Calendar and Search.
    var symbol: String { Symbol.file(for: self) }
}

/// Colour for the Course screens (owner, 7 Dec 2026): Finder-blue folders and a few file-kind hues (blue folders and links, amber slides, green sheets, indigo video, teal PDFs, blue-violet documents, purple pages),
/// where they pass contrast; the course hue stays on graphics. Hex values
/// are OKLCH-derived and checked in `NewUITokenContrastTests`.
extension NewUITokens {
    private var courseDark: Bool { scheme == .dark }

    private func hex(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    /// The icon colour of a kind. Past plans use quieter hues.
    func courseKindColor(_ kind: NewCourseFileKind, past: Bool = false) -> Color {
        switch kind {
        case .folder, .link:
            return hex(courseDark ? (past ? 0x668EB0 : 0x69AFE8) : (past ? 0x4D799E : 0x237AB8))
        case .slides:
            return hex(courseDark ? (past ? 0xAC8760 : 0xE1A35C) : (past ? 0x93673E : 0xA7610C))
        case .sheet:
            return hex(courseDark ? (past ? 0x709B7B : 0x76C28B) : (past ? 0x4F7E5C : 0x33844F))
        case .video:
            return hex(courseDark ? (past ? 0x7F85B2 : 0x97A1EC) : (past ? 0x61679A : 0x5C62B2))
        case .pdf:
            return hex(courseDark ? (past ? 0x6FA9AE : 0x4DC3CC) : (past ? 0x4B7F84 : 0x0E7C86))
        case .document:
            return hex(courseDark ? (past ? 0x8393C6 : 0x8AA2F0) : (past ? 0x5A6FA8 : 0x4263C9))
        case .page:
            return hex(courseDark ? (past ? 0xA194C0 : 0xB898E6) : (past ? 0x7B6A9A : 0x7F58B5))
        case .other:
            return past ? coursePastFile : muted
        }
    }

    /// Deadline text stays legible when the row has a hover, press or focus fill.
    var courseOverdue: Color { hex(courseDark ? 0xFF9B90 : 0xA31D1D) }
    /// A mark drawn on a solid `courseOverdue` disc, such as the error badge: white on the deep light-mode red,
    /// near-black on the pale dark-mode red (white there is about 2:1; this is about 8:1).
    var courseOverdueMark: Color { courseDark ? hex(0x1E1E1E) : .white }

    /// The next plan's card in Plans: its hairline draws the edge, and one small shadow lifts it a little off the page.
    @ViewBuilder var planCard: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.popover, style: .continuous)
        shape.fill(courseDark ? hex(0x2A2A2D) : card)
            .shadow(color: .black.opacity(courseDark ? 0.24 : 0.05), radius: 5, y: 2)
            .overlay { shape.strokeBorder(increaseContrast ? glassHairline : (courseDark ? Color.white : .black).opacity(0.10), lineWidth: 0.5) }
    }

    /// Between two plans.
    var planLine: Color { increaseContrast ? hairline : (courseDark ? Color.white : .black).opacity(0.12) }
    /// A plan off screen in the tick rail: those in view and the next one are the map, the rest a trace.
    var railTick: Color { increaseContrast ? muted : hex(courseDark ? 0x48484C : 0xCDCDD0) }

    var coursePastFile: Color { hex(courseDark ? 0x9A9AA2 : 0x5A5A60) }
    var coursePastMuted: Color { increaseContrast ? hex(courseDark ? 0x9E9EA6 : 0x525258) : hex(courseDark ? 0x8C8C94 : 0x68686E) }
    /// Behind what a search found.
    var courseMark: Color { courseDark ? .white.opacity(0.24) : .black.opacity(0.22) }

    /// The text with what a search found marked, by its places in UTF-16.
    func marking(_ places: [Range<Int>]?, in text: String) -> AttributedString { marking(places, in: AttributedString(text)) }

    func marking(_ places: [Range<Int>]?, in text: AttributedString) -> AttributedString {
        guard let places, !places.isEmpty else { return text }
        var text = text
        let words = String(text.characters)
        for place in places {
            let from = String.Index(utf16Offset: place.lowerBound, in: words), to = String.Index(utf16Offset: place.upperBound, in: words)
            guard let start = AttributedString.Index(from, within: text), let end = AttributedString.Index(to, within: text), start < end else { continue }
            text[start..<end].backgroundColor = courseMark
            // Quiet words would be hard to read on it.
            text[start..<end].foregroundColor = self.text
        }
        return text
    }
}
