import Foundation
import PDFKit

public struct DocumentSearchPage: Sendable, Equatable {
    public var index: Int?
    public var text: String

    public init(index: Int?, text: String) {
        self.index = index
        self.text = text
    }
}

public enum DocumentSearchText {
    public static let formats: Set<String> = Set(["pdf", "txt", "md", "markdown"]).union(OfficeSearchText.formats)
    /// Slides and scans are mostly pictures, which are not read for text, so a file may be far larger than its text.
    static let maxFileSize = 512 * 1024 * 1024
    static let maxPDFPages = 400
    private static let maxTextSize = 400_000

    public enum Result: Sendable, Equatable {
        case readable([DocumentSearchPage], partial: Bool)
        case unsupported, tooLarge, encrypted, unreadable, noText
        /// The file was not read, unlike `unreadable`, where it was and makes no sense. Another try may work.
        case notRead
    }

    /// Reads the saved original only. The caller runs this on a background executor.
    public static func extract(from url: URL) throws -> Result {
        try Task.checkCancellation()
        let format = url.pathExtension.lowercased()
        guard formats.contains(format) else { return .unsupported }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let fileSize = values.fileSize, canRead(url) else { return .notRead }
        guard fileSize <= maxFileSize else { return .tooLarge }
        if OfficeSearchText.formats.contains(format) { return try OfficeSearchText.extract(from: url, format: format, maxText: maxTextSize) }

        if format == "pdf" {
            guard let document = PDFDocument(url: url) else { return .unreadable }
            guard !document.isLocked else { return .encrypted }
            var pages: [DocumentSearchPage] = []
            var remaining = maxTextSize
            let pageLimit = min(document.pageCount, maxPDFPages)
            var partial = pageLimit < document.pageCount
            for index in 0..<pageLimit {
                try Task.checkCancellation()
                guard remaining > 0 else { partial = true; break }
                let text = autoreleasepool { document.page(at: index)?.string }
                guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    partial = true
                    continue
                }
                let clipped = String(text.prefix(min(remaining, 24_000)))
                partial = partial || clipped != text
                remaining -= clipped.count
                pages.append(DocumentSearchPage(index: index, text: clipped))
            }
            return pages.isEmpty ? .noText : .readable(pages, partial: partial)
        }

        // UTF-8 text only. Read a bounded prefix, allowing up to four bytes per scalar.
        guard let input = try? FileHandle(forReadingFrom: url) else { return .notRead }
        defer { try? input.close() }
        let start: Data?
        do { start = try input.read(upToCount: maxTextSize * 4) } catch { return .notRead }
        guard let bytes = start, !bytes.isEmpty else { return .noText }
        let utf8 = fileSize > bytes.count ? bytes.dropLast(3) : bytes[...]
        guard let text = String(data: Data(utf8), encoding: .utf8) ?? (fileSize > bytes.count ? String(decoding: bytes, as: UTF8.self) : nil)
        else { return .unreadable }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noText }
        let bounded = String(text.prefix(maxTextSize))
        return .readable([DocumentSearchPage(index: nil, text: bounded)], partial: fileSize > bytes.count || bounded != text)
    }

    /// PDFKit and the Office reader answer a refused file as they do a damaged one, so ask macOS first.
    private static func canRead(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do { _ = try file.read(upToCount: 1) } catch { return false }
        return true
    }
}
