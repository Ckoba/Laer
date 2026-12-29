import Foundation
import LaerCore

/// A file, website fallback, or New tab in the reader.
struct ViewerItem: Identifiable, Hashable {
    var id: String
    var title: String
    /// Nil while downloading, or for a tab without a local file.
    var fileURL: URL?
    /// A PDF page to show first, zero-based, such as a course's rows in an exam plan.
    var startPage: Int?
    var searchMatch: String?
    /// Identifies this open while the preview gives way to the downloaded file.
    var openingID: UUID? = nil
    var firstPDFPage: Data? = nil
    var websiteURL: URL? = nil
    var pagesRequest: UUID? = nil
    var courseId: Int? = nil
    var planReadings: [Resource] = []
    var pageRequest: UUID? = nil

    /// A New tab page rather than a file.
    var isNewTab: Bool { id.hasPrefix(Self.newTabPrefix) }

    private static let newTabPrefix = "newtab:"

    static func newTab() -> ViewerItem {
        ViewerItem(id: newTabPrefix + UUID().uuidString, title: "New tab", fileURL: nil)
    }

    var isWord: Bool { OfficeConversions.isWord(fileURL) }
    var supportsPDFConversion: Bool { OfficeConversions.converts(fileURL) }

    /// Such as "PDF · 567 KB".
    var typeAndSize: String {
        if websiteURL != nil { return String(localized: "Website") }
        guard let fileURL else { return String(localized: "Opening") }
        let kind = fileURL.pathExtension.uppercased()
        let bytes = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return kind.isEmpty ? size : "\(kind) · \(size)"
    }
}
