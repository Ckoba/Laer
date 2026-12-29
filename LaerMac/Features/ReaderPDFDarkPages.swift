import CoreGraphics
import Metal
import os
import PDFKit
import QuartzCore
import SwiftUI

enum ReaderPageAppearance: String, CaseIterable {
    case matchAppearance, dark, light

    static let key = "ReaderPageAppearance"

    var title: LocalizedStringKey {
        switch self {
        case .matchAppearance: "Match Appearance"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    func usesDarkPages(in scheme: ColorScheme) -> Bool {
        switch self {
        case .matchAppearance: scheme == .dark
        case .dark: true
        case .light: false
        }
    }
}

/// A document whose pages can draw themselves dark. PDFKit keeps its own tiling, zoom, text,
/// selection and annotation layers. Only the pixels of each tile change, after PDFKit has drawn them.
class LaerPDFDocument: PDFDocument {
    let pageStyle = ReaderPDFPageStyle()
    /// Whether this is a scanned document; set once, as the document opens.
    private(set) var scanDecision = ReaderPDFScanDecision(document: nil)

    override init() {
        super.init()
        delegate = LaerPDFPageFactory.shared
    }

    override init?(url: URL) {
        super.init(url: url)
        fileOpened()
    }

    override init?(data: Data) {
        super.init(data: data)
        fileOpened()
    }

    private func fileOpened() {
        delegate = LaerPDFPageFactory.shared
        scanDecision = ReaderPDFScanDecision(document: documentRef, isCancelled: { [weak pageStyle] in
            pageStyle?.isWorkCancelled ?? true
        })
    }

    // PDFKit may redraw pages when it writes the file; the file always keeps the author's colours.
    override func dataRepresentation() -> Data? {
        ReaderPDFPageStyle.originalColors { super.dataRepresentation() }
    }

    override func dataRepresentation(options: [AnyHashable: Any] = [:]) -> Data? {
        ReaderPDFPageStyle.originalColors { super.dataRepresentation(options: options) }
    }

    override func write(to url: URL) -> Bool {
        ReaderPDFPageStyle.originalColors { super.write(to: url) }
    }

    override func write(to url: URL, withOptions options: [PDFDocumentWriteOption: Any]? = nil) -> Bool {
        ReaderPDFPageStyle.originalColors { super.write(to: url, withOptions: options) }
    }

    override func write(toFile path: String) -> Bool {
        ReaderPDFPageStyle.originalColors { super.write(toFile: path) }
    }

    override func write(toFile path: String, withOptions options: [PDFDocumentWriteOption: Any]? = nil) -> Bool {
        ReaderPDFPageStyle.originalColors { super.write(toFile: path, withOptions: options) }
    }

    override func printOperation(for printInfo: NSPrintInfo?, scalingMode scaleMode: PDFPrintScalingMode,
                                 autoRotate doRotate: Bool) -> NSPrintOperation? {
        if pageStyle.isDark, let data = dataRepresentation(), let copy = PDFDocument(data: data) {
            return copy.printOperation(for: printInfo, scalingMode: scaleMode, autoRotate: doRotate)
        }
        return super.printOperation(for: printInfo, scalingMode: scaleMode, autoRotate: doRotate)
    }
}

private final class LaerPDFPageFactory: NSObject, PDFDocumentDelegate, Sendable {
    static let shared = LaerPDFPageFactory()
    func classForPage() -> AnyClass {
        _ = LaerPDFPage.answersPDFKitImages
        _ = ReaderPDFScanText.isInstalled
        return LaerPDFPage.self
    }
    func `class`(forAnnotationType annotationType: String) -> AnyClass { LaerPDFAnnotation.self }
}

/// Annotations PDFKit draws on their own layers (free text, ink, stamps) go dark with the page
/// under them: the page and the annotation are remapped together and only the annotation's own
/// pixels are put back.
final class LaerPDFAnnotation: PDFAnnotation, @unchecked Sendable {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let page = page as? LaerPDFPage else {
            return super.draw(with: box, in: context)
        }
        if page.isWorkCancelled { return }
        guard page.drawsDark else {
            return super.draw(with: box, in: context)
        }
        // On the main thread the renderer or map may still be building: draw nothing rather than a
        // light annotation or stalling on Metal init; the reader redraws annotation layers when the
        // map is ready. If it cannot find them, annotations draw undarkened instead from then on.
        if Thread.isMainThread {
            switch ReaderPDFDarkRenderer.readyIfAvailable {
            case .pending:
                guard Self.waitsForPageMap else { return super.draw(with: box, in: context) }
                page.skippedAnnotation()
                page.prepareMap(for: box, notifyWhenReady: true)
                return
            case .ready(nil):
                return super.draw(with: box, in: context)
            case .ready(.some(let renderer)):
                if page.pageMap(for: box, renderer: renderer, wait: false, notifyWhenReady: true) == nil {
                    guard Self.waitsForPageMap else { return super.draw(with: box, in: context) }
                    page.skippedAnnotation()
                    return
                }
                let drawn = renderer.draw(page, box: box, in: context, light: { scratch in
                    page.drawLightContent(with: box, to: scratch)
                    super.draw(with: box, in: scratch)
                }, mask: { super.draw(with: box, in: $0) })
                if !drawn, !page.isWorkCancelled { super.draw(with: box, in: context) }
                return
            }
        }
        guard let renderer = ReaderPDFDarkRenderer.shared else {
            return super.draw(with: box, in: context)
        }
        let drawn = renderer.draw(page, box: box, in: context, light: { scratch in
            page.drawLightContent(with: box, to: scratch)
            super.draw(with: box, in: scratch)
        }, mask: { super.draw(with: box, in: $0) })
        if !drawn, !page.isWorkCancelled { super.draw(with: box, in: context) }
    }

    private static let waiting = OSAllocatedUnfairLock(initialState: true)

    /// Whether annotations drawn on the main thread before their page's map is ready draw nothing
    /// until it is (the reader then redraws their layers), rather than undarkened.
    static var waitsForPageMap: Bool {
        get { waiting.withLock { $0 } }
        set { waiting.withLock { $0 = newValue } }
    }
}

/// Whether a document's pages draw dark. Read from PDFKit's tile threads.
final class ReaderPDFPageStyle: Sendable {
    private struct WorkState: Sendable {
        var dark = false
        var cancelled = false
        var hidden = false
        var generation: UInt64 = 0
    }

    private static let nextDocumentToken = OSAllocatedUnfairLock(initialState: UInt64(0))
    let documentToken: UInt64 = nextDocumentToken.withLock {
        $0 += 1
        return $0
    }

    private let fullSize = OSAllocatedUnfairLock(initialState: CGFloat(1))
    private let tileStore = OSAllocatedUnfairLock(initialState: ReaderPDFDarkRenderer.TileStore())
    private let work = OSAllocatedUnfairLock(initialState: WorkState())

    /// Where the document's tiles are prepared. Each reader opens its own document, so another reader's zoom or scroll
    /// never pushes them out.
    var tiles: ReaderPDFDarkRenderer.TileStore {
        get { tileStore.withLock { $0 } }
        set { tileStore.withLock { $0 = newValue } }
    }

    /// Pixels to a page's point at 100% on the screen that shows the document. Text smaller than that may be drawn
    /// enlarged before it is recoloured; from 100% up it never is.
    var pixelsPerPoint: CGFloat {
        get { fullSize.withLock { $0 } }
        set { fullSize.withLock { $0 = newValue } }
    }

    /// Light pages stop dark work for good: dark again starts anew, so a page drawn since never waits for a stopped build.
    var isDark: Bool {
        get { work.withLock { $0.dark } }
        set {
            work.withLock {
                guard $0.dark != newValue else { return }
                $0.dark = newValue
                $0.generation += 1
            }
        }
    }

    var isWorkCancelled: Bool { work.withLock { $0.cancelled } }
    var workGeneration: UInt64 { work.withLock { $0.generation } }

    /// Whether dark work begun in `generation` is still wanted.
    func isWorkActive(generation: UInt64) -> Bool {
        work.withLock { $0.dark && !$0.cancelled && $0.generation == generation }
    }

    /// Whether the document's tab is hidden while its view waits in the window. Nothing is prepared ahead then, and page
    /// maps still queued are dropped; the reader asks again when the tab returns. Unlike cancelled work, the tiles PDFKit
    /// is drawing are finished: it keeps them, and a blank one would still be there when the tab returns.
    var isHidden: Bool {
        get { work.withLock { $0.hidden } }
        set { work.withLock { $0.hidden = newValue } }
    }

    /// Whether work ahead of PDFKit, begun in `generation`, is still wanted.
    func isPreparing(generation: UInt64) -> Bool {
        work.withLock { $0.dark && !$0.cancelled && !$0.hidden && $0.generation == generation }
    }

    /// Marks in-flight background work (page maps, scan detection, tiles) as cancelled so queued
    /// and mid-flight work stops promptly on close, detach or document replacement.
    func cancelWork() {
        work.withLock {
            $0.cancelled = true
            $0.generation += 1
        }
    }

    /// Re-enables background work after a detached view is re-attached to a window, while keeping
    /// earlier generations invalidated.
    func resumeWork() {
        work.withLock {
            if $0.cancelled {
                $0.cancelled = false
                $0.generation += 1
            }
        }
    }

    /// Copies, exports and prints draw the page as the author made it.
    @TaskLocal static var drawsOriginalColors = false

    static func originalColors<T>(_ body: () throws -> T) rethrows -> T {
        try $drawsOriginalColors.withValue(true, operation: body)
    }
}

final class LaerPDFPage: PDFPage, @unchecked Sendable {
    private struct Build {
        var generation: Int
        /// The document's work generation. A build from before the reader left its window, or from before its pages were
        /// light, is dropped when it ends, so it must not stand in for one asked for since.
        var work: UInt64
        var running: Bool

        func matches(_ generation: Int, _ work: UInt64) -> Bool { self.generation == generation && self.work == work }
    }

    /// PDFKit constructs `PDFPage` subclasses through private Objective-C initializers that bypass
    /// Swift's stored-property initialization, leaving Swift ivars zero-filled. Keeping all mutable
    /// state in an associated object guarantees real locks, dictionaries and tokens on every page.
    private final class PageState: @unchecked Sendable {
        private static let nextToken = OSAllocatedUnfairLock(initialState: UInt64(0))
        let tileToken: UInt64 = nextToken.withLock {
            $0 += 1
            return $0
        }
        let analysisState = NSCondition()
        var analysis: ReaderPDFDarkRenderer.PageMap?
        var analysisGeneration = 0
        /// In-flight builds per display box, so concurrent requests for different boxes do not clobber each other.
        var builds: [PDFDisplayBox: Build] = [:]
        /// The main thread drew the page or an annotation without the map, which needs drawing again.
        var mainDrawWaiting = false
        /// An annotation drew nothing on the main thread for want of the map.
        var annotationSkipped = false
        /// A build failed and was made once more. False again once there is a map.
        var hasRetriedBuild = false
        #if DEBUG
        /// How many of the next builds end without a map, as when the Mac is short of memory.
        var failingBuildsForTesting = 0
        #endif
    }

    #if DEBUG
    func failBuildsForTesting(_ count: Int) {
        let s = state
        s.analysisState.withLock { s.failingBuildsForTesting = count }
    }

    private func failsBuildForTesting() -> Bool {
        let s = state
        return s.analysisState.withLock {
            defer { s.failingBuildsForTesting = max(0, s.failingBuildsForTesting - 1) }
            return s.failingBuildsForTesting > 0
        }
    }
    #endif

    private static let stateLock = OSAllocatedUnfairLock()
    private nonisolated(unsafe) static var stateKey: UInt8 = 0
    /// Every live page by its token. Used with `stateLock` held.
    private nonisolated(unsafe) static let pages = NSMapTable<NSNumber, LaerPDFPage>.strongToWeakObjects()

    static func page(withToken token: UInt64) -> LaerPDFPage? {
        stateLock.withLock { pages.object(forKey: NSNumber(value: token)) }
    }

    private var state: PageState {
        if let existing = objc_getAssociatedObject(self, &Self.stateKey) as? PageState {
            return existing
        }
        return Self.stateLock.withLock {
            if let existing = objc_getAssociatedObject(self, &Self.stateKey) as? PageState {
                return existing
            }
            let created = PageState()
            objc_setAssociatedObject(self, &Self.stateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            Self.pages.setObject(self, forKey: NSNumber(value: created.tileToken))
            return created
        }
    }

    /// Monotonic identifier unique to this page instance, avoiding `ObjectIdentifier` reuse across documents.
    var tileToken: UInt64 { state.tileToken }

    override var rotation: Int {
        didSet { discardAnalysis() }
    }

    override func bounds(for box: PDFDisplayBox) -> CGRect {
        ReaderPDFScanText.box(of: self) { super.bounds(for: box) }
    }

    private var pageStyle: ReaderPDFPageStyle? {
        (document as? LaerPDFDocument)?.pageStyle
    }

    var documentToken: UInt64 { pageStyle?.documentToken ?? 0 }

    /// Whether the page's dark drawing has stopped, because its reader left the window. The reader draws dark pages again
    /// when it comes back. Light pages are PDFKit's alone and never stop: it would keep a page left blank.
    var isWorkCancelled: Bool {
        drawsDark && pageStyle?.isWorkCancelled == true
    }

    var drawsDark: Bool {
        !ReaderPDFPageStyle.drawsOriginalColors && pageStyle?.isDark == true
    }

    private func fillDarkPaper(box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.setFillColor(Self.darkPaper)
        let surface = ReaderPDFDarkRenderer.surface(of: self, box: box)
        context.fill(context.convertToUserSpace(context.convertToDeviceSpace(surface).integral))
        context.restoreGState()
    }

    /// The main thread never builds or waits for a page map (or first-time Metal pipeline init) to
    /// draw a page (focus mode's title fade draws pages on every scroll): until the map is ready the
    /// page is plain dark paper, and `mapReady` is posted when it is.
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        if isWorkCancelled { return }
        guard drawsDark else { return super.draw(with: box, to: context) }
        if Thread.isMainThread {
            switch ReaderPDFDarkRenderer.readyIfAvailable {
            case .pending:
                fillDarkPaper(box: box, in: context)
                prepareMap(for: box, notifyWhenReady: true)
                return
            case .ready(nil):
                return super.draw(with: box, to: context)
            case .ready(.some(let renderer)):
                if pageMap(for: box, renderer: renderer, wait: false, notifyWhenReady: true) == nil {
                    fillDarkPaper(box: box, in: context)
                    return
                }
                guard renderer.draw(self, box: box, in: context, light: { super.draw(with: box, to: $0) }) || isWorkCancelled
                else { return super.draw(with: box, to: context) }
                return
            }
        }
        guard let renderer = ReaderPDFDarkRenderer.shared else { return super.draw(with: box, to: context) }
        guard renderer.draw(self, box: box, in: context, light: { super.draw(with: box, to: $0) }) || isWorkCancelled
        else { return super.draw(with: box, to: context) }
    }

    /// The dark paper (#1E1E1E) every page turns to.
    static let darkPaper = CGColor(srgbRed: 30 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1)

    /// PDFKit draws thumbnails without going through `draw(with:to:)`, so in dark they are drawn here.
    override func thumbnail(of size: NSSize, for box: PDFDisplayBox) -> NSImage {
        guard drawsDark, let image = darkImage(fitting: size, for: box, annotations: true) else {
            return super.thumbnail(of: size, for: box)
        }
        return image
    }

    /// PDFKit asks for the Pages drawer's thumbnails and a page view's provisional image through
    /// this private PDFPage method, off the main thread. Light pages, unknown boxes and unknown
    /// options keep PDFKit's own image.
    @objc(laerImageOfSize:forBox:withOptions:)
    func pageImage(of size: NSSize, forBox rawBox: Int, withOptions options: NSDictionary?) -> NSImage? {
        let rotated = options?[Self.withRotation] as? Bool ?? true
        if isWorkCancelled { return cancelledPageImage(fitting: size, for: rawBox, withRotation: rotated) }
        // macOS 27.3 says whether to draw a bookmark's ribbon, which only PDFKit can.
        let known = options?[Self.drawBookmark] as? Bool != true
            && (options?.allKeys ?? []).allSatisfy { ($0 as? String).map(Self.imageOptions.contains) ?? false }
        let opaqueBackground: Bool = {
            guard let value = options?[Self.backgroundColor] else { return true }
            if let color = value as? NSColor { return color.alphaComponent > 0.99 }
            if CFGetTypeID(value as AnyObject) == CGColor.typeID { return (value as! CGColor).alpha > 0.99 }
            return false
        }()
        if drawsDark, known, opaqueBackground, let box = PDFDisplayBox(rawValue: rawBox) {
            let annotations = options?[Self.drawAnnotations] as? Bool
            // Provisional page images (`annotations == nil`) may be waited on by the main thread;
            // never stall on first-time Metal init when plain dark paper is valid while tiles build.
            if annotations == nil, case .pending = ReaderPDFDarkRenderer.readyIfAvailable {
                prepareMap(for: box)
                if let paper = paperImage(fitting: size, for: box, withRotation: rotated) { return paper }
            }
            if let renderer = ReaderPDFDarkRenderer.shared {
                // PDFKit asks for unrotated provisional images on rotated pages (`WithRotation == false`);
                // return dark paper in the unrotated aspect ratio so rotated pages never flash white.
                if !rotated, rotation % 360 != 0 {
                    if annotations == nil { _ = pageMap(for: box, renderer: renderer, wait: false) }
                    if let paper = paperImage(fitting: size, for: box, withRotation: false) { return paper }
                }
                // A page view's provisional image (no annotations option) is waited for on the main
                // thread when the reader goes to a page: until the page map is ready it is plain dark
                // paper, and the map builds in the background for the tiles that follow.
                if annotations == nil, pageMap(for: box, renderer: renderer, wait: false) == nil {
                    return paperImage(fitting: size, for: box, withRotation: true)
                }
                if let image = darkImage(fitting: size, for: box, annotations: annotations ?? false) { return image }
                if isWorkCancelled { return cancelledPageImage(fitting: size, for: rawBox, withRotation: rotated) }
                if annotations == nil, let paper = paperImage(fitting: size, for: box, withRotation: rotated) { return paper }
            }
        }
        if isWorkCancelled { return cancelledPageImage(fitting: size, for: rawBox, withRotation: rotated) }
        guard let original = Self.pdfKitImage else { return nil }
        typealias Original = @convention(c) (AnyObject, Selector, NSSize, Int, NSDictionary?) -> NSImage?
        return unsafeBitCast(original, to: Original.self)(self, Self.imageSelector, size, rawBox, options)
    }

    private static let withRotation = "PDFPageImageProperty_WithRotation"
    private static let drawAnnotations = "PDFPageImageProperty_DrawAnnotations"
    private static let backgroundColor = "PDFPageImageProperty_BackgroundColor"
    private static let darkModeRendering = "PDFPageImageProperty_DarkModeRendering"
    private static let drawBookmark = "PDFPageImageProperty_DrawBookmark"
    private static let imageOptions: Set = [withRotation, drawAnnotations, backgroundColor, darkModeRendering, drawBookmark]
    static let imageSelector = NSSelectorFromString("imageOfSize:forBox:withOptions:")

    /// PDFKit's own page image, when PDFPage has the private method with the signature this file
    /// was written against.
    private nonisolated(unsafe) static let pdfKitImage: IMP? = {
        guard hasImageMethod(PDFPage.self), let method = class_getInstanceMethod(PDFPage.self, imageSelector) else { return nil }
        return method_getImplementation(method)
    }()

    /// Whether `base` has PDFKit's private page image method with the signature `pageImage` takes.
    static func hasImageMethod(_ base: AnyClass) -> Bool {
        guard let theirs = class_getInstanceMethod(base, imageSelector).flatMap(method_getTypeEncoding),
              let ours = class_getInstanceMethod(LaerPDFPage.self, #selector(pageImage(of:forBox:withOptions:)))
                  .flatMap(method_getTypeEncoding)
        else { return false }
        return strcmp(theirs, ours) == 0
    }

    /// Dark pages answer PDFKit's private image method only when PDFKit has it as expected. If a
    /// macOS update removes or changes it, the Pages drawer and provisional images stay PDFKit's
    /// own light ones; pages and `thumbnail(of:for:)` still draw dark.
    static let answersPDFKitImages: Bool = {
        guard pdfKitImage != nil,
              let ours = class_getInstanceMethod(LaerPDFPage.self, #selector(pageImage(of:forBox:withOptions:)))
        else { return false }
        return class_addMethod(LaerPDFPage.self, imageSelector, method_getImplementation(ours), method_getTypeEncoding(ours))
    }()

    /// A page-sized fallback behind PDFKit's tiles. Leave annotations to their own layers.
    func zoomPreview(for box: PDFDisplayBox, dark: Bool, colorSpace: CGColorSpace? = nil) -> CGImage? {
        guard !isWorkCancelled else { return nil }
        // `pageContext` backs each point with two pixels. Cap each fallback at 512 px on the long
        // edge (~1 MiB) in the display's color space so Core Animation needs no main-thread ColorSync
        // conversion on commit.
        let size = CGSize(width: 256, height: 256)
        guard pageRef != nil,
              let (context, _, extent) = pageContext(fitting: size, for: box, colorSpace: colorSpace) else { return nil }
        if dark {
            guard !isWorkCancelled, ReaderPDFDarkRenderer.shared?.draw(self, box: box, in: context, allowEnlargement: false, light: {
                self.drawLightContent(with: box, to: $0)
            }) == true, !isWorkCancelled else { return nil }
        } else {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: extent))
            drawLightContent(with: box, to: context)
        }
        return context.makeImage()
    }

    /// The page drawn dark at the size PDFKit gives its thumbnails: fitted inside `size` in points,
    /// at up to 2x (capped to the GPU renderer's tile limit), in a single GPU pass without
    /// double-drawing annotations.
    private func darkImage(fitting size: NSSize, for box: PDFDisplayBox, annotations: Bool) -> NSImage? {
        guard !isWorkCancelled, let renderer = ReaderPDFDarkRenderer.shared,
              let (context, points, _) = pageContext(fitting: size, for: box) else { return nil }
        let drawn = renderer.draw(self, box: box, in: context, light: { scratch in
            if annotations {
                self.drawLight(with: box, to: scratch)
                if !self.displaysAnnotations {
                    for annotation in self.annotations where annotation.shouldDisplay {
                        annotation.draw(with: box, in: scratch)
                    }
                }
            } else {
                self.drawLightContent(with: box, to: scratch)
            }
        })
        guard drawn else { return nil }
        return context.makeImage().map { NSImage(cgImage: $0, size: points) }
    }

    private static let darkPixel: CGImage? = {
        guard let context = bitmap(CGSize(width: 1, height: 1), scale: 1) else { return nil }
        context.setFillColor(darkPaper)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()
    }()

    /// A non-nil 1×1 placeholder so PDFKit's `PDFPageBackgroundManager` marks the page done
    /// instead of retrying `imageOfSize:forBox:withOptions:` in a tight loop after cancel/detach.
    private func cancelledPageImage(fitting size: NSSize, for rawBox: Int, withRotation: Bool) -> NSImage? {
        guard let pixel = Self.darkPixel else { return nil }
        let points = PDFDisplayBox(rawValue: rawBox)
            .flatMap { fitted(size, for: $0, withRotation: withRotation)?.points }
            ?? CGSize(width: max(1, size.width.rounded(.down)), height: max(1, size.height.rounded(.down)))
        return NSImage(cgImage: pixel, size: points)
    }

    /// Dark paper (#1E1E1E) in the shape of the page, at the same point size, with a small
    /// backing bitmap so rapid zoom-outs across many unanalyzed pages stay cheap.
    private func paperImage(fitting size: NSSize, for box: PDFDisplayBox, withRotation: Bool) -> NSImage? {
        guard let (points, _) = fitted(size, for: box, withRotation: withRotation),
              let context = Self.bitmap(points, scale: min(1, 64 / max(points.width, points.height))) else { return nil }
        context.setFillColor(Self.darkPaper)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage().map { NSImage(cgImage: $0, size: points) }
    }

    /// A bitmap (2x when it fits the GPU tile budget) for the page as it stands turned, fitted inside `size` in
    /// points: scaled and clipped to the page, with its size in points and the page's extent.
    private func pageContext(fitting size: NSSize, for box: PDFDisplayBox,
                             colorSpace: CGColorSpace? = nil) -> (CGContext, points: CGSize, extent: CGSize)? {
        guard let (points, extent) = fitted(size, for: box, withRotation: true) else { return nil }
        let maxScale = (Double(ReaderPDFDarkRenderer.maxPixels) * 0.9 / (points.width * points.height)).squareRoot()
        guard let context = Self.bitmap(points, scale: min(2, maxScale), colorSpace: colorSpace) else { return nil }
        context.scaleBy(x: CGFloat(context.width) / extent.width, y: CGFloat(context.height) / extent.height)
        // The dark renderer draws only within a clip.
        context.clip(to: CGRect(origin: .zero, size: extent))
        return (context, points, extent)
    }

    /// The page's own extent, and its size in whole points fitted inside `size`.
    private func fitted(_ size: NSSize, for box: PDFDisplayBox, withRotation: Bool) -> (points: CGSize, extent: CGSize)? {
        let bounds = bounds(for: box)
        let extent = withRotation && rotation % 180 != 0
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        let fit = min(size.width / max(extent.width, 1), size.height / max(extent.height, 1))
        let points = CGSize(width: (extent.width * fit).rounded(.down), height: (extent.height * fit).rounded(.down))
        return points.width >= 1 && points.height >= 1 ? (points, extent) : nil
    }

    private static func bitmap(_ points: CGSize, scale: CGFloat, colorSpace: CGColorSpace? = nil) -> CGContext? {
        let width = max(1, Int((points.width * scale).rounded(.down)))
        let height = max(1, Int((points.height * scale).rounded(.down)))
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        if let colorSpace, colorSpace.model == .rgb,
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: colorSpace, bitmapInfo: info) {
            return context
        }
        guard let fallback = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: fallback, bitmapInfo: info)
    }

    /// The page as PDFKit draws it, whatever the style.
    func drawLight(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
    }

    /// The page as PDFKit draws it into a tile, whatever the style. PDFKit gives annotations their own layers and
    /// draws only the content, but one tile at a time, behind a lock; Core Graphics draws the same content for several
    /// tiles at once. A page with annotations other than links is left to PDFKit, in case it puts one in the tile.
    func drawLightTile(with box: PDFDisplayBox, to context: CGContext) {
        if annotations.allSatisfy({ $0.type == "Link" }) {
            drawLightContent(with: box, to: context)
        } else {
            drawLight(with: box, to: context)
        }
    }

    /// The page's own PDF content without annotations, whatever the style.
    func drawLightContent(with box: PDFDisplayBox, to context: CGContext) {
        guard let pageRef else { return super.draw(with: box, to: context) }
        context.saveGState()
        context.clip(to: ReaderPDFDarkRenderer.surface(of: self, box: box))
        context.concatenate(transform(for: box))
        context.drawPDFPage(pageRef)
        context.restoreGState()
    }

    /// Lets go of a finished map to save memory; the page builds it again when next drawn.
    func releaseMap() {
        let s = state
        s.analysisState.withLock { if s.builds.isEmpty { s.analysis = nil } }
    }

    var holdsMap: Bool {
        let s = state
        return s.analysisState.withLock { s.analysis != nil }
    }

    func skippedAnnotation() {
        let s = state
        s.analysisState.withLock { s.annotationSkipped = true }
    }

    /// Whether an annotation drew nothing for want of the map since this was last asked.
    func takeSkippedAnnotation() -> Bool {
        let s = state
        return s.analysisState.withLock {
            defer { s.annotationSkipped = false }
            return s.annotationSkipped
        }
    }

    func discardAnalysis() {
        let s = state
        s.analysisState.withLock {
            s.analysis = nil
            s.analysisGeneration += 1
            s.analysisState.broadcast()
        }
        ReaderPDFDarkRenderer.discardTiles(for: self)
    }

    /// Posted on the main thread when a page's map is ready, if the main thread drew without it.
    static let mapReady = Notification.Name("LaerPDFPageMapReady")

    /// The page map, built once per page and box. Without `wait` it is built on a background queue
    /// and nil is returned until it is ready (the main thread never waits). With `wait`, the caller
    /// waits only while another thread is building it, and otherwise builds it itself: a build
    /// queued behind busy threads is never waited on. With `notifyWhenReady`, `mapReady` is posted
    /// once the map that was not ready is built. A hidden tab's page is not built ahead, but asked for again when the
    /// tab returns, and still notifies then.
    func pageMap(for box: PDFDisplayBox, renderer: ReaderPDFDarkRenderer, wait: Bool,
                 notifyWhenReady: Bool = false) -> ReaderPDFDarkRenderer.PageMap? {
        guard !isWorkCancelled else { return nil }
        let (docGeneration, isCancelled) = currentWork
        let s = state
        s.analysisState.lock()
        defer { s.analysisState.unlock() }
        if let analysis = s.analysis, analysis.box == box { return analysis }
        guard wait else {
            if isCancelled() { return nil }
            if notifyWhenReady { s.mainDrawWaiting = true }
            if pageStyle?.isHidden == true { return nil }
            let generation = s.analysisGeneration
            if s.builds[box]?.matches(generation, docGeneration) != true {
                s.builds[box] = Build(generation: generation, work: docGeneration, running: false)
                ReaderPDFDarkRenderer.queue.async { [weak self] in
                    guard let self else { return }
                    let s = self.state
                    s.analysisState.lock()
                    guard s.builds[box]?.matches(generation, docGeneration) == true, s.builds[box]?.running == false,
                          s.analysisGeneration == generation else {
                        s.analysisState.unlock()
                        return
                    }
                    guard drawsDark, !isCancelled(), pageStyle?.isHidden != true else {
                        s.builds.removeValue(forKey: box)
                        s.analysisState.broadcast()
                        s.analysisState.unlock()
                        return
                    }
                    s.builds[box]?.running = true
                    let built = buildMap(for: box, generation: generation, work: docGeneration, state: s, renderer: renderer,
                                         isCancelled: isCancelled) != nil
                    s.analysisState.unlock()
                    // Counted among the kept maps, though not drawn yet.
                    if built { renderer.keepMap(of: self, drawn: false) }
                }
            }
            return nil
        }
        while true {
            if isCancelled() { return nil }
            if let analysis = s.analysis, analysis.box == box { return analysis }
            let generation = s.analysisGeneration
            if let entry = s.builds[box], entry.matches(generation, docGeneration), entry.running {
                s.analysisState.wait()
                // The build ended without a map.
                if s.analysis?.box != box, s.builds[box]?.matches(generation, docGeneration) != true,
                   generation == s.analysisGeneration {
                    return nil
                }
            } else {
                s.builds[box] = Build(generation: generation, work: docGeneration, running: true)
                let map = buildMap(for: box, generation: generation, work: docGeneration, state: s, renderer: renderer,
                                   isCancelled: isCancelled)
                if generation == s.analysisGeneration { return map }
            }
        }
    }

    #if DEBUG
    @TaskLocal static var mapBuildStartedForTesting: (@Sendable () -> Void)?
    /// Called when a build has made its map, or stopped, before it says so.
    @TaskLocal static var mapBuildEndingForTesting: (@Sendable () -> Void)?
    #endif

    /// Builds the wanted map outside the lock. Called and returns with `state.analysisState` locked.
    private func buildMap(for box: PDFDisplayBox, generation: Int, work: UInt64, state s: PageState,
                          renderer: ReaderPDFDarkRenderer,
                          isCancelled: @escaping @Sendable () -> Bool) -> ReaderPDFDarkRenderer.PageMap? {
        s.analysisState.unlock()
        #if DEBUG
        Self.mapBuildStartedForTesting?()
        #endif
        // Metal's command buffers are autoreleased and hold the map's textures until their pool drains.
        let map: ReaderPDFDarkRenderer.PageMap? = autoreleasepool {
            #if DEBUG
            if failsBuildForTesting() { return nil }
            #endif
            return renderer.makePageMap(for: self, box: box, isCancelled: isCancelled) { self.drawLight(with: box, to: $0) }
        }
        #if DEBUG
        Self.mapBuildEndingForTesting?()
        #endif
        s.analysisState.lock()
        var shouldNotify = false
        let accepted = !isCancelled()
        if accepted, generation == s.analysisGeneration {
            s.analysis = map
            if s.analysis != nil, s.mainDrawWaiting {
                s.mainDrawWaiting = false
                shouldNotify = true
            }
        }
        if s.builds[box]?.matches(generation, work) == true {
            s.builds.removeValue(forKey: box)
        }
        // Nothing draws a page at rest again, so what the main thread left out would stay out.
        if s.analysis != nil {
            s.hasRetriedBuild = false
        } else if accepted, s.mainDrawWaiting, !s.hasRetriedBuild {
            s.hasRetriedBuild = true
            ReaderPDFDarkRenderer.queue.async { [weak self] in _ = self?.pageMap(for: box, renderer: renderer, wait: false) }
        }
        s.analysisState.broadcast()
        if shouldNotify { postMapReady() }
        return accepted ? map : nil
    }

    private func postMapReady() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.mapReady, object: self) }
    }

    /// The document's work generation now, and whether work begun in it has been stopped since or its document has gone.
    private var currentWork: (generation: UInt64, isCancelled: @Sendable () -> Bool) {
        guard let style = pageStyle else { return (0, { false }) }
        let generation = style.workGeneration
        return (generation, { [weak style] in style?.isWorkActive(generation: generation) != true })
    }

    /// Starts building the map ahead of the page coming into view, without blocking the caller on
    /// first-time Metal pipeline compilation.
    func prepareMap(for box: PDFDisplayBox, notifyWhenReady: Bool = false) {
        guard drawsDark, !isWorkCancelled else { return }
        switch ReaderPDFDarkRenderer.readyIfAvailable {
        case .ready(let renderer):
            askForMap(for: box, renderer: renderer, notifyWhenReady: notifyWhenReady)
        case .pending:
            ReaderPDFDarkRenderer.prepare()
            let isCancelled = currentWork.isCancelled
            ReaderPDFDarkRenderer.queue.async { [weak self] in
                guard let self, !isCancelled(), drawsDark, !isWorkCancelled else { return }
                // Can take a while the first time.
                let renderer = ReaderPDFDarkRenderer.shared
                guard renderer == nil || (!isCancelled() && drawsDark && !isWorkCancelled) else { return }
                askForMap(for: box, renderer: renderer, notifyWhenReady: notifyWhenReady)
            }
        }
    }

    /// Without a renderer there is no map to wait for. One built since the caller looked is news too: it drew without it.
    private func askForMap(for box: PDFDisplayBox, renderer: ReaderPDFDarkRenderer?, notifyWhenReady: Bool) {
        if let renderer, pageMap(for: box, renderer: renderer, wait: false, notifyWhenReady: notifyWhenReady) == nil { return }
        if notifyWhenReady { postMapReady() }
    }
}

final class ReaderPDFDarkRenderer: @unchecked Sendable {
    enum Availability: Sendable {
        case pending
        case ready(ReaderPDFDarkRenderer?)
    }

    private static let availability = OSAllocatedUnfairLock(initialState: Availability.pending)

    #if DEBUG
    private static let testAvailability = OSAllocatedUnfairLock<(@Sendable () -> Availability)?>(initialState: nil)
    private static let testResolveShared = OSAllocatedUnfairLock<(@Sendable () -> ReaderPDFDarkRenderer?)?>(initialState: nil)

    static func setTestingHooks(
        availability: (@Sendable () -> Availability)?,
        resolveShared: (@Sendable () -> ReaderPDFDarkRenderer?)?
    ) {
        testAvailability.withLock { $0 = availability }
        testResolveShared.withLock { $0 = resolveShared }
    }

    static var realSharedForTesting: ReaderPDFDarkRenderer? { storage }
    #endif

    private static let storage: ReaderPDFDarkRenderer? = {
        let renderer = ReaderPDFDarkRenderer()
        availability.withLock { $0 = .ready(renderer) }
        return renderer
    }()

    static var shared: ReaderPDFDarkRenderer? {
        #if DEBUG
        if let override = testResolveShared.withLock({ $0 }) {
            return override()
        }
        #endif
        return storage
    }

    /// Returns `.ready` immediately once Metal pipelines have been compiled, or `.pending` while
    /// initialization has not yet finished — never blocking the caller in `swift_once`.
    static var readyIfAvailable: Availability {
        #if DEBUG
        if let override = testAvailability.withLock({ $0 }) {
            return override()
        }
        #endif
        return availability.withLock { $0 }
    }

    static let queue = DispatchQueue(label: "Laer.DarkPages", qos: .userInitiated, attributes: .concurrent)

    /// Builds the GPU kernel ahead of the first dark tile.
    static func prepare() {
        guard case .pending = readyIfAvailable else { return }
        DispatchQueue.global(qos: .userInitiated).async { _ = shared }
    }
    private static let log = Logger(subsystem: "Laer", category: "DarkPages")
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let tileFormat = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    private static let margin: CGFloat = 3
    static let maxPixels = 4096 * 4096

    /// Read-only once built: its textures are written before the map is published and never after.
    struct PageMap: @unchecked Sendable {
        let box: PDFDisplayBox
        let analysis: ReaderPDFDarkAnalysis
        let texture: MTLTexture
        /// Each cell's dark colour.
        let mapped: MTLTexture
        /// The page's extent in the user space PDFKit draws it in.
        let surface: CGRect
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let mapPipeline: MTLComputePipelineState
    private let shrinkPipeline: MTLComputePipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: ReaderPDFDarkKernel.source, options: nil)
            guard let function = library.makeFunction(name: "darkPage"),
                  let mapFunction = library.makeFunction(name: "mapColours"),
                  let shrinkFunction = library.makeFunction(name: "shrinkPage") else { return nil }
            pipeline = try device.makeComputePipelineState(function: function)
            mapPipeline = try device.makeComputePipelineState(function: mapFunction)
            shrinkPipeline = try device.makeComputePipelineState(function: shrinkFunction)
        } catch {
            Self.log.error("dark page kernel unavailable: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
        self.device = device
        self.queue = queue
    }

    static func surface(of page: PDFPage, box: PDFDisplayBox) -> CGRect {
        let bounds = page.bounds(for: box)
        let size = page.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        return CGRect(origin: .zero, size: size)
    }

    func makePageMap(for page: PDFPage, box: PDFDisplayBox,
                     isCancelled: @Sendable () -> Bool = { false },
                     light: (CGContext) -> Void) -> PageMap? {
        guard !isCancelled() else { return nil }
        let surface = Self.surface(of: page, box: box)
        let scale = ReaderPDFDarkAnalysis.scale(for: surface.size)
        let width = max(1, Int((surface.width * scale).rounded(.up)))
        let height = max(1, Int((surface.height * scale).rounded(.up)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: Self.colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -surface.minX, y: -surface.minY)
        ReaderPDFPageStyle.originalColors { light(context) }
        guard !isCancelled() else { return nil }

        let pageTransform = page.transform(for: box)
        let images = page.pageRef.map { ReaderPDFRasterImage.on($0) } ?? []
        guard !isCancelled() else { return nil }
        let imageRects = images.map { $0.path.boundingBox.applying(pageTransform) }
        let isScanned: Bool
        if let scanDecision = (page.document as? LaerPDFDocument)?.scanDecision {
            guard let decided = scanDecision.resolve(isCancelled: isCancelled) else { return nil }
            isScanned = decided
        } else {
            isScanned = false
        }
        guard !isCancelled() else { return nil }
        let bytes = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: height * width * 4)
        let stored = page.bounds(for: box)
        guard let analysis = ReaderPDFDarkAnalysis.analyzeIfActive(
            pixels: bytes, bytesPerRow: width * 4, width: width, height: height, scale: scale, origin: surface.origin,
            images: imageRects, scannedDocument: isScanned,
            portrait: stored.height >= stored.width * 0.9,
            isCancelled: isCancelled) else { return nil }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        analysis.map.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let mapped = device.makeTexture(descriptor: descriptor),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        var parameters = Self.parameters(matrix: .identity, map: analysis)
        encoder.setComputePipelineState(mapPipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(mapped, index: 1)
        encoder.setBytes(&parameters, length: MemoryLayout<ReaderPDFDarkKernel.Parameters>.stride, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        // Not waited for: the tile passes that read `mapped` are queued after this one. A pass that
        // fails (as on a GPU reset) leaves the page to build its map again.
        let darkPage = page as? LaerPDFPage
        commands.addCompletedHandler { [weak darkPage] commands in
            if commands.status != .completed { darkPage?.discardAnalysis() }
        }
        commands.commit()
        return PageMap(box: box, analysis: analysis.withoutPixels, texture: texture, mapped: mapped, surface: surface)
    }

    // MARK: Maps kept

    /// A map holds about 4 MB of GPU memory for a letter page. The most recently drawn pages keep
    /// theirs; any other page builds its map again (some tens of milliseconds) when it is next drawn.
    static let keptMapLimit = 16

    private final class KeptPage: @unchecked Sendable {
        weak var page: LaerPDFPage?
        var used: UInt64
        init(_ page: LaerPDFPage, used: UInt64) {
            self.page = page
            self.used = used
        }
    }

    private let keptMaps = OSAllocatedUnfairLock(uncheckedState: (used: UInt64(0), pages: [ObjectIdentifier: KeptPage]()))

    /// Marks a page's map as just drawn with (or, without `drawn`, just built) and lets go of the
    /// least recently used maps beyond the limit. Never called with a page's lock held: letting go
    /// takes the other pages' locks.
    func keepMap(of page: LaerPDFPage, drawn: Bool = true) {
        let released: [LaerPDFPage] = keptMaps.withLockUnchecked { state in
            state.used += 1
            // A page that has gone may have left its identifier to a new one.
            state.pages = state.pages.filter { $0.value.page != nil }
            if let kept = state.pages[ObjectIdentifier(page)] {
                if drawn { kept.used = state.used }
            } else {
                // A map let go of while its build was being counted is not counted again.
                guard drawn || page.holdsMap else { return [] }
                state.pages[ObjectIdentifier(page)] = KeptPage(page, used: state.used)
            }
            guard state.pages.count > Self.keptMapLimit else { return [] }
            let oldest = state.pages.sorted { $0.value.used < $1.value.used }.prefix(state.pages.count - Self.keptMapLimit)
            for (id, _) in oldest { state.pages.removeValue(forKey: id) }
            return oldest.compactMap(\.value.page)
        }
        for page in released { page.releaseMap() }
    }

    /// Draws PDFKit's light rendering of the clipped area into a scratch bitmap on the same device
    /// pixel grid, remaps it on the GPU and puts it back pixel for pixel. With `mask`, only what
    /// `mask` draws is put back, through its coverage. Returns false to let PDFKit draw normally.
    func draw(_ page: LaerPDFPage, box: PDFDisplayBox, in context: CGContext, allowEnlargement: Bool = true,
              light: @escaping (CGContext) -> Void, mask: ((CGContext) -> Void)? = nil) -> Bool {
        guard !page.isWorkCancelled else { return false }
        let ctm = context.ctm
        let clip = context.boundingBoxOfClipPath
        guard !clip.isNull, !clip.isInfinite, abs(ctm.b) < 1e-6, abs(ctm.c) < 1e-6,
              let map = page.pageMap(for: box, renderer: self, wait: true),
              !page.isWorkCancelled else { return false }
        keepMap(of: page)
        let quality = context.interpolationQuality
        let store = Self.tiles(of: page)
        var gridKey = mask == nil ? TileKey(page: page, box: box, ctm: ctm, clip: clip) : nil
        if let zoom = store.shownZoom.withLock({ $0 }), zoom.box == box {
            gridKey?.snap(to: zoom.pixels)
        }
        if let gridKey, drawOutdated(gridKey, of: page, box: box, clip: clip, surface: map.surface, in: context) { return true }
        var tile = gridKey.flatMap { store.take($0) }
        if tile == nil {
            var light = light
            if let gridKey {
                // The first tile of a new zoom or scroll position: start the others now.
                if !page.isWorkCancelled, store.visibleRects.withLock({ $0[gridKey.pageToken] != nil }) {
                    let shown = store.shownZoom.withLock { $0 }.flatMap { $0.box == box ? $0 : nil }
                    prepareTiles(on: shown.map { TileGrid(pixelsPerPoint: $0.pixels) } ?? TileGrid(ctm: ctm), box: box,
                                 quality: quality, except: gridKey, in: store)
                }
                light = { page.drawLightTile(with: box, to: $0) }
            }
            tile = render(page, map: map, ctm: ctm, clip: clip, quality: quality,
                          allowEnlargement: allowEnlargement,
                          isCancelled: { page.isWorkCancelled || !page.drawsDark }, light: light)
        }
        if let gridKey, !page.isWorkCancelled { store.waitForZoom(of: gridKey) }
        guard let tile, !page.isWorkCancelled else { return false }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(ctm.inverted())
        // PDFKit clips its tile layers to the page after scaling them. Linear
        // filtering samples beyond the page, so paint the edge-colour overlap
        // into the tile as well. Direct draws share a canvas with the shadow
        // and neighbouring pages and must stop at the last touched pixel.
        if gridKey == nil {
            context.clip(to: map.surface.applying(ctm).integral)
        }
        context.interpolationQuality = .none
        if let mask {
            let toScratch = ctm.concatenating(CGAffineTransform(translationX: -tile.pixels.minX, y: -tile.pixels.minY))
            guard let coverage = Self.coverage(width: Int(tile.pixels.width), height: Int(tile.pixels.height),
                                               transform: toScratch, draw: mask) else { return false }
            context.clip(to: tile.pixels, mask: coverage)
        }
        context.draw(tile.image, in: tile.pixels)
        return true
    }

    /// A finished dark tile: the image and the device pixels it covers.
    struct Tile: @unchecked Sendable {
        let image: CGImage
        let pixels: CGRect
        /// From the page to those pixels.
        let ctm: CGAffineTransform
    }

    private func render(_ page: LaerPDFPage, map: PageMap, ctm: CGAffineTransform, clip: CGRect,
                        quality: CGInterpolationQuality, allowEnlargement: Bool = true,
                        isCancelled: () -> Bool = { false },
                        light: (CGContext) -> Void) -> Tile? {
        guard !isCancelled() else { return nil }
        let pixels = clip.intersection(map.surface).applying(ctm).standardized.integral
            .insetBy(dx: -Self.margin, dy: -Self.margin)
        var factor = allowEnlargement
            ? Self.enlargement(of: map.surface.size, ctm: ctm,
                               fullSize: (page.document as? LaerPDFDocument)?.pageStyle.pixelsPerPoint ?? 1)
            : 1
        // A picture of a whole page can be far larger than the tiles that is worked out for.
        while factor > 1, Int(pixels.width) * Int(pixels.height) * factor * factor > Self.maxPixels { factor -= 1 }
        let width = Int(pixels.width) * factor, height = Int(pixels.height) * factor
        guard width > 0, height > 0, width * height <= Self.maxPixels,
              let scratch = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: Self.colorSpace, bitmapInfo: Self.tileFormat),
              let input = scratch.data else { return nil }
        scratch.setFillColor(CGColor(gray: 1, alpha: 1))
        scratch.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let enlarge = CGAffineTransform(scaleX: CGFloat(factor), y: CGFloat(factor))
        let drawn = pixels.applying(enlarge), drawnCTM = ctm.concatenating(enlarge)
        scratch.concatenate(drawnCTM.concatenating(CGAffineTransform(translationX: -drawn.minX, y: -drawn.minY)))
        scratch.interpolationQuality = quality
        ReaderPDFPageStyle.originalColors { light(scratch) }
        guard !isCancelled() else { return nil }
        guard let output = autoreleasepool(invoking: {
            remap(input, width: width, height: height, pixels: drawn, ctm: drawnCTM, map: map, factor: factor)
        }), let image = output.makeImage() else { return nil }
        return Tile(image: image, pixels: pixels, ctm: ctm)
    }

    /// How many times its size a page is drawn before it is recoloured: 1 from 100% up. Below that thin ink is only a
    /// grey shade, which the kernel would take for faint print or scan grain, a piece of a word here and there. It is
    /// the same for every tile of a page at a zoom, so none looks different from its neighbour, and limited so that no
    /// tile costs more than about four at full size.
    static func enlargement(of page: CGSize, ctm: CGAffineTransform, fullSize: CGFloat) -> Int {
        let scale = min(abs(ctm.a), abs(ctm.d))
        guard scale > 0, scale < fullSize * 0.999 else { return 1 }
        let tile = min(page.width * abs(ctm.a), 1032) * min(page.height * abs(ctm.d), 1032)
        let affordable = (4_400_000 / max(tile, 1)).squareRoot()
        return max(1, min(Int((1.6 / scale).rounded(.up)), Int(affordable), 6))
    }

    // MARK: Tiles ahead of PDFKit

    /// PDFKit asks for tiles one at a time, page by page. After a zoom, or when it starts on a new scroll position, the
    /// other tiles on screen are rendered at once, in parallel, so the whole view turns sharp together instead of
    /// square by square. Each prepared tile is used once: a later request for the same tile renders fresh.
    struct TileKey: Hashable, Sendable {
        let documentToken: UInt64
        let pageToken: UInt64
        let box: Int
        private(set) var a: Int64, d: Int64
        let tx: Int64, ty: Int64

        /// Only PDFKit's own grid tiles (a 1026-pixel square with a one-pixel overlap) qualify.
        init?(page: LaerPDFPage, box: PDFDisplayBox, ctm: CGAffineTransform, clip: CGRect) {
            let side = 1026 / abs(ctm.a)
            guard abs(clip.width - side) < 0.01, abs(clip.height - 1026 / abs(ctm.d)) < 0.01 else { return nil }
            self.documentToken = page.documentToken
            self.pageToken = page.tileToken
            self.box = box.rawValue
            a = Int64((ctm.a * 10_000).rounded())
            d = Int64((ctm.d * 10_000).rounded())
            tx = Int64((ctm.tx * 1000).rounded())
            ty = Int64((ctm.ty * 1000).rounded())
        }

        func isAtZoom(of other: TileKey) -> Bool { a == other.a && d == other.d }
        /// PDFKit works the zoom out in its own steps, so its figure can round the other way.
        func isAtZoom(_ pixels: CGFloat) -> Bool {
            let wanted = Int64((pixels * 10_000).rounded())
            return abs(a - wanted) <= 1 && abs(d - wanted) <= 1
        }
        /// Takes the reader's figure for a zoom PDFKit rounded the other way, as the tiles prepared for it have.
        mutating func snap(to pixels: CGFloat) {
            guard isAtZoom(pixels) else { return }
            a = Int64((pixels * 10_000).rounded())
            d = a
        }
    }

    /// How PDFKit cuts every page into tiles at one zoom: 1024 pixels apart from the page's origin.
    struct TileGrid: Sendable {
        let scale: CGSize
        /// Where the page's origin falls in its first tile, in pixels.
        let origin: CGPoint

        /// The grid a tile PDFKit asked for belongs to.
        init(ctm: CGAffineTransform) {
            scale = CGSize(width: ctm.a, height: ctm.d)
            func first(_ offset: CGFloat) -> CGFloat { offset + 1024 * ((1 - offset) / 1024).rounded() }
            origin = CGPoint(x: first(ctm.tx), y: first(ctm.ty))
        }

        /// The grid PDFKit will ask for at a zoom, `pixels` to a page's point.
        init(pixelsPerPoint pixels: CGFloat) {
            self.init(ctm: CGAffineTransform(a: pixels, b: 0, c: 0, d: pixels, tx: 1, ty: 1))
        }

        func tile(column: Int, row: Int) -> (ctm: CGAffineTransform, clip: CGRect) {
            let tx = origin.x - 1024 * CGFloat(column), ty = origin.y - 1024 * CGFloat(row)
            return (CGAffineTransform(a: scale.width, b: 0, c: 0, d: scale.height, tx: tx, ty: ty),
                    CGRect(x: -tx / scale.width, y: -ty / scale.height, width: 1026 / scale.width, height: 1026 / scale.height))
        }

        func columns(from low: CGFloat, to high: CGFloat) -> ClosedRange<Int> { Self.range(low * scale.width, high * scale.width, origin.x) }
        func rows(from low: CGFloat, to high: CGFloat) -> ClosedRange<Int> { Self.range(low * scale.height, high * scale.height, origin.y) }

        private static func range(_ low: CGFloat, _ high: CGFloat, _ origin: CGFloat) -> ClosedRange<Int> {
            let first = Int(((low + origin) / 1024).rounded(.down))
            return first...max(first, Int(((high + origin) / 1024).rounded(.down)))
        }
    }

    /// The tiles prepared for a reader, and what it shows.
    final class TileStore: @unchecked Sendable {
        /// For a page whose document has gone.
        static let loose = TileStore()

        /// The limit on memory a group of stores shares.
        final class Budget: Sendable {
            /// Every reader's.
            static let readers = Budget()
            /// Prepared tiles kept at most: about 4 MB each.
            static let limit = 24
            private let stores = OSAllocatedUnfairLock(uncheckedState: NSHashTable<TileStore>.weakObjects())

            /// Forgets tiles beyond the limit PDFKit has not asked for. The reader that holds most gives its oldest, so a
            /// busy one never takes them from one with few. Never called with a store's lock held.
            func trim(after store: TileStore) {
                stores.withLockUnchecked { stores in
                    stores.add(store)
                    var counts = stores.allObjects.map { (store: $0, count: $0.prepared.count) }
                    while counts.reduce(0, { $0 + $1.count }) > Self.limit,
                          let most = counts.indices.max(by: { counts[$0].count < counts[$1].count }) {
                        counts[most].store.dropOldest()
                        counts[most].count -= 1
                    }
                }
            }
        }

        private let budget: Budget
        /// How long a tile waits for PDFKit to ask for it.
        private let lifetime: CFTimeInterval

        init(sharing budget: Budget = .readers, lifetime: CFTimeInterval = 5) {
            self.budget = budget
            self.lifetime = lifetime
        }

        private func dropOldest() {
            state.withLock {
                guard let oldest = ready.min(by: { $0.value.time < $1.value.time })?.key else { return }
                ready.removeValue(forKey: oldest)
            }
        }

        /// The part of each page on screen, in page space. Set by the reader as it scrolls and zooms.
        let visibleRects = OSAllocatedUnfairLock(initialState: [UInt64: CGRect]())
        /// The zoom the reader shows, in pixels to a page's point.
        let shownZoom = OSAllocatedUnfairLock(initialState: (pixels: CGFloat, box: PDFDisplayBox)?.none)
        /// Whether PDFKit has asked for a tile at exactly the zoom the reader said it shows. Until it has, no request
        /// is taken for an outdated one.
        let asksAtShownZoom = OSAllocatedUnfairLock(initialState: false)

        private let state = NSCondition()
        /// Counts the claims, so a tile claimed again is told apart from one begun before it was discarded.
        private var generation: UInt64 = 0
        private var ready: [TileKey: (tile: Tile, time: CFTimeInterval)] = [:]
        /// Claimed tiles: true once a thread is rendering it, false while it waits in the queue.
        private var pending: [TileKey: (running: Bool, generation: UInt64)] = [:]
        /// Tiles PDFKit already has, so they are not prepared again while they are on screen.
        private var delivered: [TileKey: CFTimeInterval] = [:]
        /// A tile at the zoom last prepared for.
        private var zoom: TileKey?
        /// The tiles that were on screen when that zoom began and are not rendered yet.
        private var arriving: Set<TileKey> = []

        /// The prepared tile, waiting for it if it is being rendered. A tile still queued is taken
        /// back (nil), for the caller to render itself.
        func take(_ key: TileKey) -> Tile? {
            state.lock()
            defer { state.unlock() }
            while let entry = pending[key] {
                if !entry.running { pending.removeValue(forKey: key); break }
                state.wait()
            }
            arriving.remove(key)
            let now = CACurrentMediaTime()
            delivered[key] = now
            if delivered.count > 512 { delivered = delivered.filter { now - $0.value < 10 } }
            guard let entry = ready.removeValue(forKey: key), now - entry.time < lifetime else { return nil }
            return entry.tile
        }

        /// Holds the first tile of a new zoom until the others on screen are rendered too, so they are shown together.
        /// Never for long: a slow page shows what it has.
        func waitForZoom(of key: TileKey) {
            state.lock()
            defer { state.unlock() }
            let deadline = Date(timeIntervalSinceNow: 0.15)
            while let zoom, key.isAtZoom(of: zoom), !arriving.isEmpty {
                guard state.wait(until: deadline) else { arriving = []; return }
            }
        }

        /// The prepared tiles among these, still kept for PDFKit, once those being rendered are done; nil if one of
        /// `needed` is not among them. Never waits for long.
        func look(at tiles: Set<TileKey>, needed: Set<TileKey>) -> [Tile]? {
            state.lock()
            defer { state.unlock() }
            let deadline = Date(timeIntervalSinceNow: 0.15)
            while needed.contains(where: { pending[$0] != nil }) {
                guard state.wait(until: deadline) else { return nil }
            }
            guard needed.allSatisfy({ ready[$0] != nil }) else { return nil }
            return tiles.compactMap { ready[$0]?.tile }
        }

        /// Claims the tiles to render, those on screen first, and returns them with the claim's generation:
        /// not those ready, being rendered or recently delivered. A new zoom lets go of the last one's.
        func claim(_ tiles: [(key: TileKey, onScreen: Bool)], except asked: TileKey?) -> (Set<TileKey>, UInt64) {
            state.withLock {
                generation += 1
                guard let first = tiles.first?.key else { return ([], generation) }
                let isNewZoom = zoom.map { !first.isAtZoom(of: $0) } ?? true
                if isNewZoom {
                    zoom = first
                    arriving = []
                    delivered = [:]
                    ready = [:]
                    pending = pending.filter { $0.value.running }
                }
                // Tiles prepared for a page that has scrolled away would only take up memory.
                let pages = Set(tiles.map(\.key.pageToken))
                ready = ready.filter { pages.contains($0.key.pageToken) }
                var claimed: Set<TileKey> = []
                let now = CACurrentMediaTime()
                for (key, onScreen) in tiles where key != asked {
                    guard ready[key] == nil, pending[key] == nil, delivered[key].map({ now - $0 > 30 }) ?? true else { continue }
                    pending[key] = (running: false, generation: generation)
                    claimed.insert(key)
                    if isNewZoom, onScreen { arriving.insert(key) }
                }
                return (claimed, generation)
            }
        }

        /// Whether a claimed tile is still wanted: it has not been taken back or discarded since.
        func isWanted(_ key: TileKey, generation: UInt64) -> Bool {
            state.withLock { pending[key]?.generation == generation }
        }

        /// Starts rendering a claimed tile; false if it was taken back or discarded meanwhile.
        func start(_ key: TileKey, generation: UInt64) -> Bool {
            state.withLock {
                guard let entry = pending[key], !entry.running, entry.generation == generation else { return false }
                pending[key] = (running: true, generation: generation)
                return true
            }
        }

        /// A tile that could not be rendered is not kept: PDFKit's own request renders it, or a later claim tries again.
        func finish(_ key: TileKey, generation: UInt64, _ tile: Tile?) {
            state.withLock {
                guard pending[key]?.generation == generation else { return }
                pending.removeValue(forKey: key)
                arriving.remove(key)
                if let tile, zoom.map(key.isAtZoom) ?? false { ready[key] = (tile, CACurrentMediaTime()) }
                state.broadcast()
            }
            budget.trim(after: self)
        }

        /// The tiles rendered and waiting for PDFKit to ask for them.
        var prepared: Set<TileKey> { state.withLock { Set(ready.keys) } }

        /// Lets go of tiles PDFKit has not asked for in their lifetime, which it would no longer be given.
        func dropUnused() {
            state.withLock {
                let now = CACurrentMediaTime()
                ready = ready.filter { now - $0.value.time < lifetime }
            }
        }

        /// Discards the matching tiles, whether ready, queued or being rendered. The others go on.
        func removeAll(where matches: (TileKey) -> Bool) {
            state.withLock {
                ready = ready.filter { !matches($0.key) }
                pending = pending.filter { !matches($0.key) }
                delivered = delivered.filter { !matches($0.key) }
                arriving = arriving.filter { !matches($0) }
                state.broadcast()
            }
        }
    }

    private static let tileQueue = DispatchQueue(label: "Laer.DarkTiles", qos: .userInitiated, attributes: .concurrent)
    /// Tiles rendered at once. Each takes about 16 MB meanwhile, or up to four times that drawn enlarged.
    private static func tileWorkers(enlarged: Bool) -> Int {
        max(2, min(enlarged ? 4 : 8, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    private static func tiles(of page: LaerPDFPage) -> TileStore {
        (page.document as? LaerPDFDocument)?.pageStyle.tiles ?? .loose
    }

    // Neither this nor `discardTiles` needs the GPU, so clearing them from a light page never starts the renderer.
    static func setVisible(_ rects: [UInt64: CGRect], in tiles: TileStore) {
        tiles.visibleRects.withLock { $0 = rects }
    }

    /// Whether the pages on screen, as `setVisible` was last told, are among these.
    static func isShowing(_ pages: [PDFPage], in tiles: TileStore) -> Bool {
        let shown = tiles.visibleRects.withLock { $0 }
        return pages.contains { ($0 as? LaerPDFPage).map { shown[$0.tileToken] != nil } ?? false }
    }

    /// Says how large the reader shows its pages now. PDFKit waits after a zoom before it asks for sharp tiles, and
    /// asks for a new page's at another zoom first. Once the zoom has held still for a moment, they are started here.
    static func setZoom(pixelsPerPoint pixels: CGFloat, box: PDFDisplayBox, in tiles: TileStore) {
        let changed = tiles.shownZoom.withLock { zoom in
            defer { zoom = (pixels, box) }
            return zoom?.pixels != pixels || zoom?.box != box
        }
        guard changed else { return }
        tileQueue.asyncAfter(deadline: .now() + 0.02) {
            guard let zoom = tiles.shownZoom.withLock({ $0 }), zoom.pixels == pixels, zoom.box == box else { return }
            shared?.prepareTiles(on: TileGrid(pixelsPerPoint: pixels), box: box, quality: .default, except: nil, in: tiles)
        }
    }

    static func discardTiles(for page: LaerPDFPage) {
        let token = page.tileToken
        tiles(of: page).removeAll { $0.pageToken == token }
    }

    /// Cancels and removes prepared tiles and visible rects belonging to `document` without
    /// disturbing tiles of other open documents.
    static func discardTiles(for document: LaerPDFDocument) {
        discardPreparedTiles(for: document)
        let docToken = document.pageStyle.documentToken
        let store = document.pageStyle.tiles
        let remainingEmpty = store.visibleRects.withLock { rects -> Bool in
            rects = rects.filter { token, _ in
                guard let page = LaerPDFPage.page(withToken: token) else { return false }
                return page.documentToken != docToken
            }
            return rects.isEmpty
        }
        if remainingEmpty {
            store.shownZoom.withLock { $0 = nil }
            store.asksAtShownZoom.withLock { $0 = false }
        }
    }

    /// Before PDFKit redraws a document's tiles, as on a style change: prepare them afresh.
    static func discardPreparedTiles(for document: LaerPDFDocument) {
        let token = document.pageStyle.documentToken
        document.pageStyle.tiles.removeAll { $0.documentToken == token }
    }

    /// PDFKit works through the tiles it asked for while the fingers were still moving, all at a zoom that has passed,
    /// before it gets to the right ones, and shows each as it comes. Such a tile is put together from the right ones,
    /// which are prepared by then, instead of being rendered: the page is sharp at once, and PDFKit soon done.
    private func drawOutdated(_ key: TileKey, of page: LaerPDFPage, box: PDFDisplayBox, clip: CGRect, surface: CGRect,
                              in context: CGContext) -> Bool {
        let store = Self.tiles(of: page)
        guard let zoom = store.shownZoom.withLock({ $0 }), zoom.box == box else { return false }
        if key.isAtZoom(zoom.pixels) {
            store.asksAtShownZoom.withLock { $0 = true }
            return false
        }
        guard store.asksAtShownZoom.withLock({ $0 }), let visible = store.visibleRects.withLock({ $0[key.pageToken] }) else { return false }
        let grid = TileGrid(pixelsPerPoint: zoom.pixels), covered = clip.intersection(surface)
        func keys(over area: CGRect) -> Set<TileKey> {
            guard !area.isNull, !area.isEmpty else { return [] }
            return Set(grid.rows(from: area.minY, to: area.maxY).flatMap { row in
                grid.columns(from: area.minX, to: area.maxX).compactMap { column in
                    let tile = grid.tile(column: column, row: row)
                    return TileKey(page: page, box: box, ctm: tile.ctm, clip: tile.clip)
                }
            })
        }
        let needed = keys(over: covered.intersection(visible))
        guard !needed.isEmpty, let tiles = store.look(at: keys(over: covered), needed: needed) else { return false }
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(LaerPDFPage.darkPaper)
        context.fill(covered)
        context.interpolationQuality = .low
        for tile in tiles { context.draw(tile.image, in: tile.pixels.applying(tile.ctm.inverted())) }
        return true
    }

    private struct TileJob: @unchecked Sendable {
        let page: LaerPDFPage
        let key: TileKey
        let ctm: CGAffineTransform
        let clip: CGRect
        let onScreen: Bool
        let distance: CGFloat
    }

    /// Renders the tiles of every page on screen, and a little beyond so the next rows of a scroll are ready too,
    /// apart from the tile PDFKit has just asked for.
    private func prepareTiles(on grid: TileGrid, box: PDFDisplayBox, quality: CGInterpolationQuality, except asked: TileKey?,
                              in store: TileStore) {
        guard grid.scale.width > 0, grid.scale.height > 0 else { return }
        var jobs: [TileJob] = []
        for (token, visible) in store.visibleRects.withLock({ $0 }) {
            guard let page = LaerPDFPage.page(withToken: token), page.drawsDark, !page.isWorkCancelled else { continue }
            let surface = Self.surface(of: page, box: box)
            let wanted = visible.insetBy(dx: -visible.width * 0.25, dy: -visible.height * 0.25).intersection(surface)
            guard !wanted.isNull, !wanted.isEmpty else { continue }
            let columns = grid.columns(from: wanted.minX, to: wanted.maxX), rows = grid.rows(from: wanted.minY, to: wanted.maxY)
            guard columns.count * rows.count <= 64 else { continue }
            for row in rows {
                for column in columns {
                    let (ctm, clip) = grid.tile(column: column, row: row)
                    guard clip.intersects(wanted), let key = TileKey(page: page, box: box, ctm: ctm, clip: clip) else { continue }
                    let distance = hypot(clip.midX - visible.midX, clip.midY - visible.midY)
                    jobs.append(TileJob(page: page, key: key, ctm: ctm, clip: clip,
                                        onScreen: clip.intersects(visible.intersection(surface)), distance: distance))
                }
            }
        }
        jobs.sort { ($0.onScreen ? 0 : 1, $0.distance) < ($1.onScreen ? 0 : 1, $1.distance) }
        let (claimed, generation) = store.claim(jobs.map { ($0.key, $0.onScreen) }, except: asked)
        let work = jobs.filter { claimed.contains($0.key) }
        guard let first = work.first else { return }
        let fullSize = (first.page.document as? LaerPDFDocument)?.pageStyle.pixelsPerPoint ?? 1
        let enlarged = Self.enlargement(of: Self.surface(of: first.page, box: box).size, ctm: first.ctm, fullSize: fullSize) > 1
        let next = OSAllocatedUnfairLock(initialState: 0)
        for _ in 0..<min(Self.tileWorkers(enlarged: enlarged), work.count) {
            Self.tileQueue.async { [self] in
                while true {
                    let index = next.withLock { index in
                        defer { index += 1 }
                        return index
                    }
                    guard index < work.count else { break }
                    let job = work[index]
                    guard store.start(job.key, generation: generation) else { continue }
                    let isCancelled: () -> Bool = {
                        !store.isWanted(job.key, generation: generation) || !job.page.drawsDark || job.page.isWorkCancelled
                    }
                    let map = isCancelled() ? nil : job.page.pageMap(for: box, renderer: self, wait: true)
                    // Counted among the kept maps, though the page may scroll away before PDFKit draws it.
                    if map != nil, !isCancelled() { keepMap(of: job.page, drawn: false) }
                    let tile: Tile? = if let map, !isCancelled() {
                        render(job.page, map: map, ctm: job.ctm, clip: job.clip, quality: quality,
                               isCancelled: isCancelled) {
                            job.page.drawLightTile(with: box, to: $0)
                        }
                    } else {
                        nil
                    }
                    store.finish(job.key, generation: generation, tile)
                }
                // Once this worker's last tile is too old to be given to PDFKit, however long the work took.
                Self.tileQueue.asyncAfter(deadline: .now() + 5.1) { store.dropUnused() }
            }
        }
    }

    /// What `draw` covers, as a greyscale mask on the scratch grid.
    private static func coverage(width: Int, height: Int, transform: CGAffineTransform, draw: (CGContext) -> Void) -> CGImage? {
        guard let alpha = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return nil }
        alpha.concatenate(transform)
        ReaderPDFPageStyle.originalColors { draw(alpha) }
        guard let data = alpha.data else { return nil }
        let bytes = Data(bytes: data, count: width * height)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func remap(_ input: UnsafeMutableRawPointer, width: Int, height: Int, pixels: CGRect, ctm: CGAffineTransform,
                       map: PageMap, factor: Int) -> CGContext? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        let storageMode: MTLStorageMode = device.hasUnifiedMemory ? .shared : .managed
        descriptor.usage = .shaderRead
        descriptor.storageMode = storageMode
        guard let source = device.makeTexture(descriptor: descriptor) else { return nil }
        descriptor.width = width / factor
        descriptor.height = height / factor
        descriptor.usage = .shaderWrite
        guard let target = device.makeTexture(descriptor: descriptor),
              let enlarged = factor == 1 ? target : enlargedTarget(width: width, height: height),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        let region = MTLRegionMake2D(0, 0, width, height)
        source.replace(region: region, mipmapLevel: 0, withBytes: input, bytesPerRow: width * 4)

        var parameters = parameters(pixels: pixels, ctm: ctm, map: map)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(enlarged, index: 1)
        encoder.setTexture(map.texture, index: 2)
        encoder.setTexture(map.mapped, index: 3)
        encoder.setBytes(&parameters, length: MemoryLayout<ReaderPDFDarkKernel.Parameters>.stride, index: 0)
        if !setPhotos(map.analysis.photos, on: encoder) {
            encoder.endEncoding()
            return nil
        }
        let group = MTLSize(width: 16, height: 16, depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
                                     threadsPerThreadgroup: group)
        if factor > 1 {
            var factor = UInt32(factor)
            encoder.setComputePipelineState(shrinkPipeline)
            encoder.setTexture(enlarged, index: 0)
            encoder.setTexture(target, index: 1)
            encoder.setBytes(&factor, length: MemoryLayout<UInt32>.stride, index: 0)
            encoder.dispatchThreadgroups(MTLSize(width: (target.width + 15) / 16, height: (target.height + 15) / 16, depth: 1),
                                         threadsPerThreadgroup: group)
        }
        encoder.endEncoding()
        if !device.hasUnifiedMemory {
            guard let blit = commands.makeBlitCommandEncoder() else { return nil }
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let result = CGContext(data: nil, width: target.width, height: target.height, bitsPerComponent: 8,
                                     bytesPerRow: target.width * 4, space: Self.colorSpace, bitmapInfo: Self.tileFormat),
              let bytes = result.data else { return nil }
        target.getBytes(bytes, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height),
                        mipmapLevel: 0)
        return result
    }

    /// The page's photo rectangles, copied into the command where Metal allows it (4 KB).
    private func setPhotos(_ photos: [CGRect], on encoder: MTLComputeCommandEncoder) -> Bool {
        // The kernel's buffer may not be empty.
        let corners = photos.isEmpty ? [.zero] : photos.map(Self.corners)
        let length = corners.count * MemoryLayout<SIMD4<Float>>.stride
        if length <= 4096 {
            encoder.setBytes(corners, length: length, index: 1)
        } else {
            guard let buffer = device.makeBuffer(bytes: corners, length: length) else { return false }
            encoder.setBuffer(buffer, offset: 0, index: 1)
        }
        return true
    }

    private static func corners(_ rect: CGRect) -> SIMD4<Float> {
        SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY))
    }

    private func enlargedTarget(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    private func parameters(pixels: CGRect, ctm: CGAffineTransform, map: PageMap) -> ReaderPDFDarkKernel.Parameters {
        let analysis = map.analysis
        // Texel centre (rows from the top) → device pixel → page user space → map texel (rows from the top).
        let toDevice = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: pixels.minX, ty: pixels.maxY)
        let toMap = CGAffineTransform(a: analysis.scale, b: 0, c: 0, d: -analysis.scale,
                                      tx: -analysis.scale * analysis.origin.x,
                                      ty: CGFloat(analysis.height) + analysis.scale * analysis.origin.y)
        var parameters = Self.parameters(matrix: toDevice.concatenating(ctm.inverted()).concatenating(toMap), map: analysis)
        let page = map.surface.applying(ctm).applying(toDevice.inverted())

        // Tiny thumbnails can have no fully covered pixel on one axis.
        func limits(_ low: CGFloat, _ high: CGFloat, _ size: CGFloat) -> (Int32, Int32) {
            let first = Int32(max(0, ceil(low))), last = Int32(min(size, floor(high))) - 1
            return first <= last ? (first, last) : (0, Int32(size) - 1)
        }
        let x = limits(page.minX, page.maxX, pixels.width)
        let y = limits(page.minY, page.maxY, pixels.height)
        parameters.interior = SIMD4(x.0, y.0, x.1, y.1)
        return parameters
    }

    private static func parameters(matrix m: CGAffineTransform, map analysis: ReaderPDFDarkAnalysis) -> ReaderPDFDarkKernel.Parameters {
        var scans = [SIMD4<Float>](repeating: .zero, count: ReaderPDFDarkKernel.maxScans)
        for (i, rect) in analysis.scans.prefix(scans.count).enumerated() { scans[i] = corners(rect) }
        return .init(
            matrix: SIMD4(Float(m.a), Float(m.b), Float(m.c), Float(m.d)), offset: SIMD2(Float(m.tx), Float(m.ty)),
            mapSize: SIMD2(Int32(analysis.width), Int32(analysis.height)),
            paper: SIMD4(analysis.paper, 0), noise: analysis.noise, photoCount: Int32(analysis.photos.count),
            scanCount: Int32(min(analysis.scans.count, ReaderPDFDarkKernel.maxScans)),
            scans: (scans[0], scans[1], scans[2], scans[3])
        )
    }
}
