import AppKit
import Foundation
import Observation
import WebKit

/// The app's one owner of Office-to-PDF conversion: which files convert, the job for each file,
/// the cached PDFs, failures, and the person's choice to see a file's original. The viewer, the
/// menu bar's look-ahead and Lecture briefs all go through it.
///
/// The Quick Look helper keeps its own allowlist as a second check (decision 0021), so its list
/// stays separate from the one here.
@MainActor
@Observable
final class OfficeConversions {
    nonisolated static let slideExtensions: Set<String> = ["ppt", "pptx", "key", "pps", "ppsx"]
    nonisolated static let wordExtensions: Set<String> = ["doc", "docx"]
    nonisolated private static let convertibleExtensions = slideExtensions.union(wordExtensions)

    nonisolated static func converts(_ url: URL?) -> Bool { converts(extension: url?.pathExtension ?? "") }
    nonisolated static func converts(named filename: String) -> Bool { converts(extension: (filename as NSString).pathExtension) }
    nonisolated static func converts(extension ext: String) -> Bool { convertibleExtensions.contains(ext.lowercased()) }
    nonisolated static func isWord(_ url: URL?) -> Bool { isWord(extension: url?.pathExtension ?? "") }
    nonisolated static func isWord(extension ext: String) -> Bool { wordExtensions.contains(ext.lowercased()) }
    nonisolated static func isSlides(extension ext: String) -> Bool { slideExtensions.contains(ext.lowercased()) }

    /// Finished PDFs and the originals they were made from, by file id.
    private var finished: [String: (source: URL, pdf: URL)] = [:]
    var converted: [String: URL] { finished.mapValues { $0.pdf } }
    /// Files whose last conversion failed. Look-ahead skips them; opening one tries again.
    private(set) var failed: Set<String> = []
    /// Office files the person switched to their original view.
    private(set) var shownAsOriginal: Set<String> = []
    /// Conversions in flight, whose pages the viewer shows as they arrive.
    private var jobs: [String: OfficePDFConverter] = [:]
    @ObservationIgnored private var preparation: OfficePDFConverter.Preparation?

    private let cacheRoot: URL
    private let connect: @Sendable () -> NSXPCConnection

    /// - Parameters:
    ///   - cacheRoot: Where converted PDFs are kept, one folder per file id.
    ///   - connect: Opens a connection to a `QuickLookPreviewing` service. The app uses its helper.
    init(cacheRoot: URL = OfficeConversions.defaultCacheRoot,
         connect: @escaping @Sendable () -> NSXPCConnection = OfficeConversions.helperConnection) {
        self.cacheRoot = cacheRoot
        self.connect = connect
    }

    static var defaultCacheRoot: URL {
        let caches = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: "ConvertedOffice", directoryHint: .isDirectory)
    }

    nonisolated static func helperConnection() -> NSXPCConnection {
        NSXPCConnection(serviceName: (Bundle.main.bundleIdentifier ?? "app.laer.Laer") + ".QuickLookService")
    }

    // MARK: - Reading state

    /// The conversion in flight for this exact file, if any.
    func job(for id: String, source: URL?) -> OfficePDFConverter? {
        guard let job = jobs[id], job.source == source else { return nil }
        return job
    }

    func isConverting(_ id: String) -> Bool { jobs[id] != nil }

    /// What the viewer shows for a file: its PDF unless the person chose the original.
    func shownURL(id: String, source: URL?) -> URL? {
        if showsOriginal(id) { return source }
        return pdf(for: id, source: source) ?? source
    }

    /// Reopening a PowerPoint file directly in Quick Look repeats its uncorrected
    /// layout. Only the preview uses the fitted pages. File actions keep the source.
    func quickLookURL(id: String, source: URL) -> URL {
        guard Self.isSlides(extension: source.pathExtension), source.pathExtension.lowercased() != "key" else { return source }
        return pdf(for: id, source: source) ?? source
    }

    /// The finished PDF of this exact file, if any.
    func pdf(for id: String, source: URL?) -> URL? {
        guard let match = finished[id], match.source == source else { return nil }
        return match.pdf
    }

    func showsOriginal(_ id: String) -> Bool { shownAsOriginal.contains(id) }

    func setShowsOriginal(_ showsOriginal: Bool, for id: String) {
        if showsOriginal {
            shownAsOriginal.insert(id)
        } else {
            shownAsOriginal.remove(id)
        }
    }

    // MARK: - Converting

    /// The PDF of a saved Office file: from the cache, from the job already running, or converted now.
    /// A failure is remembered until the file changes; calling again tries again.
    @discardableResult
    func convert(_ source: URL, id: String) async throws -> URL {
        try Task.checkCancellation()
        if let cached = cachedPDF(for: source, id: id) { return cached }
        return try await start(source, id: id).result()
    }

    /// Records and returns a PDF already in the cache for this file.
    @discardableResult
    func cachedPDF(for source: URL, id: String) -> URL? {
        let url = cacheDirectory(for: id, source: source).appending(path: source.lastPathComponent + ".pdf")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        finished[id] = (source, url)
        failed.remove(id)
        return url
    }

    /// Joins the job for this file or starts one, without waiting for it.
    @discardableResult
    func start(_ source: URL, id: String) -> OfficePDFConverter {
        if let existing = job(for: id, source: source) { return existing }
        jobs.removeValue(forKey: id)?.cancel()
        failed.remove(id)
        let prepared = preparation
        preparation = nil
        let job = OfficePDFConverter(source: source, folder: cacheDirectory(for: id, source: source), connect: connect, prepared: prepared)
        jobs[id] = job
        job.start { [weak self, weak job] result in
            guard let self, let job, self.jobs[id] === job else { return }
            self.jobs[id] = nil
            switch result {
            case let .success(url):
                self.finished[id] = (source, url)
            case let .failure(error):
                if !(error is CancellationError) { self.failed.insert(id) }
            }
        }
        return job
    }

    /// Warms WebKit and the helper while an Office file downloads.
    func prepare() {
        guard preparation == nil else { return }
        preparation = OfficePDFConverter.prepare(connect())
        Perf.mark("office renderer preparation started")
    }

    // MARK: - Invalidation

    /// The saved original was replaced or removed, so its PDF and any failure no longer apply.
    func invalidate(_ id: String) {
        jobs.removeValue(forKey: id)?.cancel()
        finished[id] = nil
        failed.remove(id)
        try? FileManager.default.removeItem(at: cacheDirectory(for: id))
    }

    /// Stops every job and the warm renderer, for account changes. Cached PDFs stay.
    func cancelAll() {
        preparation?.connection.invalidate()
        preparation = nil
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
    }

    /// Forgets everything about the account's files. Cached PDFs stay until `removeCachedFiles()`.
    func reset() {
        cancelAll()
        finished = [:]
        failed = []
        shownAsOriginal = []
    }

    /// Converted copies hold course content, so they go with the account.
    func removeCachedFiles() {
        reset()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    /// An earlier version of Laer left running still reads its own PDFs.
    nonisolated static var isOnlyCopyOpen: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).allSatisfy { $0 == .current }
    }

    /// Deletes PDFs an earlier version of Laer made and this one never opens: the ones converted again since into the
    /// folders below, and the older cache beside this one. Run at launch, off the main thread, and only as the one
    /// copy of Laer open: an earlier version left running still reads them.
    nonisolated static func removeSuperseded(in root: URL) {
        let files = FileManager.default
        try? files.removeItem(at: root.deletingLastPathComponent().appending(path: "ConvertedSlides", directoryHint: .isDirectory))
        for document in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for entry in (try? files.contentsOfDirectory(at: document, includingPropertiesForKeys: nil)) ?? []
            where ![slidesFolder, wordFolder].contains(entry.lastPathComponent) {
                try? files.removeItem(at: entry)
            }
        }
    }

    nonisolated private static let slidesFolder = "slides-v2"
    nonisolated private static let wordFolder = "word-v2"

    func cacheDirectory(for id: String, source: URL? = nil) -> URL {
        let safe = id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let directory = cacheRoot.appending(path: safe, directoryHint: .isDirectory)
        // Rebuild slide PDFs captured before text fitting, leaving saved originals intact.
        if let source, Self.isSlides(extension: source.pathExtension) {
            return directory.appending(path: Self.slidesFolder, directoryHint: .isDirectory)
        }
        // Regenerate Word PDFs made before Quick Look's minimum page height was removed.
        return Self.isWord(source) ? directory.appending(path: Self.wordFolder, directoryHint: .isDirectory) : directory
    }
}
