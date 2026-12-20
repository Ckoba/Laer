import AppKit
import Foundation
import Observation
import OSLog
import PDFKit
import QuickLookThumbnailing
import WebKit

enum OfficePDFConverterError: Error {
    case previewUnavailable
    case printFailed
}

/// One Office file becoming a PDF. Quick Look produces the local HTML preview and WebKit captures
/// it as PDF pages. `OfficeConversions` creates, caches and invalidates these jobs.
@MainActor
@Observable
final class OfficePDFConverter: NSObject, WKNavigationDelegate {
    private static let websiteData = WKWebsiteDataStore.nonPersistent()
    struct Preparation {
        let view: WKWebView
        // Keeps the helper running until the conversion opens its own connection.
        let connection: NSXPCConnection
    }

    @ObservationIgnored private var loaded: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var previewNavigation: WKNavigation?
    @ObservationIgnored private var task: Task<URL, Error>?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let connect: @Sendable () -> NSXPCConnection
    @ObservationIgnored private var prepared: Preparation?
    let source: URL
    private(set) var coverPDF: Data?
    private(set) var capturedPages: [Data] = []
    var hasPreview: Bool { coverPDF != nil || !capturedPages.isEmpty }
    private(set) var isFinished = false

    init(source: URL, folder: URL, connect: @escaping @Sendable () -> NSXPCConnection, prepared: Preparation?) {
        self.source = source
        self.folder = folder
        self.connect = connect
        self.prepared = prepared
        super.init()
    }

    /// A blank render view and a warmed helper connection for the next job.
    static func prepare(_ connection: NSXPCConnection) -> Preparation {
        let view = makeRenderView()
        view.loadHTMLString("", baseURL: nil)
        connection.remoteObjectInterface = NSXPCInterface(with: QuickLookPreviewing.self)
        connection.resume()
        prepareService(on: connection)
        return Preparation(view: view, connection: connection)
    }

    static func prepareService(
        on connection: NSXPCConnection, completion: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        // XPC delivers errors and replies on its connection queue.
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in completion(false) }
        guard let service = proxy as? QuickLookPreviewing else {
            completion(false)
            return
        }
        service.preparePreview { @Sendable in completion(true) }
    }

    /// Runs the conversion once; `finished` hears the outcome on the main actor before any waiter.
    func start(finished: @escaping @MainActor (Result<URL, Error>) -> Void) {
        guard task == nil else { return }
        task = Task {
            do {
                let url = try await run()
                finished(.success(url))
                return url
            } catch {
                finished(.failure(error))
                throw error
            }
        }
    }

    func cancel() {
        task?.cancel()
        prepared?.connection.invalidate()
        prepared = nil
    }

    func result() async throws -> URL {
        guard let task else { throw OfficePDFConverterError.previewUnavailable }
        return try await task.value
    }

    private func run() async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appending(path: "LaerOffice-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let log = Logger(subsystem: "app.laer.Laer", category: "convert")
        let prepared = self.prepared
        self.prepared = nil
        defer { prepared?.connection.invalidate() }
        let view = prepared?.view ?? Self.makeRenderView()
        if prepared == nil {
            // Start WebKit while the helper generates HTML.
            view.loadHTMLString("", baseURL: nil)
        } else {
            Perf.mark("office prepared renderer used")
        }
        let destination = folder.appending(path: source.lastPathComponent + ".pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = work.appending(path: "output.pdf")
        let pages = try await renderOfficeFile(source, in: work, using: view)
        log.notice("rendered \(pages.count) pages")
        guard !pages.isEmpty else { throw OfficePDFConverterError.printFailed }
        try Task.checkCancellation()
        // Encode a separate document off the UI thread while the reader uses its own pages.
        let written = await Task.detached(priority: .userInitiated) { Self.write(pages, to: staged) }.value
        try Task.checkCancellation()
        guard written else { throw OfficePDFConverterError.printFailed }
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // A second Laer process can finish the same file while this one is saving it.
            guard FileManager.default.fileExists(atPath: destination.path) else { throw error }
        }
        isFinished = true
        Perf.mark("office full PDF ready")
        return destination
    }

    private func renderOfficeFile(_ source: URL, in work: URL, using view: WKWebView) async throws -> [Data] {
        let ext = source.pathExtension.lowercased()
        let complete = work.appendingPathComponent("Complete", isDirectory: true)
        try FileManager.default.createDirectory(at: complete, withIntermediateDirectories: false)
        // The helper only reads files inside this scratch folder; on APFS the copy is a clone.
        let input = work.appendingPathComponent("Document." + ext, isDirectory: false)
        try FileManager.default.copyItem(at: source, to: input)
        // The system's own picture of the first slide shows while Quick Look writes the whole deck.
        let cover = OfficeConversions.isSlides(extension: ext) ? Task { [weak self] in
            guard let page = await Self.coverPage(for: source), !Task.isCancelled,
                  let self, self.capturedPages.isEmpty else { return }
            self.coverPDF = page
            Perf.mark("office first page rendered")
        } : nil
        defer { cover?.cancel() }
        let preview = try await Self.quickLookHTML(for: input, in: complete, connect: connect)
        return try await render(preview, in: view, isWord: OfficeConversions.isWord(extension: ext))
    }

    /// A one-page PDF of the file's Quick Look thumbnail, or nil if the system has none.
    nonisolated static func coverPage(for source: URL) async -> Data? {
        let request = QLThumbnailGenerator.Request(
            fileAt: source, size: CGSize(width: 960, height: 960), scale: 2, representationTypes: .thumbnail)
        guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = thumbnail.cgImage
        let size = NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        guard size.width > 0, size.height > 0, let page = PDFPage(image: NSImage(cgImage: image, size: size)) else { return nil }
        let document = PDFDocument()
        document.insert(page, at: 0)
        return document.dataRepresentation()
    }

    /// Asks the helper service to run Quick Look. Its sandbox rules forbid running it from this app.
    /// Cancelling the task closes the connection, which stops Quick Look in the helper at once,
    /// and removes the partial output instead of waiting for the helper's own time limit.
    private nonisolated static func quickLookHTML(
        for source: URL, in directory: URL, connect: @Sendable () -> NSXPCConnection
    ) async throws -> URL {
        try Task.checkCancellation()
        let connection = connect()
        connection.remoteObjectInterface = NSXPCInterface(with: QuickLookPreviewing.self)
        connection.resume()
        defer { connection.invalidate() }
        let closer = ConnectionCloser(connection)
        let succeeded: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let once = OnceFlag()
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                    if once.claim() { continuation.resume(returning: false) }
                } as? QuickLookPreviewing
                guard let proxy else {
                    if once.claim() { continuation.resume(returning: false) }
                    return
                }
                proxy.writePreview(sourcePath: source.path, outputPath: directory.path) { result in
                    if once.claim() { continuation.resume(returning: result) }
                }
            }
        } onCancel: {
            // Invalidation also fires the error handler above, which ends the wait.
            closer.close()
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }
        let html = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "Preview.html" }
        guard succeeded, let html else { throw OfficePDFConverterError.previewUnavailable }
        try Task.checkCancellation()
        Perf.mark("office full HTML ready")
        return html
    }

    private static func makeRenderView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.websiteData
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800), configuration: configuration)
    }

    private func render(_ html: URL, in view: WKWebView, isWord: Bool) async throws -> [Data] {
        // Office files can reference remote images and links; none of them may load.
        guard let rules = await Self.localOnlyRules() else { throw OfficePDFConverterError.previewUnavailable }
        view.configuration.userContentController.removeAllContentRuleLists()
        view.configuration.userContentController.add(rules)
        view.navigationDelegate = self
        // A preview that never finishes loading fails the conversion instead of leaving a spinner.
        let timeout = Task { [weak self] in
            try await Task.sleep(for: Self.loadTimeout)
            view.stopLoading()
            self?.finishLoading(.failure(OfficePDFConverterError.previewUnavailable))
        }
        defer { timeout.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                loaded = continuation
                previewNavigation = view.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
                if previewNavigation == nil { finishLoading(.failure(OfficePDFConverterError.previewUnavailable)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishLoading(.failure(CancellationError())) }
        }
        Logger(subsystem: "app.laer.Laer", category: "convert").notice("preview loaded")
        let script = isWord ? Self.wordPageBoxes : Self.slidePageBoxes
        let result = try await view.callAsyncJavaScript(script, contentWorld: .defaultClient)
        guard let boxes = result as? [[Double]], !boxes.isEmpty else { throw OfficePDFConverterError.printFailed }

        for box in boxes {
            try Task.checkCancellation()
            guard box.count == 4, box.allSatisfy(\.isFinite), box[2] > 0, box[3] > 0 else {
                throw OfficePDFConverterError.printFailed
            }
            let capture = WKPDFConfiguration()
            capture.rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            capturedPages.append(try await view.pdf(configuration: capture))
            if coverPDF != nil { coverPDF = nil }
        }
        return capturedPages
    }

    /// Draws each captured page straight into the output file, so only one parsed page is held at a time.
    /// Web links on a page are carried over; other annotations do not exist in WebKit captures.
    private nonisolated static func write(_ pages: [Data], to url: URL) -> Bool {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else { return false }
        var complete = true
        for bytes in pages {
            let drawn: Bool = autoreleasepool {
                guard let provider = CGDataProvider(data: bytes as CFData),
                      let page = CGPDFDocument(provider)?.page(at: 1) else { return false }
                var box = page.getBoxRect(.mediaBox)
                context.beginPage(mediaBox: &box)
                context.drawPDFPage(page)
                for (link, rect) in webLinks(on: page) { context.setURL(link as CFURL, for: rect) }
                context.endPage()
                return true
            }
            guard drawn else {
                complete = false
                break
            }
        }
        context.closePDF()
        if !complete { try? FileManager.default.removeItem(at: url) }
        return complete
    }

    /// The `http`, `https` and `mailto` link annotations on a page, in page coordinates.
    private nonisolated static func webLinks(on page: CGPDFPage) -> [(URL, CGRect)] {
        guard let dictionary = page.dictionary else { return [] }
        var annotations: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations else { return [] }
        var links: [(URL, CGRect)] = []
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?
            var subtype: UnsafePointer<CChar>?
            var action: CGPDFDictionaryRef?
            var uri: CGPDFStringRef?
            var corners: CGPDFArrayRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  CGPDFDictionaryGetName(annotation, "Subtype", &subtype), let subtype, String(cString: subtype) == "Link",
                  CGPDFDictionaryGetDictionary(annotation, "A", &action), let action,
                  CGPDFDictionaryGetString(action, "URI", &uri), let uri,
                  let text = CGPDFStringCopyTextString(uri) as String?, let link = URL(string: text),
                  ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? ""),
                  CGPDFDictionaryGetArray(annotation, "Rect", &corners), let corners,
                  CGPDFArrayGetCount(corners) == 4 else { continue }
            var values = [CGPDFReal](repeating: 0, count: 4)
            guard (0..<4).allSatisfy({ CGPDFArrayGetNumber(corners, $0, &values[$0]) }) else { continue }
            let rect = CGRect(x: min(values[0], values[2]), y: min(values[1], values[3]),
                              width: abs(values[2] - values[0]), height: abs(values[3] - values[1]))
            links.append((link, rect))
        }
        return links
    }

    private static let slidePageBoxes = """
        document.body.style.background = 'white';
        for (let tries = 0; tries < 100; tries++) {
            if ([...document.images].every(image => image.complete)) { break; }
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        const style = document.createElement('style');
        style.textContent = 'div.slide { -webkit-box-shadow: none !important; }';
        document.head.appendChild(style);
        // Quick Look emits fixed slide coordinates, but omits PowerPoint's AutoFit
        // and can name fonts available only inside Office. WebKit otherwise falls
        // back to Times even for sans-serif text.
        for (const sheet of document.styleSheets) {
            if (sheet.href) continue;
            for (const rule of sheet.cssRules) {
                const family = rule.style?.fontFamily;
                if (!family || family.includes(',')) continue;
                const name = family.replace(/["']/g, '').toLowerCase();
                if (/^(calibri|aptos)/.test(name)) {
                    rule.style.fontFamily = family + ', Carlito, "Gill Sans", sans-serif';
                } else if (name === 'gill sans mt') {
                    rule.style.fontFamily = family + ', "Gill Sans", sans-serif';
                } else if (!/(serif|times|cambria|georgia|garamond|baskerville|palatino)/.test(name)) {
                    rule.style.fontFamily = family + ', sans-serif';
                }
            }
        }
        await document.fonts.ready;

        // Measure the actual lines, not the table used to centre them vertically.
        // Fit only overflowing text frames. Keep the slide, images, paragraph
        // indents and other shapes at their authored positions.
        for (const slide of document.querySelectorAll('div.slide')) {
            const page = slide.getBoundingClientRect();
            for (const frame of slide.children) {
                if (getComputedStyle(frame).position !== 'absolute' ||
                    frame.querySelector('img, svg, table, div.slide')) continue;
                const paragraphs = [...frame.querySelectorAll('p')];
                // Let trailing blank lines use free space below the frame, while
                // preserving the author's bottom spacing at the edge of a slide.
                const end = paragraphs.at(-1);
                while (paragraphs.length && !paragraphs.at(-1).textContent.trim()) paragraphs.pop();
                if (!paragraphs.length) continue;
                const box = frame.getBoundingClientRect();
                if (!box.width || !box.height || box.top >= page.bottom || box.left >= page.right) continue;
                // Quick Look sometimes applies the same hanging indent to both
                // the paragraph and its bullet. Keep the paragraph's tab stop.
                for (const p of paragraphs) {
                    const marker = p.firstElementChild;
                    if (!marker || !marker.nextElementSibling) continue;
                    const indent = -parseFloat(getComputedStyle(p).textIndent);
                    const css = getComputedStyle(marker);
                    if (indent > 0 && parseFloat(css.marginLeft) === -indent && parseFloat(css.paddingRight) >= indent) {
                        Object.assign(marker.style, {display: 'inline-block', marginLeft: '0', paddingRight: '0',
                                                     width: indent + 'px', textIndent: '0'});
                    }
                }
                const fits = () => {
                    return paragraphs.at(-1).getBoundingClientRect().bottom <= box.bottom + 0.5 &&
                           end.getBoundingClientRect().bottom <= page.bottom + 0.5 &&
                           paragraphs.every(p => p.scrollWidth <= p.clientWidth + 1);
                };
                if (fits()) continue;

                // A master style can be much larger than every run. Remove its
                // invisible line-height strut before shrinking any visible text.
                for (const p of paragraphs) {
                    if (!p.children.length || [...p.childNodes].some(n => n.nodeType === 3 && n.textContent.trim())) continue;
                    let largest = 0;
                    for (const child of p.children) largest = Math.max(largest, parseFloat(getComputedStyle(child).fontSize));
                    if (largest > 0 && largest < parseFloat(getComputedStyle(p).fontSize)) p.style.fontSize = largest + 'px';
                }
                if (fits()) continue;
                const runs = [...frame.querySelectorAll('p, span')].map(node => {
                    const css = getComputedStyle(node);
                    const size = parseFloat(css.fontSize);
                    return [node, size, parseFloat(css.paddingTop)];
                });
                function scaleText(scale) {
                    for (const [node, size, padding] of runs) {
                        node.style.fontSize = size * scale + 'px';
                        if (padding) node.style.paddingTop = padding * scale + 'px';
                    }
                }
                let low = 0, high = 1;
                for (let i = 0; i < 9; i++) {
                    const mid = (low + high) / 2;
                    scaleText(mid);
                    if (fits()) low = mid;
                    else high = mid;
                }
                scaleText(low || 1);
            }
        }
        return [...document.querySelectorAll('div.slide')].map(slide => {
            const box = slide.getBoundingClientRect();
            return [box.left + window.scrollX, box.top + window.scrollY, box.width, box.height];
        });
        """

    // CSS columns paginate the Quick Look preview at line boundaries.
    private static let wordPageBoxes = """
    const style = document.createElement('style');
    style.textContent = `
        html { margin: 0; background: white; }
        body { margin: 0 !important; padding: 54px !important; }
        #laer-word-pages {
            width: 504px; height: 684px;
            column-width: 504px; column-gap: 108px; column-fill: auto;
        }
        #laer-word-pages > div { min-height: 0 !important; padding-bottom: 0 !important; }
        img { max-width: 100%; max-height: 684px; object-fit: contain; }
    `;
    document.head.appendChild(style);
    const layout = document.createElement('div');
    layout.id = 'laer-word-pages';
    while (document.body.firstChild) { layout.append(document.body.firstChild); }
    document.body.append(layout);
    const stride = 612, height = 792;
    const width = layout.scrollWidth;
    const count = Math.max(1, Math.ceil(width / stride));
    // Fall back to Quick Look when a fixed-size object overflows a page.
    if (width > (count - 1) * stride + 505 || layout.scrollHeight > 685) { return []; }
    return Array.from({length: count}, (_, page) => [page * stride, 0, stride, height]);
    """

    private static let loadTimeout = Duration.seconds(30)

    /// Blocks every load that is not a local file or inline data. Compiled once per launch.
    private static var localOnlyRuleList: WKContentRuleList?
    // Content rules reject regex disjunctions, so each allowed scheme gets its own rule.
    static let localOnlyRuleSource = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}]
        """

    private static func localOnlyRules() async -> WKContentRuleList? {
        if let localOnlyRuleList { return localOnlyRuleList }
        let store = WKContentRuleListStore.default()
        let identifier = "LaerOfficeLocalOnly-2"
        guard let store else { return nil }
        let list = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: localOnlyRuleSource)
        localOnlyRuleList = list
        return list
    }

    /// Only the local preview and the blank standby page may load in the render view.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let scheme = action.request.url?.scheme?.lowercased() else { return .cancel }
        return scheme == "file" || scheme == "about" ? .allow : .cancel
    }

    private func finishLoading(_ result: Result<Void, Error>) {
        previewNavigation = nil
        loaded?.resume(with: result)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === previewNavigation { finishLoading(.success(())) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === previewNavigation { finishLoading(.failure(error)) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === previewNavigation { finishLoading(.failure(error)) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(.failure(OfficePDFConverterError.previewUnavailable))
    }
}

/// Lets exactly one of several callbacks finish a continuation.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}

/// Lets a cancellation handler close an XPC connection; invalidating is safe from any thread.
private final class ConnectionCloser: @unchecked Sendable {
    private let connection: NSXPCConnection

    init(_ connection: NSXPCConnection) { self.connection = connection }

    func close() { connection.invalidate() }
}
