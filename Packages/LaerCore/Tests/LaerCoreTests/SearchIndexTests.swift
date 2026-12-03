import Foundation
import Testing
@testable import LaerCore

@Suite struct SearchIndexTests {
    private func index() -> SearchIndex {
        var index = SearchIndex()
        index.replace(group: "a", with: [
            SearchHit(id: "1", kind: .material, title: "Økonomi slides.PPTX", courseId: 1),
            SearchHit(id: "2", kind: .plan, title: "Week 3 reading", detail: "macro economics", courseId: 2),
            SearchHit(id: "3", kind: .task, title: "Essay draft", courseId: 1),
        ])
        return index
    }

    @Test func matchesAcrossKindsIgnoringAccents() {
        #expect(index().search("okonomi", scope: .everywhere, activeCourseIds: []).map(\.id) == ["1"])
    }

    @Test func titleBeatsDetailAndAllWordsMustMatch() {
        #expect(index().search("reading macro", scope: .everywhere, activeCourseIds: []).map(\.id) == ["2"])
        #expect(index().search("essay missing", scope: .everywhere, activeCourseIds: []).isEmpty)
    }

    @Test func filtersByScopeKindAndFormat() {
        let index = index()
        #expect(index.search("e", scope: .course(2), activeCourseIds: []).map(\.id) == ["2"])
        #expect(index.search("e", scope: .activeCourses, activeCourseIds: [1]).allSatisfy { $0.courseId == 1 })
        #expect(index.search("", scope: .everywhere, activeCourseIds: [], fileExtension: "pptx").map(\.id) == ["1"])
        #expect(index.search("essay", scope: .everywhere, activeCourseIds: [], kinds: [.plan]).isEmpty)
    }

    @Test func replacingAGroupKeepsOthers() {
        var index = index()
        index.replace(group: "b", with: [SearchHit(id: "9", kind: .event, title: "Lecture")])
        index.replace(group: "a", with: [])
        #expect(index.count == 1)
    }

    @Test func preservesDistinctFilesWithTheSameNameAndDeduplicatesByIdentity() {
        var index = SearchIndex()
        let first = SearchHit(id: "material-17", kind: .material, title: "Notes.pdf", courseId: 1)
        let second = SearchHit(id: "material-28", kind: .material, title: "Notes.pdf", courseId: 1)
        index.replace(group: "plan", with: [first])
        index.replace(group: "folder", with: [first, second])

        let hits = index.search("notes", scope: .everywhere, activeCourseIds: [])
        #expect(hits.map(\.id) == [first.id, second.id])
    }

    @Test func exactTitleWinsAndWordsMayBeSeparatedByNewlines() {
        var index = SearchIndex()
        index.replace(group: "a", with: [
            SearchHit(id: "long", kind: .material, title: "CO2 Measurement Notes"),
            SearchHit(id: "exact", kind: .plan, title: "CO2 Measurement"),
        ])
        let hits = index.search("CO2\nmeasurement", scope: .everywhere, activeCourseIds: [])
        #expect(hits.map(\.id) == ["exact", "long"])
    }
}
