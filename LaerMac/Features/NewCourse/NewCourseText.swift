import Foundation
import LaerCore

/// Plain text rules for the redesigned Course screens: titles as the teacher wrote them, and the
/// one search rule Plans and Resources share (a query word matches at the start of a word).
enum NewCourseText {
    /// A title keeps its own words and line breaks; only stray whitespace goes: each line is
    /// trimmed, runs of spaces collapse, and empty lines drop. Empty when nothing is left.
    static func cleanTitle(_ raw: String?) -> String {
        (raw ?? "").split(whereSeparator: \.isNewline)
            .map { collapsingSpaces(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// The cleaned title on one line, for the ticks' preview and accessibility labels.
    static func oneLine(_ raw: String?) -> String {
        cleanTitle(raw).replacingOccurrences(of: "\n", with: " ")
    }

    /// "CANCELED", "Cancelled …": a title the teacher marked as cancelled. Only dims the title.
    static func isCancelled(_ cleanTitle: String) -> Bool {
        cleanTitle.range(of: #"^cancel+ed\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The query's words, folded the way text is, so case and accents never matter. Marks around a word are not part of
    /// it, so a pasted citation is found.
    static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: marks) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static let marks = CharacterSet(charactersIn: "()[]{}\"'“”‘’«»,.;:?!")

    /// True when every query word starts a word of `text` (`NewCourseSearchText`). Web addresses are not searchable text.
    /// An empty word list matches everything.
    static func matches(_ text: String, words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let text = NewCourseSearchText.of(text)
        return words.allSatisfy { text.holds(NewCourseSearchText.word($0)) }
    }

    /// The same for a text in several lines, where the words may stand apart. A number belongs to the word before it:
    /// "session 9" is not the fourth session with nine pages to read.
    static func matches(_ lines: [String], words: [String]) -> Bool {
        guard matches(lines.joined(separator: "\n"), words: words) else { return false }
        return zip(words, words.dropFirst()).allSatisfy { word, number in
            guard number.count < 3, Int(number) != nil, Int(word) == nil else { return true }
            let (named, count) = (NewCourseSearchText.word(word), NewCourseSearchText.word(number))
            return lines.contains { NewCourseSearchText.of($0).holds(named, numbered: count) }
        }
    }

    static func fold(_ text: String) -> String { TextFold.fold(text) }

    private static func collapsingSpaces(_ line: String) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
