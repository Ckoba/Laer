import Foundation

/// The title focus mode shows, as Preview: "Notes.pdf – Page 2 of 15". Page numbers count from the first page,
/// like the page ticks and the "Page N of M" label elsewhere in the reader.
enum ReaderFocusTitle {
    static func text(title: String, page: Int, pageCount: Int) -> String {
        guard pageCount > 0 else { return title }
        let position = String(localized: "Page \(min(max(page, 0), pageCount - 1) + 1) of \(pageCount)")
        return "\(title) – \(position)"
    }
}
