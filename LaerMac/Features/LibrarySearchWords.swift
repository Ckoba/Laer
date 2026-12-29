import Foundation

/// What to look for in a library, out of a reading as the teacher wrote it: the first author and the title. A
/// catalogue wants every word it is given, so pages, chapters, journals and publishers only hide the work.
enum LibrarySearchWords {
    static func words(in line: String) -> String {
        // "1." or "[1]" in front only counts the readings.
        let reference = line.replacing(/^\W*\d{1,2}[.)\]]\s+/, with: "")
        guard let year = reference.firstMatch(of: /\b((?:1[5-9]|20)\d{2})[a-z]?\b/) else {
            return plain(upToLocator(reference))
        }
        var before = String(reference[..<year.range.lowerBound])
        // "Optional readings: Author (2020)": the label is not a name. It may also be "Author: Title (2020)".
        let label = before.prefixMatch(of: /\W*\p{L}+(?: \p{Ll}+)*:/)
        if let label { before.removeSubrange(label.range) }
        let rest = reference[year.range.upperBound...]
        let title = title(in: rest)
        // "Author (2020), ch. 3" names no title. "Author (1949). 1984." does: a year alone in the title's place, or a number in quotes.
        let isNumber = rest.prefixMatch(of: /(?:[^()]*\))?(?:\s*\.\s+\d{4}(?:\.(?!\d)|\s*$)|[\s.,:]*[“”„"«»‘']\d+[“”"«»’'])/) != nil
        guard isNumber || title.contains(where: \.isLetter) else { return plain(before + " " + year.output.1) }
        // What is no list of names is an institution, or "Title (2020). Publisher": every word of it counts.
        return plain((label == nil && areNames(before) ? firstAuthor(in: before) : before) + " " + title)
    }

    private static func title(in rest: Substring) -> String {
        // The rest of a date, as in "(2021, March 3)" or "(1984/2010)", goes with the year.
        let undated = rest.prefixMatch(of: /[^()]*\)/).map { rest[$0.range.upperBound...] } ?? rest
        let text = undated.drop { !$0.isLetter && !$0.isNumber && !"‘'“”„\"«»".contains($0) }
        if let quoted = text.prefixMatch(of: /[“”„"«»](.+?)[“”"«»]/) { return String(quoted.output.1) }
        if let quoted = text.prefixMatch(of: /[‘'](.+?)[’'](?![\p{L}\p{N}])/) { return String(quoted.output.1) }
        let title = upToLocator(" " + text)
        guard let end = title.firstMatch(of: /([\p{L}\p{N}’”"»)]{2})\.\s|[?!]\s+(?=\p{Lu})/) else { return title }
        return String(title[..<(end.output.1?.endIndex ?? end.range.lowerBound)])
    }

    /// Up to the pages, chapter, volume or address, which end a reference.
    private static func upToLocator(_ text: String) -> String {
        let locator = /(?i)[\s,;:.(]+(?:only\s+)?(?:pp?|pages?|ss?|sid|sider?|sidor|ch|chs|chap|chapters?|kap|kapitel|kapitler|vol|nr|no|blz)(?:\.\s*|\s+)\d|[,;(]\s*\d|\s\d+\s*\(\d|\s*\(?(?:https?:|www\b)|(?:\s*\([^()]*\))+\s*$/
        guard let end = text.firstMatch(of: locator) else { return text }
        return String(text[..<end.range.lowerBound])
    }

    private static func firstAuthor(in names: String) -> String {
        guard let end = names.firstMatch(of: /(?i)[,;&]|\s(?:and|et|og|och|und|en|w|med|with)\b/) else { return names }
        return String(names[..<end.range.lowerBound])
    }

    /// Names are capitalised but for the words between them. A title has other small words.
    private static func areNames(_ text: String) -> Bool {
        let small: Set = ["and", "et", "al", "og", "och", "und", "en", "med", "with", "m", "fl", "w", "eds", "ed", "red",
                          "de", "del", "der", "den", "van", "von", "di", "da", "la", "le", "af", "av"]
        let words = text.split { !$0.isLetter }
        // In "Author, A. Title" the title follows the initials with no sign between.
        return !words.isEmpty && !text.contains(/:|,\s*(?:\p{Lu}\.\s*)+\p{Lu}\p{L}/) && words.allSatisfy { $0.first?.isLowercase == false || small.contains(String($0)) }
    }

    /// Words with a space between. Signs that a catalogue may read as part of its own query language go, and so do initials.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\bet al\b|\b\p{Lu}\.(?!\p{N})|[^\p{L}\p{M}\p{N}\-'’&+./#]|\.(?!\p{N})|(?<!\p{L})['’]|['’](?!\p{L})"#,
                                  with: " ", options: .regularExpression)
            .split(separator: " ")
            .filter { $0 != "-" }
            .joined(separator: " ")
    }
}
