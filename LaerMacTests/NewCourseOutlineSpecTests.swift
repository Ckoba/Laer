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

    @Test func aFolderFoundByItsNameOpensToAllItHolds() {
        let root = [folder(3, "Seminars"), file(2, "Course notes.pdf")]
        let readings = folder(3, "").id, markets = folder(30, "").id
        func titles(_ overrides: [String: Bool]) -> [String?] {
            NewCourseOutline.rows(root: root, children: children, open: [], query: "seminars", searchOverrides: overrides).map { $0.resource?.title }
        }
        #expect(titles([:]) == ["Seminars"])
        #expect(titles([readings: true]) == ["Seminars", "Markets", "Reading list.pdf"])
        #expect(titles([readings: true, markets: true]) == ["Seminars", "Markets", "Krugman ch 8.pdf", "Reading list.pdf"])
    }

    @Test func aClickOnASearchFolderOverridesItsAutomaticState() {
        let overrides = [folder(3, "").id: false]
        let rows = NewCourseOutline.rows(root: root, children: children, open: [], query: "krug", searchOverrides: overrides)
        #expect(rows.map { $0.resource?.title } == ["Readings"])
        #expect(rows[0].kind == .folder(isOpen: false))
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

    @Test func kindSortClassifiesEachResourceOnce() {
        let extensions = ["pdf", "pptx", "docx", "xlsx", "mp4", "zip", "pdf"]
        let items: [Resource] = (0..<64).map { index in
            if index % 9 == 0 { return folder(index, "Week \(64 - index)") }
            if index % 11 == 0 { return Resource(elementId: 100 + index, elementType: "WebLink", title: "Link \(index)", courseId: 1) }
            if index % 13 == 0 { return Resource(elementId: 200 + index, elementType: "Page", title: "Page \(index)", courseId: 1) }
            return file(300 + index, "Reading \(64 - index).\(extensions[index % extensions.count])")
        }
        let saved = Set(items.prefix(16).map(\.id))

        for descending in [false, true] {
            var calls = 0
            _ = NewCourseResourceSort.kind.ordered(items, descending: descending, saved: saved) { resource in
                calls += 1
                return NewCourseResourceFilter.kind(for: resource)
            }
            #expect(calls == items.count)
        }

        for edge in [[], [items[0]]] {
            var calls = 0
            _ = NewCourseResourceSort.kind.ordered(edge, descending: false, saved: saved) { resource in
                calls += 1
                return NewCourseResourceFilter.kind(for: resource)
            }
            #expect(calls == 0)
        }

        for sort in [NewCourseResourceSort.courseOrder, .name, .savedFirst] {
            var calls = 0
            _ = sort.ordered(items, descending: false, saved: saved) { resource in
                calls += 1
                return NewCourseResourceFilter.kind(for: resource)
            }
            #expect(calls == 0)
        }
    }

    @Test func allSortModesMatchReferenceOrderAcrossKindsTiesFoldersAndDeepTrees() {
        var externalTool = file(81, "External tool.pdf")
        externalTool.learningToolId = 5
        let items: [Resource] = [
            file(10, "Lecture 10.pdf"),
            Resource(elementId: 80, elementType: "WebLink", title: "Syllabus.pdf", courseId: 1),
            folder(1, "Week 10"),
            file(30, "Notes.docx"),
            file(11, "Lecture 2.pdf"),
            file(50, "Recording.mp4"),
            Resource(elementId: 70, elementType: "Page", title: "Overview", courseId: 1),
            file(20, "Deck.pptx"),
            folder(2, "Week 2"),
            file(40, "Grades.xlsx"),
            file(12, "Lecture 2.pdf"), // exact title tie with elementId 11
            Resource(elementId: 61, elementType: "LearningToolElement", title: "Extensionless tool", courseId: 1, learningObjectId: 99),
            file(60, "Archive.zip"),
            externalTool,
            file(82, "Bare tool link"),
            folder(3, "Week 2"), // exact folder title tie with elementId 2
            file(21, "Deck.key"),
            file(31, "Notes.md"),
        ]

        func referenceRank(_ kind: NewCourseFileKind) -> Int {
            switch kind {
            case .folder: 0
            case .pdf: 1
            case .slides: 2
            case .document: 3
            case .sheet: 4
            case .video: 5
            case .other: 6
            case .page: 7
            case .link: 8
            }
        }

        func referenceOrder(_ resources: [Resource], sort: NewCourseResourceSort, descending: Bool, saved: Set<String>) -> [Resource] {
            if sort == .courseOrder { return descending ? Array(resources.reversed()) : resources }
            return resources.enumerated().sorted { lhs, rhs in
                let left = lhs.element, right = rhs.element
                switch sort {
                case .courseOrder, .name:
                    if left.isFolder != right.isFolder { return left.isFolder }
                case .kind:
                    let l = referenceRank(NewCourseResourceFilter.kind(for: left))
                    let r = referenceRank(NewCourseResourceFilter.kind(for: right))
                    if l != r { return descending ? l > r : l < r }
                case .savedFirst:
                    let l = saved.contains(left.id), r = saved.contains(right.id)
                    if l != r { return descending ? r : l }
                }
                let cmp = left.title.localizedStandardCompare(right.title)
                if cmp == .orderedSame { return lhs.offset < rhs.offset }
                return sort == .name && descending ? cmp == .orderedDescending : cmp == .orderedAscending
            }.map(\.element)
        }

        let savedSets: [Set<String>] = [[], [items[0].id, items[2].id, items[7].id, items[10].id]]
        for sort in NewCourseResourceSort.allCases {
            for descending in [false, true] {
                for saved in savedSets {
                    #expect(sort.ordered([], descending: descending, saved: saved).isEmpty)
                    #expect(sort.ordered([items[0]], descending: descending, saved: saved) == [items[0]])
                    #expect(
                        sort.ordered(items, descending: descending, saved: saved)
                            == referenceOrder(items, sort: sort, descending: descending, saved: saved)
                    )
                }
            }
        }

        // Deep tree outline orders both top-level and nested folder siblings identically.
        let nestedRoot = [folder(100, "Zeta"), folder(101, "Alpha"), file(102, "B.docx"), file(103, "A.pdf")]
        let nestedChildren: [String: [Resource]] = [
            folder(100, "").id: [file(201, "Slides.pptx"), folder(200, "Sub"), file(202, "Reading.pdf")],
            folder(200, "").id: [file(301, "Sheet.xlsx"), file(302, "Intro.pdf"), file(303, "Intro.pdf")],
            folder(101, "").id: [file(203, "Note.docx")],
        ]
        let openFolders = Set([folder(100, "").id, folder(101, "").id, folder(200, "").id])
        for descending in [false, true] {
            let rows = NewCourseOutline.rows(
                root: nestedRoot, children: nestedChildren, open: openFolders,
                query: "", sort: .kind, descending: descending
            )
            let expectedRoot = referenceOrder(nestedRoot, sort: .kind, descending: descending, saved: [])
            let expectedTopLevel = rows.filter { $0.depth == 0 }.compactMap(\.resource)
            #expect(expectedTopLevel == expectedRoot)
            let expectedLeaf = referenceOrder(nestedChildren[folder(200, "").id]!, sort: .kind, descending: descending, saved: [])
            let actualLeaf = rows.filter { $0.depth == 2 }.compactMap(\.resource)
            #expect(actualLeaf == expectedLeaf)
        }
    }
}
