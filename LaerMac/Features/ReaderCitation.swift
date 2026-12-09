import Foundation
import LaerCore
import PDFKit

/// A citation stays part of the slide's text until it identifies exactly one attached reading.
nonisolated struct ReaderCitation: Equatable, Sendable {
    let label: String
    let range: NSRange
    let page: Int
    let reading: Resource

    private static let author = #"([\p{L}][\p{L}\p{M}'’\-]*)"#
    private static let locator = #"([0-9]{4})\h*,\h*p\.\h*([1-9][0-9]{0,5})\h*\)"#
    private static let pattern = try? NSRegularExpression(
        pattern: #"(?:(?<![\p{L}\p{M}\p{N}'’\-])"# + author + #"\h*\(\h*"# + locator
            + #"|\(\h*"# + author + #"\h*,\h*"# + locator + #")(?:\h*[,:]?\h*[“"]([^”"\r\n]{3,160})[”"])?"#,
        options: .caseInsensitive
    )
    private static let precedingAuthor = try? NSRegularExpression(
        pattern: #"(?:\b(?:and|et|og|und|y)\h+|[&]\h*)$"#, options: .caseInsensitive
    )

    static func links(in text: String, among resources: [Resource]) -> [Self] {
        let pdfs = resources.filter { ($0.title as NSString).pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty, let pattern else { return [] }
        let candidates = pdfs.map { ($0, words(($0.title as NSString).deletingPathExtension)) }
        let source = text as NSString

        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            func capture(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : source.substring(with: range)
            }

            let narrative = capture(1) != nil
            let offset = narrative ? 1 : 4
            guard let author = capture(offset), let year = capture(offset + 1),
                  let page = capture(offset + 2).flatMap(Int.init) else { return nil }
            if narrative {
                let prefixRange = NSRange(location: max(0, match.range.location - 12),
                                          length: min(12, match.range.location))
                if precedingAuthor?.firstMatch(in: text, range: prefixRange) != nil { return nil }
            }

            let authorWords = words(author)
            let quotedTitle = capture(7)
            let titleWords = quotedTitle.map(words) ?? []
            if quotedTitle != nil, titleWords.isEmpty { return nil }
            let matches = candidates.filter { _, name in
                contains(authorWords, in: name) && name.contains(Substring(year))
                    && (titleWords.isEmpty || contains(titleWords, in: name))
            }
            guard matches.count == 1, let reading = matches.first?.0 else { return nil }
            return Self(label: source.substring(with: match.range), range: match.range, page: page, reading: reading)
        }
    }

    /// Page labels let numbered excerpts open at their printed page. With no labels, use the PDF page number.
    static func pageIndex(for page: Int, in document: PDFDocument) -> Int? {
        let wanted = String(page)
        var hasCustomLabels = false
        var match: Int?
        for index in 0..<document.pageCount {
            guard let label = document.page(at: index)?.label else { continue }
            hasCustomLabels = hasCustomLabels || label != String(index + 1)
            if label == wanted {
                guard match == nil else { return nil }
                match = index
            }
        }
        if let match { return match }
        guard !hasCustomLabels, page > 0, page <= document.pageCount else { return nil }
        return page - 1
    }

    private static func words(_ text: String) -> [Substring] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }
    }

    private static func contains(_ phrase: [Substring], in words: [Substring]) -> Bool {
        !phrase.isEmpty && words.indices.contains { words[$0...].starts(with: phrase) }
    }
}
