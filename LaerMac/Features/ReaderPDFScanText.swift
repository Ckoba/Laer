import CoreVideo
import ObjectiveC
import PDFKit

/// Puts the text PDFKit recognises on a scanned page where the page shows it.
///
/// PDFKit adds that text to the end of the page's drawing. When the drawing leaves a scale on, the text gets that scale
/// too, and Find and highlights land small and in the wrong place. While PDFKit adds the text to such a page, the page
/// gives its box as measured under that scale, so the two cancel out. The document and its file are never changed.
enum ReaderPDFScanText {
    struct Correction: Sendable {
        let page: ObjectIdentifier
        let leftover: CGAffineTransform
    }

    /// The page PDFKit is adding text to. Set only on the thread that adds it and only for that call, so every other
    /// question about a page's size gets the real one.
    @TaskLocal static var correction: Correction?

    /// Posted on the main thread, with the page, after PDFKit has added text to it. PDFKit itself tells nobody.
    static let textAdded = Notification.Name("LaerPDFPageTextAdded")

    /// The open documents PDFKit has recognised text in, which their files do not have.
    @MainActor static let documentsWithAddedText = NSHashTable<PDFDocument>.weakObjects()

    /// Runs `add` with the page's box corrected, or as it is when the page needs nothing, then posts `textAdded`.
    static func adding<T>(to page: PDFPage, _ add: () -> T) -> T {
        defer {
            // The page may be closed before the main thread gets to it.
            nonisolated(unsafe) weak let added = page
            DispatchQueue.main.async {
                guard let added else { return }
                MainActor.assumeIsolated {
                    if let document = added.document, added.hasReadableText { documentsWithAddedText.add(document) }
                }
                NotificationCenter.default.post(name: textAdded, object: added)
            }
        }
        guard page is LaerPDFPage, let leftover = page.pageRef.flatMap(ReaderPDFLeftoverTransform.on) else { return add() }
        return $correction.withValue(Correction(page: ObjectIdentifier(page), leftover: leftover), operation: add)
    }

    /// `bounds` for the page, corrected while PDFKit adds text to it. PDFKit asks for one box while it works out
    /// another, so the correction is off inside.
    static func box(of page: PDFPage, _ bounds: () -> CGRect) -> CGRect {
        guard let correction, correction.page == ObjectIdentifier(page) else { return bounds() }
        return $correction.withValue(nil, operation: bounds).applying(correction.leftover.inverted())
    }

    /// Whether a file has text on any page, nil when it can't be read. It reads a copy of its own, away from the main
    /// thread: a long scan is gone through to its last page.
    static func fileHasText(_ url: URL) async -> Bool? {
        let reading = Task.detached(priority: .userInitiated) { () -> Bool? in
            guard let copy = PDFDocument(url: url), !copy.isLocked else { return nil }
            for index in 0..<copy.pageCount {
                if Task.isCancelled { return nil }
                if autoreleasepool(invoking: { copy.page(at: index)?.hasReadableText == true }) { return true }
            }
            return false
        }
        return await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }

    private static let addText = NSSelectorFromString("addTextFromVisionDocument:documentImage:toPage:withBox:")

    /// Whether PDFKit's private method that adds recognised text was found as expected and is now corrected. If a macOS
    /// update removes or changes it, the text stays where PDFKit puts it.
    static let isInstalled: Bool = {
        guard let analyzer = NSClassFromString("PDFPageAnalyzerV2"), hasAddMethod(analyzer),
              let method = class_getClassMethod(analyzer, addText) else { return false }
        typealias Add = @convention(c) (AnyObject, Selector, AnyObject?, CVPixelBuffer?, PDFPage?, Int) -> ObjCBool
        let original = unsafeBitCast(method_getImplementation(method), to: Add.self)
        let corrected: @convention(block) (AnyObject, AnyObject?, CVPixelBuffer?, PDFPage?, Int) -> ObjCBool = {
            analyzer, text, image, page, box in
            guard let page else { return original(analyzer, addText, text, image, page, box) }
            return adding(to: page) { original(analyzer, addText, text, image, page, box) }
        }
        method_setImplementation(method, imp_implementationWithBlock(corrected))
        return true
    }()

    /// Whether `analyzer` has the method with the signature this file was written against.
    static func hasAddMethod(_ analyzer: AnyClass) -> Bool {
        // Objective-C writes a Boolean differently on Intel Macs.
        #if arch(x86_64)
        let answer = "c"
        #else
        let answer = "B"
        #endif
        return PrivateMethod.has(object_getClass(analyzer), addText, as: answer + "@:@^{__CVBuffer=}@q")
    }
}

extension PDFPage {
    nonisolated var hasReadableText: Bool { string?.contains { !$0.isWhitespace } == true }
}
