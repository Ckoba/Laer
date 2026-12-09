import Foundation
import Testing
@testable import Laer

@MainActor
struct SchoolLinksSpecTests {
    @Test func validatesSchoolLinkAndExamAddresses() throws {
        let id = UUID()
        let link = try #require(SchoolLinkEdits.link(
            id: id, title: "  Field atlas ", address: " example.itslearning.com/atlas ", symbol: Symbol.course
        ))
        #expect(link.id == id)
        #expect(link.title == "Field atlas")
        #expect(link.url?.absoluteString == "https://example.itslearning.com/atlas")
        #expect(link.symbol == Symbol.course)
        #expect(SchoolLinkEdits.link(id: id, title: " ", address: "example.itslearning.com", symbol: nil) == nil)
        #expect(SchoolLinkEdits.validatedAddress(" ftp://example.itslearning.com/file.pdf") == nil)
        #expect(SchoolLinkEdits.validatedAddress("https://name@example.itslearning.com/file.pdf") == nil)
        #expect(SchoolLinkEdits.validatedAddress("https://") == nil)
        #expect(SchoolLinkEdits.validatedAddress(" example.itslearning.com/exam.pdf ") == "example.itslearning.com/exam.pdf")
        #expect(SchoolLinkEdits.validatedAddress(" \n ") == "")
    }

    @Test func removeUndoAndReorderKeepTheSameLocalLinks() async throws {
        let transport = specTransport { _ in nil }
        try await withTestModel(transport: transport) { model in
            let portal = StudyLink(title: "Portal", address: "https://example.itslearning.com/portal")
            let library = StudyLink(title: "Library", address: "https://example.itslearning.com/library", symbol: Symbol.course)
            let atlas = StudyLink(title: "Atlas", address: "https://example.itslearning.com/atlas")
            model.studyLinks = [portal, library, atlas]
            var edits = SchoolLinkEdits()

            SchoolLinkEdits.move(atlas.id, to: library.id, in: &model.studyLinks)
            #expect(model.studyLinks == [portal, atlas, library])
            SchoolLinkEdits.move(atlas.id, to: library.id, in: &model.studyLinks)
            #expect(model.studyLinks == [portal, library, atlas])
            edits.remove(library.id, from: &model.studyLinks)
            #expect(model.studyLinks == [portal, atlas])
            #expect(edits.removed?.link == library)
            SchoolLinkEdits.move(atlas.id, to: portal.id, in: &model.studyLinks)
            edits.undoRemoval(in: &model.studyLinks)
            #expect(model.studyLinks == [atlas, library, portal])
            #expect(edits.removed == nil)
            edits.undoRemoval(in: &model.studyLinks)
            #expect(model.studyLinks == [atlas, library, portal])
            #expect(transport.writes.isEmpty)
        }
    }
}
