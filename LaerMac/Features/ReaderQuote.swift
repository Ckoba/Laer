import AppKit
import PDFKit

struct ReaderQuote {
    static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    let plainText: String
    let markdown: String

    /// `labels` are the document's printed page labels for the first and last page, when it has them.
    init?(text: String, title: String, pages: ClosedRange<Int>, labels: (first: String, last: String)? = nil, course: String?) {
        let quote = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return nil }

        let first = labels?.first ?? pages.lowerBound.formatted()
        let last = labels?.last ?? pages.upperBound.formatted()
        let page = first == last
            ? String(localized: "p. \(first)") : String(localized: "pp. \(first)–\(last)")
        let file = Self.singleLine(title)
        let course = course.map(Self.singleLine) ?? ""
        let citation = course.isEmpty ? "\(file), \(page)" : "\(file), \(page) · \(course)"
        plainText = "\(quote)\n\n— \(citation)"
        let block = quote.components(separatedBy: "\n").map { line in
            line.isEmpty ? ">" : "> \(Self.escapeMarkdown(line))"
        }.joined(separator: "\n")
        markdown = "\(block)\n\n— \(Self.escapeMarkdown(citation))"
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func escapeMarkdown(_ text: String) -> String {
        let punctuation: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "#", "~", "|"]
        return text.reduce(into: "") { result, character in
            if punctuation.contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}

extension PDFController {
    func copyQuote(title: String, course: String?, to pasteboard: NSPasteboard) -> Bool {
        guard let document = view.document, document.allowsCopying, let selection = view.currentSelection,
              let text = selection.string else { return false }
        let pages = selection.pages.map { document.index(for: $0) }.filter { (0..<document.pageCount).contains($0) }
        func label(_ index: Int) -> String? {
            guard let label = document.page(at: index)?.label, !label.isEmpty else { return nil }
            return label
        }
        guard let first = pages.min(), let last = pages.max() else { return false }
        var labels: (String, String)?
        if let firstLabel = label(first), let lastLabel = label(last) { labels = (firstLabel, lastLabel) }
        guard let quote = ReaderQuote(text: text, title: title, pages: (first + 1)...(last + 1),
                                      labels: labels, course: course) else {
            return false
        }
        let item = NSPasteboardItem()
        item.setString(quote.plainText, forType: .string)
        item.setString(quote.markdown, forType: ReaderQuote.markdownType)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
