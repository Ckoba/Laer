import Foundation

extension CourseUpdate {
    /// The update's sentence without the course it happened in, for rows that already show the course.
    /// The website writes "Name updated file.pdf in Course, autumn 26. City." in the user's language;
    /// the course title and the word joining it ("in", "i", "im") are dropped only when they end the
    /// sentence together, so a file named like the course, or a sentence in any other shape, stays as it is.
    public func text(withoutCourse names: [String]) -> String {
        let text = displayText
        let collapsed = Self.collapsingSpaces(text)
        let sentence = Self.trimmingEnd(collapsed)
        let candidates = names.map { Self.trimmingEnd(Self.collapsingSpaces($0)) }
            .filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }
        guard let range = candidates.lazy.compactMap({
            sentence.range(of: $0, options: [.anchored, .backwards, .caseInsensitive])
        }).first else { return text }
        let before = sentence[..<range.lowerBound]
        guard before.last == " ", let space = before.dropLast().lastIndex(of: " "),
              Self.joiningWords.contains(String(before[before.index(after: space)...].dropLast()))
        else { return text }
        let rest = Self.trimmingEnd(String(before[..<space]))
        return rest.count >= 3 ? rest : text
    }

    /// Whether the sentence already names its author, so a row need not repeat the name.
    public var textNamesAuthor: Bool {
        leadingAuthorRange(in: Self.collapsingSpaces(displayText)) != nil
    }

    /// The sentence after its author's name, for rows that show the name beside it:
    /// "Ada updated notes.pdf" reads "**Ada** updated notes.pdf". Unchanged when it does not start with the name.
    public func droppingAuthor(from sentence: String) -> String {
        let collapsed = Self.collapsingSpaces(sentence)
        guard let range = leadingAuthorRange(in: collapsed) else { return sentence }
        let rest = collapsed[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? sentence : rest
    }

    private func leadingAuthorRange(in sentence: String) -> Range<String.Index>? {
        guard let name = publishedBy?.fullName?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
              let range = sentence.range(of: name, options: [.anchored, .caseInsensitive]),
              // The whole name only: "Ada Lovelace" doesn't start "Ada Lovelace-Smith".
              range.upperBound == sentence.endIndex || sentence[range.upperBound] == " " else { return nil }
        return range
    }

    /// The words itslearning puts before the course at the end of an update, across its languages.
    private static let joiningWords: Set<String> = ["in", "i", "im", "en", "em", "dans", "på"]

    private static func collapsingSpaces(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func trimmingEnd(_ text: String) -> String {
        var text = Substring(text)
        while let last = text.last, last.isWhitespace || ".,;:".contains(last) { text = text.dropLast() }
        return String(text)
    }
}
