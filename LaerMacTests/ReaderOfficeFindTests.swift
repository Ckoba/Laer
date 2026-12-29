import Foundation
import PDFKit
import Testing
@testable import Laer

@MainActor
private final class FakeOfficePreview: OfficePreviewSource {
    var coverPDF: Data?
    var capturedPages: [Data] = []
    var isFinished = false
}

/// While an Office preview is still converting, each new page must not restart Find, which would
/// reset the count and send the reader back to the first match.
@MainActor
struct ReaderOfficeFindTests {
    private let page = readerFindFixture(pages: 1)

    @Test func appendingPagesDoesNotRestartFindUntilConversionFinishes() {
        let office = FakeOfficePreview()
        office.capturedPages = [page]
        let controller = PDFController(fileId: "office-find-\(UUID())")
        controller.showPages(from: office)
        #expect(controller.pageCount == 1)
        let watched = controller.findRevision

        office.capturedPages.append(page)
        controller.showPages(from: office)
        office.capturedPages.append(page)
        controller.showPages(from: office)
        #expect(controller.pageCount == 3)
        #expect(controller.findRevision == watched)

        // The thumbnails still redraw for each page.
        #expect(controller.revision > watched)

        office.isFinished = true
        controller.showPages(from: office)
        #expect(controller.findRevision == controller.revision)
    }

    /// A finished file shorter than its preview has no page where the reader was.
    @Test func aFinishedFileWithoutThePageInViewStillEndsThePreview() async throws {
        let office = FakeOfficePreview()
        office.capturedPages = [page, page, page]
        let controller = PDFController(fileId: "office-short-\(UUID())")
        controller.view.frame = CGRect(x: 0, y: 0, width: 500, height: 600)
        controller.showPages(from: office)
        controller.go(toPage: 2)
        try #require(controller.view.currentPage === controller.view.document?.page(at: 2))
        #expect(!controller.allowsRotation)
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try page.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let watched = controller.findRevision
        await controller.load(url)
        #expect(controller.pageCount == 1)
        #expect(controller.allowsRotation)
        #expect(controller.findRevision > watched, "Find still holds the preview")
        let shown = controller.view.document
        await controller.load(url)
        #expect(controller.view.document === shown, "the finished file was still taken for a preview")
    }
}
