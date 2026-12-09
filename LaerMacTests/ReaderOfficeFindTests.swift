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
}
