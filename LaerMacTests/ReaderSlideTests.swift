import AppKit
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderSlideTests {
    @Test func copiesTheCurrentSlideAsAnImage() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try readerFindFixture(pages: 2, landscape: true).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Before opening", forType: .string)

        let controller = PDFController(fileId: UUID().uuidString)
        #expect(!controller.copySlide(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "Before opening")
        await controller.load(url)
        controller.go(toPage: 0)
        #expect(controller.copySlide(to: pasteboard))
        let first = try #require(pasteboard.data(forType: .tiff))
        controller.go(toPage: 1)
        #expect(controller.copySlide(to: pasteboard))
        let second = try #require(pasteboard.data(forType: .tiff))
        #expect(first != second)
    }
}
