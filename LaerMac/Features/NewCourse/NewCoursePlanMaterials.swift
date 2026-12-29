import Foundation

/// What a plan gives its students to read and open, in the order the list shows it: the readings, each with the files
/// that hold it, then the plan's other files.
///
/// itslearning keeps a teacher's reading list and the plan's files apart and says nothing of which belongs to which, so
/// they are matched here by author, year and title. A file that is not matched for certain keeps a row of its own, and
/// every file has exactly one place. Pure, so it is specified without a view.
struct NewCoursePlanMaterials: Equatable {
    /// A piece of a citation. The author, year and title are what a student looks for; publisher and journal are quiet.
    struct Run: Equatable {
        var text: String
        var isQuiet = false
    }

    enum Mark: Equatable {
        /// Something to read: it names a year, a chapter or pages.
        case book
        case link
        /// A teacher's remark, which has no icon.
        case none
    }

    struct Part: Equatable, Identifiable {
        /// The file's place among the plan's own.
        var element: Int
        /// What sets it apart from the files beside it: "Answers". The file's whole name otherwise.
        var label: String
        var id: Int { element }
    }

    struct Reading: Equatable, Identifiable {
        /// Its place in the teacher's list.
        var id: Int
        /// As the teacher wrote it.
        var text: String
        /// The teacher's own heading over the lines below it.
        var isLabel = false
        /// A remark in a plan with no reading ("as session 14"): no icon beside it to line up with.
        var standsAlone = false
        var runs: [Run]
        /// The same with every author named, where `runs` shortens a long list of them.
        var wholeRuns: [Run]?
        /// "ch. 5, pp. 77–104 (27)": where to read, which has a place of its own.
        var pages = ""
        /// "T 18 p": the sum the teacher wrote beside this reading.
        var total: String?
        /// The sum is of several readings, not of this one alone.
        var totalsSeveral = false
        var link: URL?
        var mark: Mark
        /// The files that hold it. A click opens the first.
        var files: [Int] = []
        /// The files again, each named by what sets it apart, where there is more than one to choose from.
        var parts: [Part] = []
        /// The parts differ in a word or two, and stand beside one another.
        var partsShareLine = false
    }

    /// A file with those that go with it, such as an exercise sheet with its answers.
    struct FileSet: Equatable, Identifiable {
        var element: Int
        var others: [Part] = []
        var id: Int { element }
    }

    var readings: [Reading] = []
    var files: [FileSet] = []

    /// About what a closed description shows of itself, in letters.
    private static let seenOfNote = 100

    var isEmpty: Bool { readings.isEmpty && files.isEmpty }

    // MARK: Making

    /// - Parameter files: The plan's file names, in the order uploaded.
    static func make(readings: [NewCourseReading], files: [String], title: String, note: String) -> Self {
        let key = Key(readings: readings, files: files, title: title, note: note)
        if let kept = cache.object(forKey: key) { return kept.value }
        let made = Self(readings: readings, names: files, title: title, note: note)
        cache.setObject(Kept(made), forKey: key)
        return made
    }

    private init(readings: [NewCourseReading], names: [String], title: String, note: String) {
        let names = names.map(NewCourseText.oneLine)
        let bare = names.map(NewMaterialFileRow.displayName)
        // "Readings:" alone over the whole list says what the list already shows. "Required:" does not.
        var listed = Array(readings.enumerated())
        if let first = listed.first?.element, first.isLabel, listed.count(where: { $0.element.isLabel }) == 1,
           Patterns.readingsLabel.isMatch(first.title) { listed.removeFirst() }
        let said = NewCourseText.fold(note).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.seenOfNote)
        // A heading opens nothing, so it takes no file.
        let holders = Self.match(listed.map { $0.element.isLabel ? "" : Self.unlabelled($0.element) }, files: names, bare: bare)
        let last = listed.lastIndex { !$0.element.isLabel }, isOnly = listed.count { !$0.element.isLabel } == 1
        for (place, (index, reading)) in listed.enumerated() {
            let held = (holders[place] ?? []).sorted { Self.order(bare[$0]) < Self.order(bare[$1]) }
            let plain = NewCourseText.fold(reading.title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // Written in the description too, it is read there, if that shows it without being opened.
            if held.isEmpty, reading.link == nil, plain.count >= 12, said.contains(plain) { continue }
            self.readings.append(Self.reading(reading, id: index, files: held, bare: bare, isLast: place == last, isOnly: isOnly))
        }
        if self.readings.allSatisfy({ $0.mark == .none && $0.files.isEmpty && !$0.isLabel }) {
            for index in self.readings.indices { self.readings[index].standsAlone = true }
        }
        let used = Set(holders.values.joined())
        let rest = names.indices.filter { !used.contains($0) }
        let titleKey = Array(Self.words(title).map(\.word).prefix(2))
        let ranks = Dictionary(uniqueKeysWithValues: rest.map { ($0, Self.rank($0, name: names[$0], bare: bare[$0], title: titleKey)) })
        let ordered = rest.sorted { one, other in
            if ranks[one]! != ranks[other]! { return ranks[one]! < ranks[other]! }
            let names = bare[one].localizedStandardCompare(bare[other])
            return names == .orderedSame ? one < other : names == .orderedAscending
        }
        self.files = Self.sets(ordered, bare: bare)
    }

    /// Names every author where a search found one that the short form leaves out.
    mutating func nameAuthors(found marks: NewCourseSearchMarks) {
        for index in readings.indices {
            guard let whole = readings[index].wholeRuns else { continue }
            func found(_ runs: [Run]) -> Int { marks.places(in: runs.map(\.text).joined(), of: readings[index].text).count }
            if found(whole) > found(readings[index].runs) { readings[index].runs = whole }
        }
    }

    // MARK: Readings and their files

    /// The files that hold each reading, by its place in the list. By author and year, or by two words of the title and
    /// the year; what is left by three words of the title.
    private static func match(_ texts: [String], files: [String], bare: [String]) -> [Int: [Int]] {
        guard !files.isEmpty else { return [:] }
        var holders: [Int: [Int]] = [:], used: Set<Int> = []
        let titles = texts.map(longWords), names = bare.map(longWords), letters = files.map(lettersOnly)
        // Slides about a text are not the text.
        used = Set(files.indices.filter { NewCourseFileKind(fileName: files[$0]) == .slides })
        let numbers = (texts + bare).map { Set($0.split { !$0.isNumber }.map(String.init)) }
        let named = bare.map { words($0).map { $0.word.filter(\.isLetter) }.filter { $0.count > 3 } }
        let cited = texts.map { words($0).map(\.word) }, authors = texts.map { Patterns.author.first(in: $0)?.group(1).map(NewCourseText.fold) }
        /// How many words of the reading the file is named by. None when it also names something the reading does not and
        /// does not begin with the author: "Exercises Garden economics" is about the textbook, and is not it.
        func shared(_ file: Int, _ place: Int) -> Int {
            let isNamed = named[file].allSatisfy { word in
                partWords.contains(word) || cited[place].contains {
                    $0 == word || min($0.count, word.count) > 4 && ($0.hasPrefix(word) || word.hasPrefix($0))
                }
            }
            let isAuthors = authors[place].map { $0 == words(bare[file]).first?.word } ?? false
            return isNamed || isAuthors ? names[file].intersection(titles[place]).count : 0
        }
        /// Of several that could hold the file, the one whose title and numbers it names most of. Where it says too little
        /// to tell, the first of one work cited more than once, and none of different works.
        func best(_ places: [Int], for file: Int) -> Int? {
            func score(_ place: Int) -> (Int, Int) {
                (names[file].intersection(titles[place]).count, numbers[texts.count + file].intersection(numbers[place]).count)
            }
            guard let top = places.map(score).max(by: <) else { return nil }
            let first = places.filter { score($0) == top }
            let isOneWork = first.allSatisfy { titles[$0].isSubset(of: titles[first[0]]) || titles[$0].isSuperset(of: titles[first[0]]) }
            return first.count == 1 || isOneWork ? first[0] : nil
        }
        for file in files.indices where !used.contains(file) {
            let fitting = texts.indices.filter { place in
                guard let year = Patterns.yearInBrackets.first(in: texts[place])?.group(1), files[file].contains(year) else { return false }
                let author = lettersOnly(String(texts[place].prefix { $0 != "," }))
                return author.count > 3 && letters[file].hasPrefix(author) || shared(file, place) > 1
            }
            guard let place = best(fitting, for: file) else { continue }
            holders[place, default: []].append(file)
            used.insert(file)
        }
        let open = texts.indices.filter { holders[$0] == nil }
        for file in files.indices where !used.contains(file) {
            guard let place = best(open.filter { shared(file, $0) > 2 }, for: file) else { continue }
            holders[place, default: []].append(file)
            used.insert(file)
        }
        // By the author and one word more, where one file and one reading alone fit each other.
        let whole = bare.map { Set(words($0).map(\.word)) }
        func fits(_ place: Int, _ file: Int) -> Bool {
            guard Patterns.yearInBrackets.isMatch(texts[place]), !Patterns.year.isMatch(bare[file]) else { return false }
            let author = NewCourseText.fold(String(texts[place].prefix { $0 != "," }))
            return author.count > 3 && shared(file, place) > 0 && whole[file].contains(author) && !names[file].intersection(titles[place]).subtracting([author]).isEmpty
        }
        for place in texts.indices where holders[place] == nil {
            let fitting = files.indices.filter { !used.contains($0) && fits(place, $0) }
            guard fitting.count == 1, texts.indices.count(where: { holders[$0] == nil && fits($0, fitting[0]) }) == 1 else { continue }
            holders[place] = fitting
            used.insert(fitting[0])
        }
        // A part named only by its author and pages, beside the parts named in full.
        for file in files.indices where !used.contains(file) && !Patterns.year.isMatch(bare[file]) {
            let named = words(bare[file]).map(\.word), pages = Set(bare[file].split { !$0.isNumber }.filter { $0.count > 1 })
            let places = texts.indices.filter { place in
                holders[place] != nil && pages.count > 1 && pages.isSubset(of: Set(texts[place].split { !$0.isNumber }))
                    && named.first == NewCourseText.fold(String(texts[place].prefix { $0 != "," }))
            }
            guard places.count == 1 else { continue }
            holders[places[0]]?.append(file)
            used.insert(file)
        }
        return holders
    }

    /// What a file's name may say of the part or the copy it is.
    private static let partWords: Set<String> = [
        "chapter", "chapters", "kapitel", "kapitler", "page", "pages", "side", "sider", "seite", "seiten", "part", "article", "artikel",
        "excerpt", "uddrag", "text", "tekst", "book", "reading", "readings", "copy", "kopi", "scan", "scanned",
    ]

    private static func lettersOnly(_ text: String) -> String {
        NewCourseText.fold(text).filter { $0.isLetter || $0.isNumber }
    }

    private static func longWords(_ text: String) -> Set<String> {
        Set(NewCourseText.fold(text).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 4 && !$0.contains(where: \.isNumber) }.map(String.init))
    }

    /// A book in several files is read in the order of its pages.
    private static func order(_ bare: String) -> Int {
        Patterns.number.first(in: Patterns.year.removingFirst(from: bare))?.whole.flatMap { Int($0) } ?? .max
    }

    /// "Readings:" before the first of them says what the list already shows, and is no author.
    private static func unlabelled(_ reading: NewCourseReading) -> String {
        reading.isLabel ? reading.title : Patterns.labelBefore.first(in: reading.title)?.replaced(with: "") ?? reading.title
    }

    private static func reading(_ reading: NewCourseReading, id: Int, files: [Int], bare: [String], isLast: Bool, isOnly: Bool) -> Reading {
        let text = unlabelled(reading)
        let isSource = Patterns.source.isMatch(text)
        var made = Reading(
            id: id, text: text, isLabel: reading.isLabel, runs: [Run(text: text)], link: reading.link,
            mark: reading.link != nil ? .link : isSource ? .book : .none, files: files
        )
        guard !reading.isLabel else { return made }
        if files.count > 1 {
            // Those with the year in their names say the same but for their pages. Any other keeps its whole name after them.
            let dated = files.filter { Patterns.year.isMatch(bare[$0]) }, others = files.filter { !dated.contains($0) }
            let alike = dated.count > 1 ? dated : files
            (made.parts, made.partsShareLine) = parts(alike, names: alike.map { bare[$0] })
            if dated.count > 1 { made.parts += others.map { Part(element: $0, label: bare[$0]) } }
        }
        let lead = citationLead(text)
        guard text.count > 60, lead < text.count else {
            // Short enough to take in whole, or not a citation. Only pages named as such go to their place, beside the others'.
            var rest = text
            guard isSource, Patterns.pages.isMatch(text) || Patterns.chapter.isMatch(text), !namesSeveralPlaces(text) else { return made }
            let total = isLast ? totalOfAll(in: rest, isOnly: isOnly) : nil
            if let total { rest = total.replaced(with: "") }
            let pages = cutPages(&rest), chapter = cutChapter(&rest), tidy = tidied(rest, hasFile: !files.isEmpty)
            guard tidy.count(where: \.isLetter) > 7 || Patterns.year.isMatch(tidy) else { return made }
            made.runs = [Run(text: tidy)]
            (made.total, made.totalsSeveral) = (total?.group(1), total != nil && !isOnly)
            made.pages = tied([chapter, pages].filter { !$0.isEmpty }.joined(separator: ", "))
            return made
        }

        var rest = text
        // After the last reading it is what they all come to. Anywhere else nobody knows which ones it counts, so it stays
        // in the teacher's words where they wrote it.
        if isLast, let total = totalOfAll(in: rest, isOnly: isOnly) {
            (made.total, made.totalsSeveral) = (total.group(1), !isOnly)
            rest = total.replaced(with: "")
        }
        let staysWhole = namesSeveralPlaces(rest)
        let pages = staysWhole ? "" : cutPages(&rest), chapter = staysWhole ? "" : cutChapter(&rest)
        made.pages = tied([chapter, pages].filter { !$0.isEmpty }.joined(separator: ", "))
        let tidy = tidied(rest, hasFile: !files.isEmpty)
        let leadEnd = tidy.index(tidy.startIndex, offsetBy: min(citationLead(tidy), tidy.count))
        let source = String(tidy[..<leadEnd]), after = String(tidy[leadEnd...])
        let title = titleEnd(after)
        let tail = [Run(text: String(after.prefix(title)))] + quoted(String(after.dropFirst(title)))
        made.runs = joined([Run(text: shortAuthors(source) ?? source)] + tail)
        if shortAuthors(source) != nil { made.wholeRuns = joined([Run(text: source)] + tail) }
        return made
    }

    /// The sum after the last reading, unless it only counts that reading's own pages.
    private static func totalOfAll(in text: String, isOnly: Bool) -> Pattern.Match? {
        guard let total = Patterns.total.first(in: text) else { return nil }
        guard !isOnly, let pages = Patterns.pages.first(in: text)?.whole else { return total }
        let counted = pages.split(separator: ",").reduce(0) { sum, span in
            let ends = span.split { !$0.isNumber }.compactMap { Int($0) }
            return sum + (ends.count > 1 ? max(ends[1] - ends[0] + 1, 0) : ends.count)
        }
        return total.group(1).flatMap { Patterns.number.first(in: $0)?.whole }.flatMap { Int($0) } == counted ? nil : total
    }

    private static func joined(_ runs: [Run]) -> [Run] {
        runs.filter { !$0.text.isEmpty }.reduce(into: []) { made, run in
            if made.last?.isQuiet == run.isQuiet { made[made.count - 1].text += run.text } else { made.append(run) }
        }
    }

    // MARK: A citation's parts

    /// How much of the text names the author and year.
    private static func citationLead(_ text: String) -> Int {
        guard text.count > 60 else { return text.count }
        return (Patterns.leadInBrackets.first(in: text) ?? Patterns.leadPlain.first(in: text))?.whole?.count ?? text.count
    }

    /// "Meltzer, A., Richard, S., Peltzman, S. (1981)" as "Meltzer, A., Richard, S. et al. (1981)".
    private static func shortAuthors(_ source: String) -> String? {
        guard source.count > 62, let two = Patterns.twoAuthors.first(in: source)?.whole,
              let year = Patterns.yearAtEnd.first(in: source)?.whole, two.count + year.count < source.count - 4 else { return nil }
        return two.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) + " et al. " + year
    }

    /// "Pp. 1-12 and chapter 3, pp. 45-70": only the teacher's own words say which pages go with which chapter.
    private static func namesSeveralPlaces(_ text: String) -> Bool {
        Patterns.placeAndPlace.isMatch(text) || [Patterns.pages, Patterns.chapter].contains { place in
            place.first(in: text).map { place.isMatch($0.replaced(with: " ")) } ?? false
        }
    }

    /// Takes the pages out of the text.
    private static func cutPages(_ text: inout String) -> String {
        let hole = "\u{1}"
        var pages = ""
        if let match = Patterns.pages.first(in: text), let whole = match.whole {
            pages = whole
            text = match.replaced(with: hole)
        } else if let match = Patterns.barePages.first(in: text), let range = match.group(2), !Patterns.yearSpan.isMatch(range) {
            pages = String(localized: "pp. \(range)")
            text = match.replaced(with: (match.group(1) ?? "") + hole)
        }
        guard !pages.isEmpty else { return "" }
        if let match = Patterns.fileRemarkAfterPages.first(in: text) { text = match.replaced(with: match.group(1) ?? "") }
        if let match = Patterns.countAfterPages.first(in: text), let count = match.group(1) {
            pages += " " + String(localized: "(\(count) pp.)")
            text = match.replaced(with: hole)
        }
        if let match = Patterns.holeWithMarks.first(in: text) { text = match.replaced(with: " ") }
        return pages
    }

    /// Takes the chapter or unit out of the text.
    private static func cutChapter(_ text: inout String) -> String {
        guard let match = Patterns.chapter.first(in: text), let chapter = match.group(1) else { return "" }
        text = match.replaced(with: ", ")
        return chapter.trimmingCharacters(in: CharacterSet(charactersIn: ",. "))
    }

    /// Numbers stay with what they count, and a span with both its ends.
    private static func tied(_ pages: String) -> String {
        var text = Patterns.span.replacingAll(in: pages, with: "$1\u{2060}–\u{2060}")
        text = Patterns.only.replacingAll(in: text, with: "$1\u{A0}")
        text = Patterns.unit.replacingAll(in: text, with: "$1\u{A0}")
        return Patterns.countUnit.replacingAll(in: text, with: "$1\u{A0}")
    }

    /// Mends the marks around what was taken out.
    private static func tidied(_ text: String, hasFile: Bool) -> String {
        var text = hasFile ? Patterns.fileRemark.replacingAll(in: text, with: "") : text
        text = Patterns.emptyBrackets.replacingAll(in: text, with: "")
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = Patterns.spaceBeforeMark.replacingAll(in: text, with: "$1")
        text = Patterns.doubleComma.replacingAll(in: text, with: ",")
        text = Patterns.commaAroundQuote.replacingAll(in: text, with: ",$1")
        if text.count(where: { $0 == "(" }) > text.count(where: { $0 == ")" }), let open = text.lastIndex(of: "(") { text.remove(at: open) }
        while let last = text.last, ",;:( ".contains(last) { text.removeLast() }
        text = Patterns.commaBeforeTotal.replacingAll(in: text, with: " $1")
        text = Patterns.commaInLastQuote.replacingAll(in: text, with: "$1")
        return text
    }

    /// Where the title ends in what follows the author and year.
    private static func titleEnd(_ text: String) -> Int {
        if let quoted = Patterns.quotedTitle.first(in: text)?.whole { return quoted.count }
        guard let match = Patterns.publisher.first(in: text), let whole = match.whole else { return text.count }
        return match.offset + (whole.firstIndex(of: " ").map { whole.distance(from: whole.startIndex, to: $0) } ?? 0)
    }

    /// A chapter's own title among the publisher's words.
    private static func quoted(_ text: String) -> [Run] {
        guard let match = Patterns.quotedChapter.first(in: text), let whole = match.whole else { return [Run(text: text, isQuiet: true)] }
        return [Run(text: String(text.prefix(match.offset)), isQuiet: true), Run(text: whole),
                Run(text: String(text.dropFirst(match.offset + whole.count)), isQuiet: true)]
    }

    // MARK: Files that belong together

    private struct Word { var word: String, end: String.Index }

    private static func words(_ text: String) -> [Word] {
        var words: [Word] = [], start: String.Index?
        func close(_ end: String.Index) {
            if let from = start { words.append(Word(word: NewCourseText.fold(String(text[from..<end])), end: end)) }
            start = nil
        }
        for index in text.indices {
            if text[index].isLetter || text[index].isNumber { start = start ?? index } else { close(index) }
        }
        close(text.endIndex)
        return words
    }

    /// The name after its first words.
    private static func name(_ bare: String, after count: Int) -> String {
        let words = words(bare)
        guard words.count > count, count > 0 else { return bare }
        let rest = bare[words[count - 1].end...].drop { " \t-–—_.,)".contains($0) }
        let label = String(rest).trimmingCharacters(in: CharacterSet(charactersIn: "_ "))
        // A bracket left open by what was cut.
        return label.contains(")") && !label.contains("(") && label.last == ")" ? String(label.dropLast()) : label
    }

    private static func parts(_ files: [Int], names: [String]) -> ([Part], Bool) {
        let split = names.map(words)
        var shared = 0
        while split.allSatisfy({ $0.count > shared && $0[shared].word == split[0][shared].word }) { shared += 1 }
        if Set(names).count == 1 {
            // One file uploaded twice, as far as its name tells. Both can be opened, in one short line.
            return (files.enumerated().map { Part(element: $1, label: String(localized: "Copy \($0 + 1)")) }, true)
        }
        guard shared > 2, split.allSatisfy({ $0.count > shared }) else {
            return (zip(files, names).map { Part(element: $0, label: $1) }, false)
        }
        return (zip(files, names).map { Part(element: $0, label: name($1, after: shared)) }, true)
    }

    /// The plan's own file first (its number is the plan's), slides with it, then the others by name.
    private static func rank(_ index: Int, name: String, bare: String, title: [String]) -> Int {
        let kind = NewCourseFileKind(fileName: name)
        if index == 0, kind == .page || kind == .other { return 0 }
        if kind == .slides { return 1 }
        guard title.count == 2, title[1].allSatisfy(\.isNumber) else { return 2 }
        let words = words(bare).map(\.word)
        guard let first = words.first else { return 2 }
        if words.count > 1, first == title[0], words[1] == title[1] { return 1 }
        let number = first.drop { $0.isLetter }
        return first.count - number.count <= 3 && Int(number) != nil && Int(number) == Int(title[1]) ? 1 : 2
    }

    /// A file whose name is another's with a word or two more stands beside it.
    private static func sets(_ files: [Int], bare: [String]) -> [FileSet] {
        let split = Dictionary(uniqueKeysWithValues: files.map { ($0, words(bare[$0]).map(\.word)) })
        func base(_ file: Int) -> Int? {
            files.filter { other in
                let short = split[other]!, long = split[file]!
                return other != file && short.count > 1 && long.count > short.count && long.count - short.count < 4 && long.starts(with: short)
            }.min { split[$0]!.count < split[$1]!.count }
        }
        /// The first of them all: "Quiz spring answers" goes with "Quiz spring", which goes with "Quiz".
        func root(_ file: Int) -> Int? { base(file).map { root($0) ?? $0 } }
        let bases = Dictionary(uniqueKeysWithValues: files.map { ($0, root($0)) })
        return files.filter { bases[$0]! == nil }.map { file in
            FileSet(element: file, others: files.filter { bases[$0]! == file }.map {
                Part(element: $0, label: name(bare[$0], after: split[file]!.count))
            })
        }
    }

    // MARK: Kept

    /// A search asks for the same plans at every letter typed.
    private final class Key: NSObject {
        let readings: [NewCourseReading], files: [String], title: String, note: String

        init(readings: [NewCourseReading], files: [String], title: String, note: String) {
            (self.readings, self.files, self.title, self.note) = (readings, files, title, note)
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(title)
            hasher.combine(files)
            for reading in readings { hasher.combine(reading.title) }
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return title == other.title && files == other.files && readings == other.readings && note == other.note
        }
    }

    private final class Kept {
        let value: NewCoursePlanMaterials
        init(_ value: NewCoursePlanMaterials) { self.value = value }
    }

    nonisolated(unsafe) private static let cache: NSCache<Key, Kept> = {
        let cache = NSCache<Key, Kept>()
        cache.countLimit = 512
        return cache
    }()
}

/// How teachers write a source, in the languages itslearning is used in most. What none of these recognise is shown as
/// it was written.
private enum Patterns {
    /// "p53" alone is a protein.
    private static let page = #"(?:pages?|pp\.?|p\.|p(?= |\d+ ?[-–—] ?\d)|sider?|sid\.|s\.|S\.|Seiten?)"#
    private static let to = #"(?: ?[-–—] ?| (?:to|til|till|bis) )"#
    private static let and = #" (?:and|og|och|und|&) "#
    /// "72–91", "13 ff."
    private static let span1 = #"\d+(?:"# + to + #"\d+)?(?: ?ff?\b(?!\.\p{L})\.?)?"#
    /// Never a part of a number or a span, or its other half would be left behind in the citation.
    private static let numbers = notAuthorsYear + span1 + "(?:, ?" + notYear + span1 + "|" + and + notYear + span1 + #"(?! \p{Ll}))*(?![\p{L}\d]|[-–—]\d)"#
    private static let notYear = #"(?!(?:19|20)\d\d\b)"#
    /// "Alder, S. 2010." has an initial and a year, and "pp. 2010-2031" pages.
    private static let notAuthorsYear = #"(?!(?:1[6-9]|20)\d\d\b(?! ?[-–—] ?\d))"#
    private static let chapterNumber = #"\d+(?:\.\d+)*[a-z]?"#
    private static let chapterSpan = chapterNumber + "(?:" + to + chapterNumber + ")?"
    private static let chapters = chapterSpan + "(?:(?:, ?|" + and + ")" + notYear + chapterSpan + #")*(?![\p{L}\d]|[-–—.]\d)"#

    static let year = Pattern(#"\(?(?:19|20)\d\d\)?"#)
    static let number = Pattern(#"\d+"#)
    static let yearInBrackets = Pattern(#"\((\d{4})"#)
    /// The first author's name, where the text begins with one: "Alder, A.", "Alder & Birch (2010)", "Alder et al.".
    static let author = Pattern(#"^(\p{L}+)[\p{L}'’-]*(?=,| \(?\d{4}| et al| (?:&|and|og|och|und) \p{Lu}[\p{L}'’-]+ \(?\d{4})"#)
    static let yearAtEnd = Pattern(#"\(?\d{4}[a-z]?\)?[.,:]?$"#)
    static let yearSpan = Pattern(#"^(?:1[89]|20)\d\d[-–](?:1[89]|20)\d\d$"#)
    static let readingsLabel = Pattern(
        #"^(?:readings?|reading list|texts?|literature|litteratur|litteraturliste|læsning|læsninger|lesing|læsestof|tekster|pensum|literatur|lektüre|littérature) ?:$"#,
        ignoresCase: true)
    static let labelBefore = Pattern(#"^(?:readings?|literature|litteratur|læsning|pensum): ?(?=\S)"#, ignoresCase: true)
    static let commaBeforeTotal = Pattern(#", (\(T ?\d)"#)
    static let commaInLastQuote = Pattern(#",([’'‘”"])$"#)
    static let source = Pattern(
        #"\b(?:19|20)\d\d\b|\d\.\d|\b(?:chs?|chapters?|kap|kapitel|kapitler|chapitres?|cap[ií]tulos?|units?|pp?|pages?|sider?|seiten?|s|afsnit)\b\.? ?\d"#, ignoresCase: true)
    static let leadInBrackets = Pattern(#"^.{2,140}?\((?:19|20)\d\d[a-z]?\)[.,:]?"#)
    static let leadPlain = Pattern(#"^.{2,60}?\b(?:19|20)\d\d\b[.,:]?"#)
    static let twoAuthors = Pattern(#"^(?:[^,]+, [^,]+, ){2}"#)
    static let total = Pattern(#"\((T ?\d+ ?pp?\.?)\)"#)
    static let pages = Pattern(#"(?:\b(?:just|only|kun) )?\b"# + page + #" ?"# + numbers)
    static let barePages = Pattern(#"([:,] |\] )(\d+[-–]\d+(?:, \d+[-–]\d+)*)"#)
    static let fileRemark = Pattern(#"\((?:text|pdf|file) (?:uploaded|attached)\)"#, ignoresCase: true)
    static let fileRemarkAfterPages = Pattern(#"(\x01[.,:;]?)\s*\((?:text|pdf|file) (?:uploaded|attached)\)"#, ignoresCase: true)
    static let countAfterPages = Pattern(#"\x01[.,:;]?\s*\((\d+) ?(?:pp?|pages|s|sider)?\.?\)"#)
    static let holeWithMarks = Pattern(#"[,:;(]*\s*\x01\)?[.,;:]*"#)
    static let chapter = Pattern(
        #",? ?\b(UNITs? [\d.]+(?:[-–, ]+[\d.]+)*|(?:chs?|kap)\.? ?"# + chapters + #"|(?:chapters?|kapitel|kapitler) "# + chapters + #"|first chapter)[.,:]?"#, ignoresCase: true)
    /// "12 and chapter 3", "3 and pp. 45"
    static let placeAndPlace = Pattern(#"\d"# + and + "(?:" + page + #"|chs?\.?|chapters?|kap\.?|kapitel|kapitler) ?\d"#)
    static let span = Pattern(#"(\d) ?[-–—] ?(?=\d)"#)
    static let only = Pattern(#"\b(only|just|kun) (?=\p{L})"#, ignoresCase: true)
    static let unit = Pattern(#"("# + page + #"|chs?\.?|chapters?|kap\.?|kapitel|kapitler|UNITs?) (?=\d)"#)
    static let countUnit = Pattern(#"(\d) (?=pp?\.?\))"#)
    static let emptyBrackets = Pattern(#"\(\s*\)|\[\s*\]"#)
    static let spaceBeforeMark = Pattern(#" ([.,;:])"#)
    static let doubleComma = Pattern(#",(?: ?,)+"#)
    static let commaAroundQuote = Pattern(#",([’'‘”"]),"#)
    static let quotedTitle = Pattern(#"^\s*[‘'“"].+?[’'‘”"](?<!s'(?= ))(?=[,.\s]|$)(?! ?[a-z])[,.]?"#)
    static let publisher = Pattern(
        #"[.,][’']? (?:UNITs?\b|ch\.|chapter|first chapter|(?:[A-Z][\w.]+ ?){1,3}: [^,.:]*(?:Press|Norton|Elgar|Forum|OUP|CUP|Forlag|Verlag)|[^,.:]*(?:University Press|Books|Forlag|Verlag))"#)
    static let quotedChapter = Pattern(#"(?<=^|[\s,.])[‘'“][A-Z][^‘“]{4,}?[’'”](?=$|[\s,.])"#)
}

/// A regular expression with the few questions asked of it here.
private struct Pattern: @unchecked Sendable {
    private let expression: NSRegularExpression

    init(_ pattern: String, ignoresCase: Bool = false) {
        // Written above, and each is used by the specs.
        expression = try! NSRegularExpression(pattern: pattern, options: ignoresCase ? .caseInsensitive : [])
    }

    struct Match {
        let text: String
        let result: NSTextCheckingResult

        var whole: String? { group(0) }
        /// Characters before it.
        var offset: Int { Range(result.range, in: text).map { text.distance(from: text.startIndex, to: $0.lowerBound) } ?? 0 }

        func group(_ index: Int) -> String? { Range(result.range(at: index), in: text).map { String(text[$0]) } }

        func replaced(with new: String) -> String {
            Range(result.range, in: text).map { text.replacingCharacters(in: $0, with: new) } ?? text
        }
    }

    func first(in text: String) -> Match? {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).map { Match(text: text, result: $0) }
    }

    func isMatch(_ text: String) -> Bool { first(in: text) != nil }
    func removingFirst(from text: String) -> String { first(in: text)?.replaced(with: "") ?? text }

    func replacingAll(in text: String, with template: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
