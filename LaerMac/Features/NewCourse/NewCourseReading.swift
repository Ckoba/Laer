import Foundation
import LaerCore

/// A teacher's reading can be a citation, a labelled link, or a citation followed by its URL.
/// Keep each line in the teacher's order without relying on what a course calls its fields.
struct NewCourseReading: Equatable {
    var title: String
    var link: URL?

    static func rows(in column: PlanPreview.Column, site: URL?) -> [Self] {
        var rows: [Self] = []
        for line in column.readingLines {
            var title = ""
            var link: URL?
            func appendRow() {
                let trim = link == nil ? CharacterSet.whitespacesAndNewlines : Self.linkSeparators
                let text = title.trimmingCharacters(in: trim)
                guard !text.isEmpty || link != nil else { return }
                rows.append(Self(title: text.nonEmpty ?? String(localized: "Open link"), link: link))
            }
            for run in line {
                guard let address = run.link,
                      let url = webAddress(address) ?? site.flatMap({ ReaderRoute.websiteURL(address, site: $0) }) else {
                    title += run.text
                    continue
                }
                if let link, link != url {
                    appendRow()
                    title = ""
                }
                link = url
                // A detector may add the scheme to an address the teacher wrote without one.
                if webAddress(run.text) == nil && !url.absoluteString.hasSuffix("://" + run.text) && run.text != address {
                    title += run.text
                }
            }
            appendRow()
        }
        return rows
    }

    private static let linkSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·|"))

    static func webAddress(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil
        else { return nil }
        return url
    }
}
