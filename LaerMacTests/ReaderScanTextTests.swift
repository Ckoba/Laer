import AppKit
import PDFKit
import Testing
@testable import Laer

/// Recognised text on scans whose drawing leaves a scale on. The pages are invented.
@MainActor struct ReaderScanTextTests {
    static let scale = CGAffineTransform(scaleX: 0.24, y: 0.24)
    static let resets = "q 0.24 0 0 0.24 0 0 cm q 2479.1667 0 0 3508.3333 0 0 cm /Im Do Q Q"
    static let leaves = "0.24 0 0 0.24 0 0 cm q 2479.1667 0 0 3508.3333 0 0 cm /Im Do Q"

    private func leftover(_ drawing: String, forms: [String] = []) throws -> CGAffineTransform? {
        let data = try ReaderScanFixture.pages([drawing], forms: forms)
        let document = try #require(LaerPDFDocument(data: data))
        let page = try #require(document.page(at: 0)?.pageRef)
        return ReaderPDFLeftoverTransform.on(page)
    }

    @Test func onlyAScanThatLeavesAScaleOnIsCorrected() throws {
        #expect(try leftover(Self.leaves) == Self.scale)
        #expect(try leftover("q " + Self.leaves) == Self.scale, "a saved state that is never restored")
        #expect(try leftover(Self.leaves + " Q") == Self.scale, "a restore with nothing saved")
        #expect(try leftover(Self.resets) == nil)
        #expect(try leftover(Self.leaves + " BT /F 12 Tf (Tide) Tj ET") == nil, "text of its own")
        #expect(try leftover("0.24 0 0 0.24 0 0 cm 0 0 900 900 re f") == nil, "no picture")
        #expect(try leftover("595 0 0 842 0 0 cm /Im Do") == nil, "too large to correct")
        #expect(try leftover("1 0 0 -1 0 842 cm q 595 0 0 -842 0 842 cm /Im Do Q") == nil, "upside down")
    }

    /// A page is corrected only when all of it was read: what was not read could be text.
    @Test func aFormThatIsNotReadLeavesThePageAsItIs() throws {
        let text = "BT /F 12 Tf (Tide) Tj ET"
        func nested(_ levels: Int) -> [String] { (1..<levels).map { "/Fm\($0) Do" } + [text] }
        #expect(try leftover(Self.leaves + " /Fm0 Do", forms: ["0 0 9 9 re f"]) == Self.scale, "a form without text")
        #expect(try leftover(Self.leaves + " /Fm0 Do", forms: nested(3)) == nil, "text in a form")
        #expect(try leftover(Self.leaves + " /Fm0 Do", forms: nested(20)) == nil, "text deeper than is read")
        #expect(try leftover(Self.leaves + " /Gone Do") == nil, "a form that is not in the file")
        #expect(try leftover(Self.leaves + " /Fm0 Do", forms: ["/Gone Do"]) == nil, "the same inside a form")
    }

    /// Ten forms that each show the next one four times are over a million visits. Without a limit that ends in a wrong
    /// answer here, and with more forms never.
    @Test(.timeLimit(.minutes(1))) func formsThatMultiplyAreGivenUp() throws {
        let forms = (1..<10).map { Array(repeating: "/Fm\($0) Do", count: 4).joined(separator: " ") } + ["/Im Do /Im Do"]
        let document = try #require(PDFDocument(data: try ReaderScanFixture.pages([Self.leaves + " /Fm0 Do"], forms: forms)))
        let page = try #require(document.page(at: 0)?.pageRef)
        #expect(ReaderPDFLeftoverTransform.on(page) == nil)
        // The pictures met on the way are kept, up to the limit.
        let pictures = ReaderPDFRasterImage.on(page).count
        #expect(pictures > 0 && pictures <= 20_000)
    }

    /// A plot can draw each of its points as a form, next to a photo drawn before or after them. Past the limit the photo
    /// is still a photo on the dark page, but the page is no longer known well enough to correct.
    @Test(arguments: [5_000, 20_001]) func aPageWithManyFormsKeepsItsPictures(points: Int) throws {
        let plot = String(repeating: "/Fm0 Do ", count: points)
        for drawing in [Self.leaves + " " + plot, "0.24 0 0 0.24 0 0 cm " + plot + "q 2479.1667 0 0 3508.3333 0 0 cm /Im Do Q"] {
            let document = try #require(PDFDocument(data: try ReaderScanFixture.pages([drawing], forms: ["0 0 2 2 re f"])))
            let page = try #require(document.page(at: 0)?.pageRef)
            #expect(ReaderPDFRasterImage.on(page).count == 1)
            #expect(ReaderPDFLeftoverTransform.on(page) == (points > 20_000 ? nil : Self.scale))
        }
    }

    @Test func aLockedScanIsReadOnceItIsUnlocked() throws {
        let plain = try #require(PDFDocument(data: try ReaderScanFixture.pages([Self.leaves])))
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(plain.write(to: url, withOptions: [.userPasswordOption: "tide", .ownerPasswordOption: "gauge"]))
        let document = try #require(LaerPDFDocument(url: url))
        #expect(document.isLocked)
        #expect(document.unlock(withPassword: "tide"))
        let page = try #require(document.page(at: 0)?.pageRef)
        #expect(ReaderPDFLeftoverTransform.on(page) == Self.scale)
    }

    /// PDFKit scales the text it adds by what the drawing left on, so the box it measures the text against has to
    /// cancel that out, and only while it adds the text.
    @Test(arguments: ["", "/CropBox[30 40 565 802]", "/Rotate 90", "/Rotate 180", "/Rotate 270"])
    func thePageBoxCancelsTheScaleOnlyWhileTextIsAdded(extra: String) throws {
        let data = try ReaderScanFixture.pages([Self.leaves, Self.resets], extra: extra)
        let document = try #require(LaerPDFDocument(data: data))
        for index in 0..<2 {
            let page = try #require(document.page(at: index))
            for box in [PDFDisplayBox.mediaBox, .cropBox] {
                let shown = page.bounds(for: box)
                let whileAdding = ReaderPDFScanText.adding(to: page) { page.bounds(for: box) }
                let landed = index == 0 ? whileAdding.applying(Self.scale) : whileAdding
                #expect(abs(landed.minX - shown.minX) < 0.001 && abs(landed.minY - shown.minY) < 0.001)
                #expect(abs(landed.width - shown.width) < 0.001 && abs(landed.height - shown.height) < 0.001)
                #expect(page.bounds(for: box) == shown)
            }
        }
        // Another page asked for meanwhile keeps its own box.
        let first = try #require(document.page(at: 0)), second = try #require(document.page(at: 1))
        #expect(ReaderPDFScanText.adding(to: first) { second.bounds(for: .mediaBox) } == second.bounds(for: .mediaBox))
    }

    /// If this fails after a macOS update, PDFKit's private method changed and scans are back to PDFKit's own placing.
    @Test(.enabled(if: NSClassFromString("PDFPageAnalyzerV2") != nil))
    func pdfKitsMethodThatAddsTheTextIsAsExpected() throws {
        #expect(ReaderPDFScanText.isInstalled)
        #expect(!ReaderPDFScanText.hasAddMethod(NSObject.self))
    }
}

/// The same with PDFKit's real text recognition, which not every Mac has. Off unless asked for:
/// `LAER_SCAN_TEXT_PROBE=1 just app-test ReaderScanTextProbeTests`. Prints `[SCANTEXT]` lines. The first run waits for
/// macOS to prepare its recognition.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LAER_SCAN_TEXT_PROBE"] != nil))
struct ReaderScanTextProbeTests {
    private func lines(_ page: PDFPage) -> [CGRect] {
        page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))?.selectionsByLine().map { $0.bounds(for: page) } ?? []
    }

    private func recognised(_ page: PDFPage) -> Bool {
        page.responds(to: NSSelectorFromString("didPerformOCR")) && page.value(forKey: "didPerformOCR") as? Bool == true
    }

    /// Shows each page until PDFKit has read it. Never waits in a run loop of its own: what is sent to the main queue would
    /// stay unheard until the test ends.
    private func read(_ document: PDFDocument, dark: Bool = false,
                      shown: (LaerPDFView) -> Void = { _ in }) async throws -> (LaerPDFView, NSWindow) {
        let view = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 700, height: 900))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.contentView = view
        window.orderBack(nil)
        view.autoScales = true
        view.setPageAppearance(dark ? .dark : .light)
        view.show(document)
        shown(view)
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            view.go(to: page)
            let end = Date(timeIntervalSinceNow: 40)
            while !recognised(page), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
            // The page counts as read a moment before its text is there.
            while page.numberOfCharacters == 0, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
            try #require(recognised(page) && page.numberOfCharacters > 0, "PDFKit never read page \(index)")
        }
        return (view, window)
    }

    @Test(arguments: ["", "/Rotate 90", "/Rotate 180", "/Rotate 270", "/CropBox[30 40 565 802]"], [false, true])
    func theTextLandsAlikeWhetherOrNotTheScaleIsReset(extra: String, dark: Bool) async throws {
        let data = try ReaderScanFixture.pages([ReaderScanTextTests.leaves, ReaderScanTextTests.resets], extra: extra)
        let document = try #require(LaerPDFDocument(data: data))
        try await expectAlike(document, extra, dark: dark)
    }

    /// The student stays on the only page, so nothing but the text's arrival can bring the links.
    @Test func aOnePageScanGetsItsCitationLinksOnceItIsRead() async throws {
        let data = try ReaderScanFixture.pages([ReaderScanTextTests.leaves], firstLine: "The marsh grew slowly, see Lind (2021, p. 2) on this.")
        let document = try #require(LaerPDFDocument(data: data))
        var citations: ReaderCitationLinks?
        let (view, window) = try await read(document) { view in
            citations = ReaderCitationLinks(view: view)
            citations?.configure(readings: [ReaderCitationTests.reading], isSlideDeck: true) { _ in }
        }
        defer { citations?.remove(); view.tearDown(); window.close() }
        let page = try #require(document.page(at: 0))
        let end = Date(timeIntervalSinceNow: 3)
        while citations?.hasLinks != true, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        let links = page.annotations.filter { $0.type == "Link" }
        print("[SCANTEXT] links", links.map(\.bounds), "text", page.string?.prefix(80) ?? "")
        #expect(links.map(\.contents) == ["Lind (2021, p. 2)"])
        // The first line is drawn 60 pt from the left and 60 pt down.
        #expect(links.allSatisfy { abs($0.bounds.midY - 786) < 8 && $0.bounds.minX > 180 && $0.bounds.height > 8 })
    }

    private func expectAlike(_ document: LaerPDFDocument, _ name: String, dark: Bool) async throws {
        let (view, window) = try await read(document, dark: dark)
        defer { view.tearDown(); window.close() }
        let left = try #require(document.page(at: 0)), reset = try #require(document.page(at: 1))
        func extent(_ page: PDFPage) -> CGRect { lines(page).reduce(.null) { $0.union($1) } }
        let a = extent(left), b = extent(reset)
        print("[SCANTEXT]", name, dark ? "dark" : "light", "left on", a, "reset", b)
        #expect(!b.isEmpty)
        #expect(abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1)
    }

    @Test func theTextLandsAlikeInALockedFileOnceItIsUnlocked() async throws {
        let plain = try #require(PDFDocument(data: try ReaderScanFixture.pages([ReaderScanTextTests.leaves, ReaderScanTextTests.resets])))
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(plain.write(to: url, withOptions: [.userPasswordOption: "tide", .ownerPasswordOption: "gauge"]))
        let document = try #require(LaerPDFDocument(url: url))
        try #require(document.isLocked && document.unlock(withPassword: "tide"))
        try await expectAlike(document, "unlocked", dark: false)
    }

    /// A note written through the reader's own code, on both pages once they are read.
    @Test func aNoteLandsWhereItWasPutAndIsKept() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(component: "Scan.pdf")
        let bytes = try ReaderScanFixture.pages([ReaderScanTextTests.leaves, ReaderScanTextTests.resets])
        try bytes.write(to: url)
        let document = try #require(LaerPDFDocument(url: url))
        let (view, window) = try await read(document)
        defer { view.tearDown(); window.close() }
        let markup = ReaderPDFMarkup(view: view), store = ReaderMarkupStore(accountDirectory: root, fileID: "scan")
        markup.attach(source: url, store: store)
        for index in 0..<2 {
            let page = try #require(document.page(at: index))
            view.go(to: page)
            markup.showNote(mark: nil, on: page, at: CGPoint(x: 400, y: 300))
            try #require(markup.noteDraft).text = "Example note."
            markup.close()
        }
        let marks = try ReaderMarkup(store: store).marks
        try #require(marks.count == 2)
        #expect(marks[0].page == 0 && marks[1].page == 1)
        #expect(marks[0].content == marks[1].content)
        // A click on each note opens it where it was put, and a click beside it does not.
        for index in 0..<2 {
            let page = try #require(document.page(at: index))
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            let note = ReaderMark.noteBounds(at: CGPoint(x: 400, y: 300))
            #expect(!markup.handleClick(at: view.convert(CGPoint(x: note.midX + 60, y: note.midY), from: page)))
            #expect(markup.handleClick(at: view.convert(CGPoint(x: note.midX, y: note.midY), from: page)))
            #expect(markup.noteDraft?.text == "Example note.")
            markup.close()
        }
        #expect(try Data(contentsOf: url) == bytes)
    }

    private func pixels(_ page: PDFPage) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 595, height: 842, bitsPerComponent: 8, bytesPerRow: 2380,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
        page.draw(with: .mediaBox, to: context)
        return Data(bytes: try #require(context.data), count: 2380 * 842)
    }

    /// Everything else a student does with an affected file, next to the same page without the fault.
    @Test func marksExportsPrintsAndTheFileAreAsBefore() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(component: "Scan.pdf")
        let bytes = try ReaderScanFixture.pages([ReaderScanTextTests.leaves, ReaderScanTextTests.resets])
        try bytes.write(to: url)
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "scan")
        // A mark made while the text was still small and in the wrong place, and a note.
        let old: [ReaderMark] = [.highlight(page: 0, lines: [CGRect(x: 14, y: 186, width: 83, height: 3.5)], color: .green),
                                 .note(page: 1, at: CGPoint(x: 400, y: 300), text: "Example note.")]
        var saved = try ReaderMarkup(store: store)
        try saved.add(old)

        let document = try #require(LaerPDFDocument(url: url))
        let untouched = try #require(LaerPDFDocument(url: url))
        let (view, window) = try await read(document)
        defer { view.tearDown(); window.close() }
        let markup = ReaderPDFMarkup(view: view)
        markup.attach(source: url, store: store)
        #expect(document.documentURL == url)

        // Find, then mark what it found, on both pages.
        let found = document.findString("Line 12:", withOptions: [])
        try #require(found.count == 2)
        for match in found {
            view.setCurrentSelection(match, animate: false)
            markup.highlightSelection()
        }
        let marks = try store.read()
        #expect(Array(marks.prefix(2)) == old)
        try #require(marks.count == 4)
        func rect(_ mark: ReaderMark) -> CGRect {
            if case let .highlight(lines, _) = mark.content { return lines.reduce(.null) { $0.union($1) } }
            return .null
        }
        print("[SCANTEXT] marks", rect(marks[2]), rect(marks[3]))
        #expect(marks[2].page == 0 && marks[3].page == 1)
        #expect(abs(rect(marks[2]).minX - rect(marks[3]).minX) < 0.01 && abs(rect(marks[2]).minY - rect(marks[3]).minY) < 0.01)
        #expect(abs(rect(marks[2]).width - rect(marks[3]).width) < 0.01 && abs(rect(marks[2]).height - rect(marks[3]).height) < 0.01)
        #expect(try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: root, fileID: "scan")).marks == marks)
        // The words under the pointer.
        let spot = CGPoint(x: rect(marks[3]).midX, y: rect(marks[3]).midY)
        for index in 0..<2 {
            let page = try #require(document.page(at: index)), fresh = try #require(untouched.page(at: index))
            #expect(page.selectionForWord(at: spot)?.string == document.page(at: 1)?.selectionForWord(at: spot)?.string)
            #expect(try pixels(page) == pixels(fresh))
            #expect(page.thumbnail(of: CGSize(width: 200, height: 280), for: .cropBox).tiffRepresentation
                == fresh.thumbnail(of: CGSize(width: 200, height: 280), for: .cropBox).tiffRepresentation)
            #expect(page.bounds(for: .cropBox) == fresh.bounds(for: .cropBox))
        }

        // The export of the marks, a copy of the document, and a print.
        let exported = try #require(PDFDocument(data: try ReaderMark.annotatedPDF(from: url, marks: marks, rotations: [0, 90])))
        #expect(exported.page(at: 0)?.annotations.count == 2 && exported.page(at: 1)?.annotations.count == 2)
        #expect(exported.page(at: 1)?.rotation == 90)
        let copy = try #require(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        for index in 0..<2 {
            #expect(try pixels(#require(copy.page(at: index))) == pixels(#require(untouched.page(at: index))))
        }
        let printed = root.appending(component: "Printed.pdf")
        let info = NSPrintInfo(dictionary: [.jobSavingURL: printed])
        info.jobDisposition = .save
        info.paperSize = CGSize(width: 595, height: 842)
        let operation = try #require(document.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: false))
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        print("[SCANTEXT] printed", operation.run(), PDFDocument(url: printed)?.pageCount ?? 0)
        let paper = try #require(PDFDocument(url: printed))
        try #require(paper.pageCount == 2)
        #expect(try pixels(#require(paper.page(at: 0))) == pixels(#require(paper.page(at: 1))))

        // Dark pages, last, as they change how the document draws.
        document.pageStyle.isDark = true
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        var dark: [Data] = []
        for index in 0..<2 {
            let page = try #require(document.page(at: index) as? LaerPDFPage)
            #expect(page.pageMap(for: .mediaBox, renderer: renderer, wait: true) != nil)
            dark.append(try pixels(page))
        }
        #expect(dark[0] == dark[1])
        #expect(try Data(contentsOf: url) == bytes)
    }

    private func megabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Nothing is read when a file opens. This is what looking at every page would cost, were all 300 on screen in turn.
    @Test func aLongScanOpensAsFast() throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try ReaderScanFixture.pages(Array(repeating: ReaderScanTextTests.leaves, count: 300)).write(to: url)
        let clock = ContinuousClock()
        for round in 0..<3 {
            var plain: PDFDocument?, laer: LaerPDFDocument?
            let apple = clock.measure { plain = PDFDocument(url: url); _ = plain?.page(at: 299)?.bounds(for: .cropBox) }
            let ours = clock.measure { laer = LaerPDFDocument(url: url); _ = laer?.page(at: 299)?.bounds(for: .cropBox) }
            let document = try #require(laer)
            let before = megabytes()
            let each = clock.measure {
                for index in 0..<300 {
                    autoreleasepool { _ = document.page(at: index)?.pageRef.flatMap(ReaderPDFLeftoverTransform.on) }
                }
            }
            let page = try #require(document.page(at: 0))
            let asked = clock.measure { for _ in 0..<100_000 { _ = page.bounds(for: .cropBox) } }
            let applePage = try #require(plain?.page(at: 0))
            let appleAsked = clock.measure { for _ in 0..<100_000 { _ = applePage.bounds(for: .cropBox) } }
            print("[SCANTEXT] round", round, "open apple", apple, "laer", ours, "300 pages", each, "MB", megabytes() - before,
                  "100k sizes laer", asked, "apple", appleAsked)
        }
    }
}
