import Foundation
import LaerCore
import Testing
@testable import Laer

/// The two fixture-mode hooks `tools/live launch --pdf` relies on: a chosen PDF replaces the
/// fixture files, and the reader can open at launch.
@Suite(.serialized)
@MainActor
struct FixtureLiveCheckTests {
    private func resource(_ elementId: Int) -> Resource {
        Resource(elementId: elementId, elementType: "LearningToolElement", title: "Syllabus.pdf", courseId: 11)
    }

    @Test func chosenPDFIsServedInPlaceOfTheFixtureFiles() throws {
        let chosen = FileManager.default.temporaryDirectory.appending(path: "LiveCheck-\(UUID().uuidString).pdf")
        let bytes = FixtureFiles.pdf(title: "Chosen document")
        try bytes.write(to: chosen)
        defer { try? FileManager.default.removeItem(at: chosen) }

        for elementId in [702, 704] {
            let staged = try FixtureFiles.stage(resource(elementId), chosenPDF: chosen)
            defer { try? FileManager.default.removeItem(at: staged.file) }
            #expect(try Data(contentsOf: staged.file) == bytes)
            #expect(staged.contentType == "application/pdf")
        }
        #expect(throws: FileAcquirerError.self) { try FixtureFiles.stage(resource(703), chosenPDF: chosen) }
    }

    @Test func missingChosenPDFFailsInsteadOfServingTheFixture() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "Missing-\(UUID().uuidString).pdf")
        #expect(throws: (any Error).self) { try FixtureFiles.stage(resource(702), chosenPDF: missing) }
    }

    @Test func openReaderShowsTheFixtureSyllabus() async throws {
        try await withTestModel { model in
            await FixtureSession.openReader(in: model)
            let file = try #require(model.viewerItem?.fileURL)
            #expect(model.viewerItem?.title == "Syllabus.pdf")
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
}
