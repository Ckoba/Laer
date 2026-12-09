import AppKit
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderQuoteTests {
    @Test func formatsPlainTextAndLiteralMarkdownWithTheSameCitation() throws {
        let quote = try #require(ReaderQuote(text: " Tide *sample*\r\n\r\n# Take [notes] ",
                                            title: "Sampling [guide].pdf", pages: 2...3, course: "Field Methods"))
        #expect(quote.plainText == "Tide *sample*\n\n# Take [notes]\n\n— Sampling [guide].pdf, pp. 2–3 · Field Methods")
        #expect(quote.markdown == """
        > Tide \\*sample\\*
        >
        > \\# Take \\[notes\\]

        — Sampling \\[guide\\].pdf, pp. 2–3 · Field Methods
        """)
        #expect(ReaderQuote(text: "\n ", title: "Guide", pages: 1...1, course: nil) == nil)
    }

    @Test func copiesTheSelectionAndItsPageToBothPasteboardTypes() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try readerFindFixture(pages: 2).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Before selecting", forType: .string)

        let controller = PDFController(fileId: UUID().uuidString)
        await controller.load(url)
        #expect(!controller.copyQuote(title: "Reading.pdf", course: "Field Methods", to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "Before selecting")
        let page = try #require(controller.view.document?.page(at: 1))
        let selection = try #require(page.selection(for: NSRange(location: 0, length: 6)))
        controller.view.setCurrentSelection(selection, animate: false)
        #expect(controller.copyQuote(title: "Reading.pdf", course: "Field Methods", to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "Page 2\n\n— Reading.pdf, p. 2 · Field Methods")
        #expect(pasteboard.string(forType: ReaderQuote.markdownType) == "> Page 2\n\n— Reading.pdf, p. 2 · Field Methods")
    }

    @Test func citesThePrintedPageLabelWhenTheDocumentHasLabels() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try Self.labelledPDF().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = PDFController(fileId: UUID().uuidString)
        await controller.load(url)
        let document = try #require(controller.view.document)
        try #require(document.page(at: 1)?.label == "iv")
        let page = try #require(document.page(at: 1))
        let selection = try #require(page.selection(for: NSRange(location: 0, length: 4)))
        controller.view.setCurrentSelection(selection, animate: false)
        #expect(controller.copyQuote(title: "Reading.pdf", course: nil, to: pasteboard))
        #expect(pasteboard.string(forType: .string)?.hasSuffix("— Reading.pdf, p. iv") == true,
                "\(pasteboard.string(forType: .string) ?? "")")
    }

    /// Two pages whose labels are "iii" and "iv", written by hand because PDFKit cannot set labels.
    private static func labelledPDF() -> Data {
        func page(contents: Int) -> String {
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 540 760] /Contents \(contents) 0 R /Resources << /Font << /F1 3 0 R >> >> >>"
        }
        func stream(_ text: String) -> String {
            let body = "BT /F1 18 Tf 40 700 Td (\(text)) Tj ET"
            return "<< /Length \(body.utf8.count) >>\nstream\n\(body)\nendstream"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [0 << /S /r /St 3 >>] >> >>",
            "<< /Type /Pages /Kids [4 0 R 6 0 R] /Count 2 >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            page(contents: 5), stream("Alpha page"),
            page(contents: 7), stream("Beta page")
        ]
        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF"
        return Data(out.utf8)
    }
}
