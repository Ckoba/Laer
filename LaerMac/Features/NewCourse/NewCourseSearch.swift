import Foundation

/// A text as a search reads it: without case, accents and the hyphens inside words, with the place each letter has in
/// the text as written. Kept, as a search asks for the same texts at every letter typed.
final class NewCourseSearchText {
    /// The letters compared, and where in the text (UTF-16) the character of each begins and ends.
    private let letters: [Unicode.Scalar]
    private let from: [Int]
    private let to: [Int]
    /// The letters that begin a word.
    private let starts: [Int]

    /// Takes the place of a web address, which is not text to search, and no phrase runs across it.
    private static let gap: Unicode.Scalar = "\0"
    private static let hyphens: Set<Character> = ["-", "\u{2010}", "\u{2011}"]

    /// A word of a query, as it is looked for: "co-operation" finds "cooperation".
    static func word(_ text: String) -> [Unicode.Scalar] { NewCourseSearchText(text).letters }

    private init(_ text: String) {
        var letters: [Unicode.Scalar] = [], from: [Int] = [], to: [Int] = [], starts: [Int] = []
        let characters = Array(text)
        let addresses = Self.addresses(in: text)
        var place = 0, isInWord = false
        for (index, character) in characters.enumerated() {
            let start = place
            place += character.utf16.count
            if addresses.contains(where: { $0.contains(start) }) {
                letters.append(Self.gap); from.append(start); to.append(place)
                isInWord = false
                continue
            }
            let isDash = Self.hyphens.contains(character) || character == "–"
            if isDash {
                isInWord = false
                // "Co-operation" is also found as one word, and "operation" still begins one.
                if character != "–", index > 0, index + 1 < characters.count, characters[index - 1].isLetter, characters[index + 1].isLetter { continue }
            }
            let isWord = character.isLetter || character.isNumber
            if isWord, !isInWord {
                // "1" does not begin in "7.1".
                let isDecimal = character.isNumber && index > 1 && characters[index - 1] == "." && characters[index - 2].isNumber
                if !isDecimal { starts.append(letters.count) }
            }
            isInWord = isWord
            for letter in (isDash ? "-" : character.isASCII ? character.lowercased() : NewCourseText.fold(String(character))).unicodeScalars {
                letters.append(letter); from.append(start); to.append(place)
            }
        }
        (self.letters, self.from, self.to, self.starts) = (letters, from, to, starts)
    }

    private static func addresses(in text: String) -> [Range<Int>] {
        guard text.range(of: "http", options: .caseInsensitive) != nil || text.range(of: "www.", options: .caseInsensitive) != nil else { return [] }
        var ranges: [Range<Int>] = [], rest = text.startIndex..<text.endIndex
        while let found = text.range(of: #"(?:https?://|www\.)\S+"#, options: [.regularExpression, .caseInsensitive], range: rest) {
            ranges.append(found.lowerBound.utf16Offset(in: text)..<found.upperBound.utf16Offset(in: text))
            rest = found.upperBound..<text.endIndex
        }
        return ranges
    }

    // MARK: Finding

    /// Where a word that begins here ends, or nil when it is another.
    private func end(of word: [Unicode.Scalar], at start: Int) -> Int? {
        if let whole = self.end(ofWordBeginning: word, at: start) { return whole }
        // "Lectures" finds "lecture", as a whole word: "basis" is not "basic". One before a hyphen is whole too.
        guard word.count > 4, word.last == "s", word.dropLast().last != "s" else { return nil }
        let end = start + word.count - 1
        guard end <= letters.count, letters[start..<end].elementsEqual(word.dropLast()),
              end == letters.count || !isWord(end) || starts.contains(end) else { return nil }
        return end
    }

    private func end(ofWordBeginning word: [Unicode.Scalar], at start: Int) -> Int? {
        let end = start + word.count
        guard end <= letters.count, letters[start..<end].elementsEqual(word) else { return nil }
        guard end < letters.count else { return end }
        // "Lecture 1" is not the 10th. A longer number is still being typed: "202" is on its way to a year.
        if word.count < 3, word.allSatisfy(Self.isDigit), Self.isDigit(letters[end]) { return nil }
        // "Exam" and "example" share four letters but are different terms.
        if word.elementsEqual("exam".unicodeScalars), letters[end...].starts(with: "ple".unicodeScalars) { return nil }
        let isPlural = letters[end] == "s" && Self.isLetter(word.last) && (end + 1 == letters.count || !isWord(end + 1))
        return isPlural ? end + 1 : end
    }

    func holds(_ word: [Unicode.Scalar]) -> Bool { starts.contains { end(of: word, at: $0) != nil } }

    /// Whether the number is the word's own: the next one after it ("Session 4: bring 9 pages" is no session 9), one of a
    /// list there ("Sessions 8, 9 and 10"), or the one right before it ("2. exercise").
    func holds(_ word: [Unicode.Scalar], numbered number: [Unicode.Scalar]) -> Bool {
        starts.indices.contains { index in
            guard end(of: word, at: starts[index]) != nil else { return false }
            if index > 0, end(of: number, at: starts[index - 1]) != nil { return true }
            var previous: Int?
            for start in starts[(index + 1)...] {
                let isNumber = Self.isDigit(letters[start])
                if let previous {
                    // Between the numbers of a list stand a comma, a dash or a short "and".
                    let between = String(String.UnicodeScalarView(letters[previous..<start]))
                    guard between.count < 7, between.allSatisfy({ " ,-–&/".contains($0) || $0.isLetter || $0.isNumber }) else { return false }
                    guard isNumber || (starts.first { $0 > start }.map { $0 - start < 5 && Self.isDigit(letters[$0]) } ?? false) else { return false }
                }
                guard isNumber else { continue }
                if end(of: number, at: start) != nil { return true }
                var last = start
                while last < letters.count, Self.isDigit(letters[last]) { last += 1 }
                previous = last
            }
            return false
        }
    }

    func places(of word: [Unicode.Scalar]) -> [Range<Int>] {
        starts.compactMap { start in end(of: word, at: start).flatMap { range(start, $0) } }
    }

    /// The words one after another, with nothing but spaces and marks between them.
    func places(ofPhrase words: [[Unicode.Scalar]]) -> [Range<Int>] {
        starts.indices.compactMap { first in
            guard words.count > 1, let begin = end(of: words[0], at: starts[first]) else { return nil }
            var end = begin, next = first + 1
            for word in words.dropFirst() {
                while next < starts.count, starts[next] < end { next += 1 }
                guard next < starts.count, !letters[end..<starts[next]].contains(where: { $0 == Self.gap || Self.isLetter($0) || Self.isDigit($0) }),
                      let reached = self.end(of: word, at: starts[next]) else { return nil }
                end = reached
                next += 1
            }
            return range(starts[first], end)
        }
    }

    private func range(_ start: Int, _ end: Int) -> Range<Int>? { end > start ? from[start]..<to[end - 1] : nil }
    private func isWord(_ index: Int) -> Bool { Self.isLetter(letters[index]) || Self.isDigit(letters[index]) }
    private static func isLetter(_ letter: Unicode.Scalar?) -> Bool { letter?.properties.isAlphabetic == true }
    private static func isDigit(_ letter: Unicode.Scalar) -> Bool { letter.properties.numericType != nil }

    // MARK: Kept

    static func of(_ text: String) -> NewCourseSearchText {
        if let kept = cache.object(forKey: text as NSString) { return kept }
        let made = NewCourseSearchText(text)
        cache.setObject(made, forKey: text as NSString)
        return made
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, NewCourseSearchText> = {
        let cache = NSCache<NSString, NewCourseSearchText>()
        cache.countLimit = 4096
        return cache
    }()
}

/// What a search marks in one plan: the words where they stand together, else in the line that holds them all, else
/// wherever they are. "Lecture 7" marks the title, and not every 7 under it.
struct NewCourseSearchMarks: Equatable {
    private enum Scope { case phrase, line, anywhere }

    private let words: [[Unicode.Scalar]]
    private let scope: Scope

    /// - Parameter lines: Every text the plan shows. Nil when none of them holds any of the words.
    init?(words: [String], lines: [String]) {
        let words = words.map(NewCourseSearchText.word).filter { !$0.isEmpty }
        let lines = lines.map(NewCourseSearchText.of)
        guard !words.isEmpty, lines.contains(where: { line in words.contains(where: line.holds) }) else { return nil }
        self.words = words
        scope = lines.contains { !$0.places(ofPhrase: words).isEmpty } ? .phrase
            : lines.contains { words.allSatisfy($0.holds) } ? .line : .anywhere
    }

    /// The same for a date. Its number alone is not what was looked for: "lecture 7" is not the 7th.
    func places(inDate date: String) -> [Range<Int>] {
        let text = NewCourseSearchText.of(date)
        return words.contains { $0.contains { $0.properties.numericType == nil } && text.holds($0) } ? places(in: date) : []
    }

    /// Where the marks stand in a text, in UTF-16.
    /// - Parameter line: The whole of what is shown, where this is a part of it or a shorter form.
    func places(in text: String, of line: String? = nil) -> [Range<Int>] {
        let shown = NewCourseSearchText.of(text), whole = line.map(NewCourseSearchText.of) ?? shown
        switch scope {
        case .phrase:
            guard !whole.places(ofPhrase: words).isEmpty else { return [] }
            let phrases = shown.places(ofPhrase: words)
            if !phrases.isEmpty { return phrases }
        case .line:
            guard words.allSatisfy(whole.holds) else { return [] }
        case .anywhere: break
        }
        return words.flatMap(shown.places).sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { kept, place in
            if let last = kept.last, place.lowerBound < last.upperBound {
                kept[kept.count - 1] = last.lowerBound..<max(last.upperBound, place.upperBound)
            } else { kept.append(place) }
        }
    }
}
