import Foundation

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

    /// The cleaned title on one line, for the overview and accessibility labels.
    static func oneLine(_ raw: String?) -> String {
        cleanTitle(raw).replacingOccurrences(of: "\n", with: " ")
    }

    /// "CANCELED", "Cancelled …": a title the teacher marked as cancelled. Only dims the title.
    static func isCancelled(_ cleanTitle: String) -> Bool {
        cleanTitle.range(of: #"^cancel+ed\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The query's words, folded the way text is, so case and accents never matter.
    static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// True when every query word starts a word of `text`. Web addresses are not searchable text.
    /// An empty word list matches everything.
    static func matches(_ text: String, words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let searchable = fold(text).replacingOccurrences(
            of: #"(?:https?://|www\.)\S+"#, with: " ", options: .regularExpression
        )
        let starts = wordStarts(in: searchable)
        return words.allSatisfy { word in
            starts.contains { start in
                let rest = searchable[start...]
                // "Exam" and "example" share four letters but are different terms.
                if word == "exam", rest.hasPrefix("example") { return false }
                return rest.hasPrefix(word)
            }
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func wordStarts(in text: String) -> [String.Index] {
        var starts: [String.Index] = []
        var previousIsWord = false
        for index in text.indices {
            let character = text[index]
            let isWord = character.isLetter || character.isNumber
            if isWord, !previousIsWord { starts.append(index) }
            previousIsWord = isWord
        }
        return starts
    }

    private static func collapsingSpaces(_ line: String) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
