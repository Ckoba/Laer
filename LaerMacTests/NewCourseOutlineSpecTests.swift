import Foundation
import LaerCore
import Testing
@testable import Laer

@Suite struct NewCourseOutlineSpecTests {
    private func folder(_ id: Int, _ title: String) -> Resource {
        Resource(elementId: id, elementType: "Folder", title: title, courseId: 1)
    }

    private func file(_ id: Int, _ title: String) -> Resource {
        Resource(elementId: id, elementType: "LearningToolElement", title: title, courseId: 1)
    }

    /// Lecture slides (2 files), a loose syllabus-like file, Readings > Markets (1 file), plus two areas the site marks by nothing but their names.
    private var root: [Resource] {
        [
            folder(1, "Lecture slides"), file(2, "Course notes.pdf"), folder(3, "Readings"),
            folder(4, "Students’ files"), folder(5, "Course information"), folder(6, "Empty"),
            file(7, "Formula sheet.pdf"),
        ]
    }

    private var children: [String: [Resource]] {
        [
            folder(1, "").id: [file(10, "Week 1 slides.pptx"), file(11, "Example sheet.pdf")],
            folder(3, "").id: [folder(30, "Markets"), file(12, "Reading list.pdf")],
            folder(30, "").id: [file(31, "Krugman ch 8.pdf")],
            folder(6, "").id: [],
        ]
    }

    @Test func sortsSiblingsByCourseOrderNameKindAndSavedPresence() {
        let pdf = file(9, "Zebra.pdf")
        let slides = file(10, "Aardvark.pptx")
        let doc = file(11, "Baboon.docx")
        let listing = [doc, slides, pdf]
        let saved: Set = [pdf.id]
        #expect(NewCourseResourceSort.courseOrder.ordered(listing, descending: false, saved: saved) == listing)
        #expect(NewCourseResourceSort.courseOrder.ordered(listing, descending: true, saved: saved) == [pdf, slides, doc])
        #expect(NewCourseResourceSort.name.ordered(listing, descending: false, saved: saved) == [slides, doc, pdf])
        #expect(NewCourseResourceSort.kind.ordered(listing, descending: false, saved: saved) == [pdf, slides, doc])
        #expect(NewCourseResourceSort.savedFirst.ordered(listing, descending: false, saved: saved) == [pdf, slides, doc])
    }

    @Test func kindFilterOpensOnlyAncestorsOfMatchesAndSkipsHiddenFolders() {
        let markets = folder(30, "")
        let readings = folder(3, "")
        let handout = file(31, "")
        let rows = NewCourseOutline.rows(root: root, children: children, open: [], query: "",
                                         hidden: [folder(1, "").id], filter: .saved, saved: [handout.id])
        #expect(rows.compactMap { $0.resource?.id } == [readings.id, markets.id, handout.id])
        let link = Resource(elementId: 23, elementType: "WebLink", title: "Link.pdf")
        #expect(NewCourseResourceFilter.pagesAndLinks.includes(link, saved: []))
        #expect(!NewCourseResourceFilter.pdf.includes(link, saved: []))
        #expect(NewCourseResourceFilter.documents.includes(file(24, "Notes.docx"), saved: []))
        #expect(NewCourseResourceFilter.documents.includes(file(25, "Data.xlsx"), saved: []))
    }

    @Test func foldersOpenInPlaceAndItsFilesIndentOneLevel() {
        let open: Set<String> = [folder(3, "").id, folder(30, "").id]
        let rows = NewCourseOutline.rows(root: root, children: children, open: open, query: "")
        let summary = rows.map { "\($0.depth):\($0.resource?.title ?? "-")" }
        #expect(summary == [
            "0:Lecture slides", "0:Course notes.pdf", "0:Readings", "1:Markets", "2:Krugman ch 8.pdf",
            "1:Reading list.pdf", "0:Students’ files", "0:Course information", "0:Empty", "0:Formula sheet.pdf",
        ])
        #expect(rows[2].kind == .folder(isOpen: true))
        #expect(rows[0].kind == .folder(isOpen: false))
    }

    @Test func anOpenFolderWithNothingInItSaysSoAndOneNotLoadedYetShowsLoading() {
        let open: Set<String> = [folder(6, "").id, folder(1, "").id]
        let empty = NewCourseOutline.rows(root: root, children: children, open: open, query: "")
        #expect(empty.contains { $0.kind == .empty && $0.depth == 1 })
        let loading = NewCourseOutline.rows(root: root, children: [:], open: [folder(1, "").id], query: "")
        #expect(loading.contains { $0.kind == .loading })
    }

    @Test func searchFiltersInPlaceAndOpensFoldersThatHoldMatches() {
        let rows = NewCourseOutline.rows(root: root, children: children, open: [], query: "krug")
        #expect(rows.map { $0.resource?.title } == ["Readings", "Markets", "Krugman ch 8.pdf"])
        #expect(rows[0].kind == .folder(isOpen: true))
        #expect(rows[1].kind == .folder(isOpen: true))
    }

    @Test func searchMatchesAtWordStartsAndAFolderNameAloneLeavesItClosed() {
        // "exam" is not "example".
        #expect(NewCourseOutline.rows(root: root, children: children, open: [], query: "exam").isEmpty)
        let named = NewCourseOutline.rows(root: root, children: children, open: [], query: "lecture")
        #expect(named.map { $0.resource?.title } == ["Lecture slides"])
        #expect(named[0].kind == .folder(isOpen: false))
    }

    @Test func aClickOnASearchFolderOverridesItsAutomaticState() {
        let overrides = [folder(3, "").id: false]
        let rows = NewCourseOutline.rows(root: root, children: children, open: [], query: "krug", searchOverrides: overrides)
        #expect(rows.map { $0.resource?.title } == ["Readings"])
        #expect(rows[0].kind == .folder(isOpen: false))
    }

    @Test func noMatchesGivesNoRowsSoTheViewCanSayNoResults() {
        #expect(NewCourseOutline.rows(root: root, children: children, open: [], query: "photosynthesis").isEmpty)
    }

    @Test func aFolderHoldingItselfDoesNotLoopForever() {
        let loop = folder(1, "Loop")
        let rows = NewCourseOutline.rows(root: [loop], children: [loop.id: [loop, file(2, "A.pdf")]], open: [loop.id], query: "")
        #expect(rows.map { $0.resource?.title } == ["Loop", "A.pdf"])
    }

    @Test func rowIdentitiesAreUniqueWhenTheSameFileRepeats() {
        let rows = NewCourseOutline.rows(root: [file(1, "Slides.pdf"), file(1, "Slides.pdf")], children: [:], open: [], query: "")
        #expect(Set(rows.map(\.id)).count == 2)
    }
}
