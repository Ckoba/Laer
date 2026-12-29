import AppKit
@testable import Laer
import SwiftUI
import Testing

/// What a plan gives its students to read and open: which file is which reading, and what a citation is shown as.
@Suite struct NewCoursePlanMaterialsTests {
    private typealias Materials = NewCoursePlanMaterials

    private func make(_ readings: [String] = [], files: [String] = [], title: String = "Lecture 7", note: String = "") -> Materials {
        .make(readings: readings.map { NewCourseReading(title: $0, link: nil) }, files: files, title: title, note: note)
    }

    private func words(_ runs: [Materials.Run]) -> String { runs.map(\.text).joined() }

    // MARK: A reading and its file are one row

    @Test func theWordReadingsBeforeAnAuthorIsNotTheAuthor() {
        let made = make(["Readings: Alder, A. (2014), Hedges"], files: ["Alder 2014.pdf"])
        #expect(made.readings.map(\.files) == [[0]] && made.files.isEmpty)
    }

    @Test func aReadingTakesTheFileThatHoldsIt() throws {
        let made = make(
            ["Alder, A. (1995) Embedded gardens: a study of growth. Example University Press, ch. 3", "Birch, B. (1990) Governing the hedge, pp. 12-40"],
            files: ["Lecture 7.pptx", "Birch 1990 hedge.pdf", "Alder 1995 Embedded gardens ch 3.pdf"]
        )
        #expect(made.readings.map(\.files) == [[2], [1]])
        #expect(made.files.map(\.element) == [0])
    }

    /// A heading opens nothing, so a file it names would have no row.
    @Test func aHeadingTakesNoFiles() {
        let made = make(["Coastal Habitat Field Guide:", "Birch, B. (1990) Governing the hedge"],
                        files: ["Coastal Habitat Field Guide Part 1.pdf", "Coastal Habitat Field Guide Part 2.pdf"])
        #expect(made.readings.flatMap(\.files) == [])
        #expect(made.files.flatMap { [$0.element] + $0.others.map(\.element) }.sorted() == [0, 1])
    }

    /// Two texts by one author, or of one year, do not take each other's file.
    @Test func aFileThatIsNotMatchedForCertainKeepsItsOwnRow() {
        let made = make(["Alder, A. (1995) Embedded gardens", "Birch, B. (1990) Governing the hedge"],
                        files: ["Alder 2001 Other matters.pdf", "Cedar 1990 Rivers.pdf"])
        #expect(made.readings.flatMap(\.files) == [])
        #expect(made.files.map(\.element).sorted() == [0, 1])
    }

    /// Exercises, a lecture and an exam on a text share its title and are not the text.
    @Test(arguments: [
        "Exercises Garden Economics 2010.pdf", "Lecture 3 Introduction garden economics 2019.pdf", "Lecture3 garden economics 2010.pdf",
        "Exam Garden economics 2010.pdf", "Questions introduction garden economics.pdf", "Exercises Alder garden economics.pdf",
        "Exercises Birch introduction.pdf",
    ])
    func aFileAboutAReadingKeepsItsOwnRow(file: String) {
        let made = make(["Alder (2010) Garden economics textbook, chapter 10", "Birch, B. (2019) Introduction to garden economics"], files: [file])
        #expect(made.readings.map(\.files) == [[], []])
        #expect(made.files.map(\.element) == [0])
    }

    /// What a name says of the part or the copy, or after the author, leaves the file the reading's.
    @Test(arguments: [
        ("Alder (2010) Garden economics textbook, chapter 10", "Garden economics chapter10 2010 scanned.pdf"),
        ("Alder (2010) Garden economics textbook, chapter 10", "Alder 2010 Garden economics introduction.pdf"),
        ("Alder & Birch (2010), chapter 3", "Alder and Birch 2010 Garden economics.pdf"),
        ("Alder et al. (2010). Garden economics", "Alder Garden economics in practice.pdf"),
    ])
    func aFileThatSaysMoreThanTheReadingIsStillItsOwn(reading: String, file: String) {
        #expect(make([reading], files: [file]).readings.map(\.files) == [[0]])
    }

    /// One part named in short stands with the others, whose names say only their pages there.
    @Test func aPartNamedByItsPagesStandsWithTheOthers() throws {
        let made = make(["Alder, A. (1995), Embedded gardens and hedges, pp. 16-21, 283-293."],
                        files: ["Alder (1995) embedded gardens 16to21.pdf", "Alder (1995) embedded gardens 283to293.pdf", "Alder book pp 283to293.pdf"])
        #expect(made.files == [])
        #expect(made.readings.first?.parts.map(\.label) == ["16to21", "283to293", "Alder book pp 283to293"])
    }

    /// Two texts of one author and year: each file goes by its title or chapter, and slides about a text are not the text.
    @Test func aFileGoesToTheReadingItNames() {
        let made = make(["Alder, A. (2022). Histoire des jardins", "Alder, A. (2022). Histoire des haies vives"],
                        files: ["Alder 2022 Histoire des haies vives.pdf", "Lecture on Alder 2022.pptx", "Alder 2022.pdf"])
        #expect(made.readings.map(\.files) == [[], [0]])
        #expect(made.files.map(\.element).sorted() == [1, 2])
        let chapters = make(["Birch, B. (2010) Hedges, ch. 3", "Birch, B. (2010) Hedges, ch. 9"], files: ["Birch 2010 ch 9.pdf", "Birch 2010 ch 3.pdf"])
        #expect(chapters.readings.map(\.files) == [[1], [0]])
    }

    /// Two uploads of one name can both be opened.
    @Test func filesOfOneNameBothHaveARow() {
        let made = make(["Alder, A. (2022). Hedges"], files: ["Alder 2022 Hedges.pdf", "Alder 2022 Hedges.pdf"])
        #expect(made.readings[0].parts.map(\.element) == [0, 1])
        #expect(made.readings[0].parts.map(\.label) == ["Copy 1", "Copy 2"] && made.readings[0].partsShareLine)
    }

    @Test func aFileNamedAfterAFileNamedAfterAnotherIsShown() {
        let files = ["Mock Quiz.pdf", "Mock Quiz spring.pdf", "Mock Quiz spring practice quiz answers.pdf"]
        let made = make(files: files).files
        #expect(made.map(\.element) == [0])
        #expect(made[0].others.map(\.label) == ["spring", "spring practice quiz answers"])
    }

    @Test func everyFileHasExactlyOnePlace() {
        let files = ["Lecture 7.pptx", "Exercise 3.pdf", "Exercise 3 Answers.pdf", "Alder 1995 part 2.pdf", "Alder 1995 part 1.pdf", "Notes.docx", "Notes.docx"]
        let made = make(["Alder, A. (1995) Embedded gardens", "Alder, A. (1995) Embedded gardens again"], files: files)
        let places = made.readings.flatMap(\.files) + made.files.flatMap { [$0.element] + $0.others.map(\.element) }
        #expect(places.sorted() == Array(files.indices))
        #expect(made.readings[0].files == [4, 3], "a book's parts are not in the order of their pages")
        #expect(made.files.first { $0.element == 1 }?.others.map(\.label) == ["Answers"])
    }

    /// A file named after its author and the book, with no year, is still the reading's when nothing else could be.
    @Test func aFileWithoutAYearGoesToTheOneReadingItFits() {
        let reading = "Alder, A. (2006), ‘Comparative gardens,’ in Birch, B., ed., The Example Handbook of Hedges, pp. 642-655."
        #expect(make([reading], files: ["ALDER EXAMPLE HB.pdf"]).readings.map(\.files) == [[0]])
        #expect(make([reading], files: ["ALDER EXAMPLE HB.pdf", "Alder handbook.pdf"]).readings.map(\.files) == [[]])
    }

    // MARK: Citations

    /// A total stands alone only where it can be of them all.
    @Test func aTotalAmongTheReadingsStaysInItsReading() {
        let made = make(["Alder (2020), ch. 5 (T 18 p)", "Birch (2021), ch. 9 (T 30 p)"]).readings
        #expect(made.map(\.total) == [nil, "T 30 p"] && made.map(\.totalsSeveral) == [false, true])
        #expect(words(made[0].runs) == "Alder (2020) (T 18 p)")
        // The last one's own pages, counted.
        #expect(make(["Alder (2020), pp. 1-8", "Birch (2021), pp. 11-24 (T 14 pp)"]).readings.map(\.total) == [nil, nil])
        #expect(make(["Birch (2021), pp. 11-24 (T 14 pp)"]).readings.map(\.total) == ["T 14 pp"])
    }

    @Test func aShortReadingsChapterStandsWithThePages() throws {
        let reading = try #require(make(["Readings: Alder (2020), chs. 5, 9 (T 36pp)"]).readings.first)
        #expect(reading.total == "T 36pp" && !reading.totalsSeveral)
        #expect(words(reading.runs) == "Alder (2020)")
        #expect(reading.pages.replacingOccurrences(of: "\u{A0}", with: " ") == "chs. 5, 9")
    }

    @Test func whereToReadHasAPlaceOfItsOwn() throws {
        let made = make(["Alder, A. (1995) Embedded gardens: a study of growth and decline. Example University Press, chapter 3, pp. 77-104"])
        let reading = try #require(made.readings.first)
        #expect(reading.pages.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{A0}", with: " ") == "chapter 3, pp. 77–104")
        #expect(words(reading.runs).hasPrefix("Alder, A. (1995) Embedded gardens"))
        #expect(!words(reading.runs).contains("77"))
        #expect(reading.runs.last?.isQuiet == true, "the publisher is as loud as the title")
    }

    /// A number, a span and a list move whole or not at all, however teachers write them.
    @Test(arguments: [
        ("Birch, B. (2023). Hedges, Kapitel 4–6, Seiten 13–28", "Kapitel 4–6, Seiten 13–28"),
        ("Birch, B. (2023). Hedges, chapter 5.2", "chapter 5.2"),
        ("Birch, B. (2023). Hedges, chapters 4 and 5", "chapters 4 and 5"),
        ("Birch, B. (2023). Hedges, kap. 4a, s. 72—91 og 118", "kap. 4a, s. 72–91 og 118"),
        ("Birch, B. (2023). Hedges, S. 13 ff.", "S. 13 ff."),
        ("Birch, B. (2023). Hedges, side 72 til 91", "side 72 til 91"),
        ("Birch, B. (2023). Hedges, pp. 3-9 and 2 articles", "pp. 3–9"),
        ("Birch, B. Hedges, chapter 4, 2023", "chapter 4"),
        ("Birch, B. (2023). Hedges, p12-40", "p12–40"),
        ("Birch, B. (2023). Hedges, S. 2010-2031", "S. 2010–2031"),
    ])
    func whereToReadMovesWhole(text: String, pages: String) throws {
        let reading = try #require(make([text]).readings.first)
        #expect(reading.pages.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{A0}", with: " ") == pages)
        #expect(words(reading.runs).contains("Hedges"))
    }

    /// An author's initial before the year, and a name with a number in it.
    @Test(arguments: [
        "Smith, S. 2010. The growth of gardens", "Hawthorn, J. S. 1848. Principles of planting",
        "Cedar, C. (2015) How p53 shapes a leaf", "Cedar, C. (2015) The p53-mediated growth of leaves",
    ])
    func whatOnlyLooksLikeAPageStaysInTheCitation(text: String) throws {
        let reading = try #require(make([text]).readings.first)
        #expect(words(reading.runs) == text && reading.pages.isEmpty)
    }

    /// Taken apart, the pages of one chapter stood beside the other.
    @Test(arguments: [
        "Alder (2010) Hedges, pp. 1-12 and chapter 3 pp. 45-70",
        "Alder (2010) Hedges, ch. 2 and ch. 5",
        "Alder (2010) Hedges, pp. 1-12 and chapter 3",
        "Alder (2010) Hedges, kap. 3 og s. 45-70",
        "Alder, A. (2010) Hedges and their owners. Example University Press, chapter 1, pp. 1-12, chapter 3, pp. 45-70",
    ])
    func aReadingInSeveralPlacesStaysAsWritten(text: String) throws {
        let reading = try #require(make([text]).readings.first)
        #expect(words(reading.runs) == text && reading.pages.isEmpty)
    }

    @Test func aShortReadingsPagesStandWithTheOthers() throws {
        let made = make(["Example handbook, pp. 12-40", "Read pp. 3-4", "Bring a calculator"])
        #expect(words(made.readings[0].runs) == "Example handbook")
        #expect(made.readings[0].pages.contains("12"))
        // Too little would be left to say what it is.
        #expect(words(made.readings[1].runs) == "Read pp. 3-4" && made.readings[1].pages.isEmpty)
        #expect(made.readings[2].mark == .none)
    }

    @Test func aRemarkStartsOnTheTitlesEdgeOnlyWhereNoReadingStandsBesideIt() {
        #expect(make(["as session 14"]).readings.map(\.standsAlone) == [true])
        #expect(make(["Example handbook, pp. 12-40", "as session 14"]).readings.map(\.standsAlone) == [false, false])
        #expect(make(["This week:", "as session 14"]).readings.map(\.standsAlone) == [false, false])
    }

    @Test func aLongListOfAuthorsIsShortenedAndKept() throws {
        let text = "Alder, A., Birch, B., Cedar, C., Dogwood, D., Elmwood, E. (1981) A theory of the size of gardens. Example Journal"
        let reading = try #require(make([text]).readings.first)
        #expect(words(reading.runs).hasPrefix("Alder, A., Birch, B. et al. (1981)"))
        #expect(words(reading.wholeRuns ?? []).contains("Elmwood, E. (1981)"))
        #expect(reading.text == text)
    }

    /// The parts of a citation move, but nothing the teacher wrote goes missing.
    @Test(arguments: [
        "Alder, A. (1995) Embedded gardens: a study of growth and decline. Example University Press, chapter 3, pp. 77-104",
        "Birch, B. and Cedar, C. (2004), 'Hedges and their owners', Example Journal of Gardens 12(3): 201-219",
        "Dogwood, D. 1987. The long border and other essays on planting. New York: Example Books. UNIT 4.1-4.3, 5",
        "Example handbook of gardens, kap. 4, s. 72-91 og 118, samt opgave 2 i arbejdsbogen til næste gang",
        "Elmwood, E. (2010) Soil: just pages 3-9, 14-20 (18 pp.), and the figure on p. 44 of the same chapter",
        "Firth, F. (1999) 1945-1970 in gardens. In: Gorse, G. (ed.) Example Reader. Example City: Example Forlag, 33-58",
        "Seminar workbook, exercise 2.", "Example handbook, pp. 12-40",
    ])
    func noLetterOrNumberIsLost(text: String) throws {
        let reading = try #require(make([text]).readings.first)
        func bag(_ text: String) -> [Character: Int] {
            text.lowercased().filter { $0.isLetter || $0.isNumber }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let shown = bag(words(reading.wholeRuns ?? reading.runs) + reading.pages + (reading.total ?? ""))
        let missing = bag(text).filter { shown[$0.key, default: 0] < $0.value }
        #expect(missing.isEmpty, "\(missing) of “\(text)” is not in “\(words(reading.runs))” and “\(reading.pages)”")
    }

    // MARK: What is already said

    @Test func aReadingWrittenInTheDescriptionIsReadThere() {
        #expect(make(["Read chapter four of the handbook"], note: "Before class: read chapter four of the handbook.").readings.isEmpty)
        let deep = "Before class, " + String(repeating: "think about hedges and gardens, ", count: 4) + "and read chapter four of the handbook."
        #expect(make(["Read chapter four of the handbook"], note: deep).readings.count == 1, "only an opened description shows it")
        #expect(make(["Obligatorisk:", "Example handbook"]).readings.map(\.text) == ["Obligatorisk:", "Example handbook"])
        #expect(make(["Readings:", "Example handbook"]).readings.map(\.text) == ["Example handbook"])
        #expect(make(["Required:", "Example handbook", "Optional:", "Example reader"]).readings.count == 4)
    }

    /// A file's fill is as wide as what it marks, and its words still break where the plan's height was computed for.
    @Test @MainActor func aFileRowIsAsWideAsItsWordsAndAsTallAsAcrossTheColumn() {
        let icon = NewCoursePlanLine.Icon(symbol: Symbol.course, tint: .gray), room: CGFloat = 420
        func size(_ line: NewCoursePlanLine, hugs: Bool) -> CGSize {
            NSHostingController(rootView: NewCoursePlanLineView(line: line, tokens: NewUITokens(scheme: .light), hover: nil, hugs: hugs))
                .sizeThatFits(in: CGSize(width: room, height: 2_000))
        }
        let short = NewCoursePlanLine(name: "Lecture 1", icon: icon, isHomework: false)
        #expect(size(short, hugs: false).width == room)
        #expect(size(short, hugs: true).width < 140)
        var source = NewCoursePlanLine(name: String(repeating: "Tides and shallow waters of the north, ", count: 6), icon: icon, isHomework: true)
        (source.isSource, source.limit) = (true, nil)
        let long = NewCoursePlanLine(name: String(repeating: "Field notes and sampling methods ", count: 9), icon: icon, isHomework: false)
        for line in [short, long, source] {
            #expect(size(line, hugs: true).height == size(line, hugs: false).height)
            #expect(size(line, hugs: true).width <= room)
        }
    }
}
