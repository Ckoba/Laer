import Foundation
import PDFKit
import Testing
@testable import Laer

/// The Office conversion owner against a fake Quick Look helper that writes synthetic slide HTML.
@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct OfficeConversionsSpecTests {
    @Test func convertingThenConvertedRecordsThePDFOnce() async throws {
        try await withOffice { office, helper, files in
            helper.holdsReplies = true
            let source = try files.office("Slides.pptx")
            let job = office.start(source, id: "slides")

            #expect(office.isConverting("slides"))
            #expect(office.job(for: "slides", source: source) === job)
            #expect(office.start(source, id: "slides") === job)
            #expect(office.converted["slides"] == nil)

            try await helper.waitForRequests(1)
            helper.releaseHeld(succeeding: true)
            let pdf = try await office.convert(source, id: "slides")

            #expect(office.converted["slides"] == pdf)
            #expect(!office.isConverting("slides"))
            #expect(office.failed.isEmpty)
            #expect(job.isFinished)
            #expect(PDFDocument(url: pdf)?.pageCount == 2)
            #expect(helper.requestCount == 1)

            // The cached copy serves later requests without the helper.
            #expect(try await office.convert(source, id: "slides") == pdf)
            #expect(helper.requestCount == 1)
        }
    }

    @Test func progressivePreviewKeepsTheBackingDocumentForEachPage() async throws {
        try await withOffice { office, _, files in
            let source = try files.office("Slides.pptx")
            let job = office.start(source, id: "slides")
            _ = try await job.result()

            let controller = PDFController(fileId: "slides")
            autoreleasepool { controller.showPages(from: job) }
            let document = try #require(controller.view.document)
            #expect(document.pageCount == 2)
            for index in 0..<document.pageCount {
                let page = try #require(document.page(at: index))
                #expect(page.pageRef?.document != nil)
            }
        }
    }

    @Test func cachedPDFIsRecordedWithoutConverting() async throws {
        try await withOffice { office, helper, files in
            let source = try files.office("Reading.docx")
            let pdf = try await office.convert(source, id: "reading")
            office.reset()
            #expect(office.converted.isEmpty)

            #expect(office.cachedPDF(for: source, id: "reading") == pdf)
            #expect(office.converted["reading"] == pdf)
            #expect(helper.requestCount == 1)
        }
    }

    @Test func slideTextFitsItsOwnBoxWithoutShrinkingOtherShapes() async throws {
        // Quick Look emits a fixed-height table for vertically centred titles and
        // a stack of paragraphs for the body, even when PowerPoint used AutoFit.
        let preview = """
            <html><style>
            .slide {position:relative;overflow:hidden;width:640px;height:360px}
            p {margin:0;line-height:1.08;font-family:Calibri;font-size:28px}
            </style><body><div class="slide">
            <div style="position:absolute;left:20px;top:10px;width:590px;height:70px">
            <div style="display:table;width:590px;height:70px"><div style="display:table-cell;vertical-align:middle">
            <p style="font: bold 36px Arial"><br>Geology and the changing landscape</p>
            </div></div></div>
            <div style="position:absolute;left:20px;top:90px;width:590px;height:210px"><div>
            \((1...12).map { "<p><span>Observation number \($0)</span></p>" }.joined())
            </div></div>
            <div style="position:absolute;left:20px;top:310px;width:590px;height:50px">
            <div><p style="font:24px Arial">Source notes</p></div></div>
            </div></body></html>
            """
        try await withOffice(preview: preview) { office, _, files in
            let source = try files.office("Fieldwork.pptx")
            let pdf = try await office.convert(source, id: "fieldwork")
            let document = try #require(PDFDocument(url: pdf))
            let page = try #require(document.page(at: 0))
            func selection(_ text: String) throws -> PDFSelection {
                try #require(document.findString(text, withOptions: []).first)
            }
            let title = try selection("landscape")
            let first = try selection("Observation number 1")
            let last = try selection("Observation number 12")
            let notes = try selection("Source notes")
            #expect(title.bounds(for: page).minY > first.bounds(for: page).maxY)
            #expect(last.bounds(for: page).minY > notes.bounds(for: page).maxY)
            let font = try #require(first.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(!font.fontName.contains("Times"))
            let unchanged = try #require(notes.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(abs(unchanged.pointSize - 24) < 0.1)
        }
    }

    @Test func slidesRegenerateOldPreviewsAndKeepOriginalFileActions() async throws {
        try await withOffice { office, helper, files in
            let source = try files.office("Fieldwork.pptx")
            let old = source.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Cache/deck/Fieldwork.pptx.pdf")
            try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: old)
            let pdf = try await office.convert(source, id: "deck")
            #expect(helper.requestCount == 1)
            #expect(PDFDocument(url: pdf)?.pageCount == 2)
            office.setShowsOriginal(true, for: "deck")
            #expect(office.shownURL(id: "deck", source: source) == source)
            #expect(office.quickLookURL(id: "deck", source: source) == pdf)
            let other = try files.office("Other.pptx")
            #expect(office.quickLookURL(id: "deck", source: other) == other)
        }
    }

    @Test func wordPreviewPageHeightDoesNotAddABlankPage() async throws {
        // Quick Look pads its short Word previews to a full page using a wrapper div.
        let preview = """
            <html><body><div style="overflow:hidden;position:relative;width:440px;
            padding:50px 80px;min-height:844px">
            <p>First fixture paragraph.</p><p>Second fixture paragraph.</p>
            </div></body></html>
            """
        try await withOffice(preview: preview) { office, _, files in
            let source = try files.office("Reading.docx")
            let url = try await office.convert(source, id: "reading")
            let pdf = try #require(PDFDocument(url: url))
            #expect(pdf.pageCount == 1)
            #expect(pdf.page(at: 0)?.string?.contains("Second fixture paragraph.") == true)
        }
    }

    @Test func wordPreviewBottomPaddingDoesNotSpillOntoABlankPage() async throws {
        // Text that ends inside the wrapper's bottom padding must not push that padding onto a new page.
        let lines = (1...20).map { "<p style=\"margin:0;height:30px\">Fixture line \($0).</p>" }.joined()
        let preview = """
            <html><body><div style="overflow:hidden;position:relative;width:440px;
            padding:50px 80px;min-height:844px">\(lines)</div></body></html>
            """
        try await withOffice(preview: preview) { office, _, files in
            let source = try files.office("Filled.docx")
            let url = try await office.convert(source, id: "filled")
            let pdf = try #require(PDFDocument(url: url))
            #expect(pdf.pageCount == 1)
            #expect(pdf.page(at: 0)?.string?.contains("Fixture line 20.") == true)
        }
    }

    @Test func failureIsRememberedUntilTheFileIsTriedAgain() async throws {
        try await withOffice { office, helper, files in
            helper.succeeds = false
            let source = try files.office("Slides.pptx")
            await #expect(throws: (any Error).self) { try await office.convert(source, id: "slides") }

            #expect(office.failed == ["slides"])
            #expect(office.converted["slides"] == nil)
            #expect(!office.isConverting("slides"))

            helper.succeeds = true
            let job = office.start(source, id: "slides")
            #expect(office.failed.isEmpty)
            let pdf = try await job.result()
            #expect(office.converted["slides"] == pdf)
            #expect(office.failed.isEmpty)
        }
    }

    @Test func invalidatingAConvertedFileRemovesItsPDF() async throws {
        try await withOffice { office, helper, files in
            let source = try files.office("Slides.pptx")
            let pdf = try await office.convert(source, id: "slides")

            office.invalidate("slides")

            #expect(office.converted["slides"] == nil)
            #expect(!FileManager.default.fileExists(atPath: pdf.path))
            #expect(office.cachedPDF(for: source, id: "slides") == nil)
            _ = try await office.convert(source, id: "slides")
            #expect(helper.requestCount == 2)
        }
    }

    @Test func invalidatingAFailedFileForgetsTheFailure() async throws {
        try await withOffice { office, helper, files in
            helper.succeeds = false
            let source = try files.office("Slides.pptx")
            _ = try? await office.convert(source, id: "slides")
            #expect(office.failed == ["slides"])

            office.invalidate("slides")
            #expect(office.failed.isEmpty)
        }
    }

    @Test func invalidatingDuringConversionCancelsWithoutRecordingAnOutcome() async throws {
        try await withOffice { office, helper, files in
            helper.holdsReplies = true
            let source = try files.office("Slides.pptx")
            let job = office.start(source, id: "slides")
            try await helper.waitForRequests(1)

            office.invalidate("slides")

            #expect(!office.isConverting("slides"))
            await #expect(throws: (any Error).self) { try await job.result() }
            #expect(office.converted["slides"] == nil)
            #expect(office.failed.isEmpty)
            helper.releaseHeld(succeeding: true)
        }
    }

    @Test func aNewSourceReplacesTheJobInFlight() async throws {
        try await withOffice { office, helper, files in
            helper.holdsReplies = true
            let first = try files.office("Old.pptx")
            let second = try files.office("New.pptx")
            let old = office.start(first, id: "slides")
            try await helper.waitForRequests(1)

            let replacement = office.start(second, id: "slides")
            #expect(replacement !== old)
            #expect(office.job(for: "slides", source: first) == nil)
            await #expect(throws: (any Error).self) { try await old.result() }
            #expect(office.failed.isEmpty)

            try await helper.waitForRequests(2)
            helper.releaseHeld(succeeding: true)
            let pdf = try await replacement.result()
            #expect(office.converted["slides"] == pdf)
            #expect(pdf.lastPathComponent == "New.pptx.pdf")
        }
    }

    @Test func aPDFOfAReplacementIsNotShownForTheFileItReplaced() async throws {
        try await withOffice { office, _, files in
            let first = try files.office("Old.docx")
            _ = try await office.convert(first, id: "reading")

            // Save newer copy: the old file goes, and the replacement converts in the background.
            office.invalidate("reading")
            try FileManager.default.removeItem(at: first)
            let second = try files.office("New.docx")
            let pdf = try await office.convert(second, id: "reading")

            // A tab still on the old file must not pair the new PDF with an original that is gone.
            #expect(office.shownURL(id: "reading", source: first) == first)
            #expect(office.shownURL(id: "reading", source: second) == pdf)
            office.setShowsOriginal(true, for: "reading")
            #expect(office.shownURL(id: "reading", source: second) == second)
        }
    }

    @Test func resetCancelsJobsAndForgetsEverything() async throws {
        try await withOffice { office, helper, files in
            helper.succeeds = false
            let failing = try files.office("Broken.pptx")
            _ = try? await office.convert(failing, id: "broken")
            helper.succeeds = true
            let converted = try files.office("Reading.docx")
            let pdf = try await office.convert(converted, id: "reading")
            helper.holdsReplies = true
            let running = try files.office("Slides.pptx")
            let job = office.start(running, id: "slides")
            try await helper.waitForRequests(3)

            office.reset()

            await #expect(throws: (any Error).self) { try await job.result() }
            #expect(office.converted.isEmpty)
            #expect(office.failed.isEmpty)
            #expect(!office.isConverting("slides"))
            // Cached PDFs stay until the account's files are removed.
            #expect(FileManager.default.fileExists(atPath: pdf.path))
            office.removeCachedFiles()
            #expect(!FileManager.default.fileExists(atPath: pdf.path))
            helper.releaseHeld(succeeding: true)
        }
    }

    @Test(arguments: [
        ("Slides.pptx", true), ("Slides.PPT", true), ("Deck.key", true), ("Show.ppsx", true), ("Show.pps", true),
        ("Essay.docx", true), ("Essay.DOC", true),
        ("Sheet.xlsx", false), ("Deck.odp", false), ("Notes.rtf", false), ("Reading.pdf", false), ("Slides", false),
    ])
    func convertibleKinds(name: String, converts: Bool) {
        #expect(OfficeConversions.converts(named: name) == converts)
        #expect(OfficeConversions.converts(URL(fileURLWithPath: "/tmp/" + name)) == converts)
    }

    // MARK: - Harness

    private struct Files {
        let root: URL

        func office(_ name: String) throws -> URL {
            let url = root.appending(path: name)
            try Data("Synthetic Office file".utf8).write(to: url)
            return url
        }
    }

    @Test func pdfsFromEarlierVersionsGoAndCurrentOnesStay() throws {
        let caches = FileManager.default.temporaryDirectory.appending(path: "LaerOfficeSpec-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: caches) }
        let root = caches.appending(path: "ConvertedOffice", directoryHint: .isDirectory)
        func pdf(_ path: String) throws -> URL {
            let url = caches.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("%PDF".utf8).write(to: url)
            return url
        }
        let old = [try pdf("ConvertedOffice/deck/a.pptx.pdf"), try pdf("ConvertedSlides/a/a.pdf")]
        let current = [try pdf("ConvertedOffice/deck/slides-v2/a.pptx.pdf"), try pdf("ConvertedOffice/notes/word-v2/b.docx.pdf")]
        OfficeConversions.removeSuperseded(in: root)
        #expect(old.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(current.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    private func withOffice(preview: String? = nil, _ body: (OfficeConversions, FakePreviewHelper, Files) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerOfficeSpec-\(UUID().uuidString)", directoryHint: .isDirectory)
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let helper = FakePreviewHelper(preview: preview)
        let listener = NSXPCListener.anonymous()
        listener.delegate = helper
        listener.resume()
        let endpoint = Endpoint(listener.endpoint)
        let office = OfficeConversions(cacheRoot: root.appending(path: "Cache", directoryHint: .isDirectory)) {
            NSXPCConnection(listenerEndpoint: endpoint.value)
        }
        defer {
            office.reset()
            helper.releaseHeld(succeeding: false)
            listener.invalidate()
            try? FileManager.default.removeItem(at: root)
        }
        try await body(office, helper, Files(root: sources))
    }
}

private struct Endpoint: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
    init(_ value: NSXPCListenerEndpoint) { self.value = value }
}

/// Stands in for `LaerQuickLookService`: writes a two-slide `Preview.html`, fails, or holds its reply.
private final class FakePreviewHelper: NSObject, NSXPCListenerDelegate, QuickLookPreviewing, @unchecked Sendable {
    private let preview: String?
    private let lock = NSLock()
    private var _succeeds = true
    private var _holdsReplies = false
    private var _requestCount = 0
    private var held: [(output: String, reply: (Bool) -> Void)] = []

    init(preview: String? = nil) { self.preview = preview }

    var succeeds: Bool {
        get { lock.withLock { _succeeds } }
        set { lock.withLock { _succeeds = newValue } }
    }

    var holdsReplies: Bool {
        get { lock.withLock { _holdsReplies } }
        set { lock.withLock { _holdsReplies = newValue } }
    }

    var requestCount: Int { lock.withLock { _requestCount } }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: QuickLookPreviewing.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func preparePreview(reply: @escaping () -> Void) { reply() }

    func writePreview(sourcePath: String, outputPath: String, reply: @escaping (Bool) -> Void) {
        let (holds, succeeds) = lock.withLock {
            _requestCount += 1
            if _holdsReplies { held.append((outputPath, reply)) }
            return (_holdsReplies, _succeeds)
        }
        guard !holds else { return }
        reply(succeeds && write(into: outputPath))
    }

    func releaseHeld(succeeding: Bool) {
        let pending = lock.withLock {
            defer { held = []; _holdsReplies = false }
            return held
        }
        for request in pending { request.reply(succeeding && write(into: request.output)) }
    }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while requestCount < count {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func write(into output: String) -> Bool {
        let html = preview ?? """
            <html><body style="margin:0">
            <div class="slide" style="width:320px;height:240px;background:#ddd">One</div>
            <div class="slide" style="width:320px;height:240px;background:#eee">Two</div>
            </body></html>
            """
        let url = URL(fileURLWithPath: output).appending(path: "Preview.html")
        return (try? Data(html.utf8).write(to: url)) != nil
    }
}
