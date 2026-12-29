import Foundation

/// A file name as words and numbers, so files that belong together can be told by how teachers number and name
/// them: "Lecture 11 v2.pdf" comes before "Lecture 12.pdf", and "June 2026 AK.pdf" goes with "June 2026.pdf".
/// Apart from the exam words, which only help, nothing here depends on the course's language.
struct FileTitle: Hashable, Sendable {
    let words: [String]

    private init(words: [String]) { self.words = words }

    init(_ title: String) {
        let name = NewMaterialFileRow.displayName(title)
            .replacingOccurrences(of: #"\s*\(\d\)$"#, with: "", options: .regularExpression)
        var words = Self.words(in: name)
        // "v2" says which upload it is, not what it is.
        if let version = words.lastIndex(of: "v"), version > 0, version + 1 < words.count, Int(words[version + 1]) != nil {
            words.removeSubrange(version...version + 1)
        }
        self.words = words
    }

    /// Runs of letters and runs of digits, lower case and without accents.
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var isNumber = false
        var isOpen = false
        for character in text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) {
            guard character.isLetter || character.isNumber else { isOpen = false; continue }
            if isOpen, isNumber == character.isNumber {
                words[words.count - 1].append(character)
            } else {
                words.append(String(character))
            }
            (isOpen, isNumber) = (true, character.isNumber)
        }
        return words
    }

    /// The name from the word after its first `count` words, or nil when it has no more: "Tides" for two
    /// words off "Lecture 13 - Tides".
    static func rest(of name: String, after count: Int) -> String? {
        name.indices.first { words(in: String(name[...$0])).count > count }.map { String(name[$0...]) }
    }

    private static func isYear(_ word: String) -> Bool { word.count == 4 && (1990...2099).contains(Int(word) ?? 0) }

    /// How far this name is from being the one before `next` in a numbered series: 0 when only the number moves on,
    /// one more for each other word that differs, nil when they are no series.
    func distance(toNext next: FileTitle) -> Int? {
        let shared = zip(words, next.words).prefix { $0 == $1 }.count
        guard shared < words.count, shared < next.words.count,
              !Self.isYear(words[shared]), let number = Int(words[shared]), Int(next.words[shared]) == number &+ 1 else { return nil }
        func rest(_ words: [String]) -> Set<String> { Set(words[(shared + 1)...].filter { Int($0) == nil }) }
        let distance = rest(words).symmetricDifference(rest(next.words)).count
        return shared > 0 || distance <= 2 ? distance : nil
    }

    // MARK: - Answers

    /// Words that name an answer sheet. A language missing here only leaves the sheet on a row of its own.
    private static let answerWords: Set<String> = [
        "ak", "answer", "answers", "answerkey", "key", "solution", "solutions", "solved", "markscheme",
        "svar", "svarark", "facit", "fasit", "losning", "losninger", "løsning", "løsninger", "løsningsforslag", "losningar", "losningsforslag",
        "besvarelse", "rettevejledning", "rettevejledninger", "vejledende", "sensorveiledning",
        "losung", "losungen", "musterlosung", "antwoord", "antwoorden", "uitwerking", "uitwerkingen",
        "corrige", "corriges", "respuestas", "soluciones",
    ]

    /// Said beside an answer word without naming another paper.
    private static let fillerWords: Set<String> = [
        "and", "for", "to", "the", "with", "suggested", "model", "official", "sheet", "guide", "only", "marked",
        "og", "til", "med", "forslag", "und", "zu", "mit", "en", "met",
    ]

    /// What the questions would be called if this were their answer sheet: the name without an answer word and the
    /// filler beside it. Any other added word names another paper, as in "Exam 2025 Resit".
    var questions: [FileTitle] {
        var found: [FileTitle] = []
        for index in words.indices where Self.answerWords.contains(words[index]) {
            for start in max(0, index - 2)...index {
                for end in index...min(words.count - 1, start + 2) where words[start...end].allSatisfy({
                    Self.answerWords.contains($0) || Self.fillerWords.contains($0)
                }) {
                    let rest = Array(words[..<start] + words[(end + 1)...])
                    if rest.count >= 2 { found.append(FileTitle(words: rest)) }
                }
            }
        }
        // The fewest words dropped first.
        return found.sorted { $0.words.count > $1.words.count }
    }

    /// Its name says it holds answers, with or without a paper they belong to.
    var isAnswers: Bool { words.contains(where: Self.answerWords.contains) }

    func isCompanion(of other: FileTitle) -> Bool { questions.contains(other) }

    // MARK: - Exams

    private static let examWords: Set<String> = [
        "exam", "exams", "examination", "examinations", "midterm", "midterms", "eksamen", "eksamensopgave", "eksamensopgaver",
        "eksamenssæt", "reeksamen", "omprøve", "examen", "examens", "tenta", "tentamen", "klausur", "klausuren", "prüfung", "prufung",
    ]
    private static let guideWords: Set<String> = [
        "syllabus", "syllabi", "pensum", "pensumliste", "læseplan", "litteraturliste", "leseliste", "lehrplan", "leerplan",
    ]
    private static let months: [String: Int] = {
        var months: [String: Int] = [:]
        for language in ["en", "da", "nb", "sv", "de", "nl", "fr", "es", Locale.current.identifier] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: language)
            for names in [calendar.monthSymbols, calendar.shortMonthSymbols] {
                for (index, name) in names.enumerated() {
                    if let word = words(in: name).first, word.count >= 3, Int(word) == nil { months[word] = index + 1 }
                }
            }
        }
        return months
    }()

    /// A list of what the exam covers.
    var isGuide: Bool {
        words.contains(where: Self.guideWords.contains) || zip(words, words.dropFirst()).contains { $0 == "reading" && $1 == "list" }
    }

    /// An exam set from an earlier year, or its answers: short, and named after an exam or a month and year.
    var isExamSet: Bool {
        guard !isGuide, words.count <= 7 else { return false }
        return words.contains(where: Self.examWords.contains) || (words.count <= 5 && month != nil && year != nil)
    }

    var year: Int? { words.first(where: Self.isYear).flatMap(Int.init) }
    private var month: Int? { words.lazy.compactMap { Self.months[$0] }.first }

    /// Newest first; sets with no year go last.
    var examOrder: Int { (year ?? 0) * 100 + (month ?? 0) }
}
