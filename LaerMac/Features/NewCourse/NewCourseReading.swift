import Foundation
import LaerCore

/// A teacher's reading can be a citation, a labelled link, or a citation followed by its URL.
/// Keep each line in the teacher's order without relying on what a course calls its fields.
struct NewCourseReading: Equatable {
    var title: String
    var link: URL?
    /// The teacher's own heading over the lines or files below it ("Readings:"), not something to read.
    var isLabel: Bool { link == nil && title.hasSuffix(":") }

    static func rows(in column: PlanPreview.Column, site: URL?) -> [Self] {
        var rows: [Self] = []
        for line in column.readingLines {
            var title = ""
            var link: URL?
            var tookAddress = false
            /// The words before the address.
            var before = ""
            /// The brackets an address stood alone in go with it.
            func append(_ text: String) {
                defer { tookAddress = false }
                let before = title.trimmingCharacters(in: .whitespaces)
                let after = text.drop(while: \.isWhitespace)
                guard tookAddress, let open = before.last, let close = after.first, ["()", "[]"].contains("\(open)\(close)") else {
                    title += text
                    return
                }
                let rest = after.dropFirst()
                let gap = rest.first.map { $0.isLetter || $0.isNumber } == true ? " " : ""
                title = before.dropLast().trimmingCharacters(in: .whitespaces) + gap + rest
            }
            func appendRow() {
                let trim = link == nil ? CharacterSet.whitespacesAndNewlines : Self.linkSeparators
                let text = title.trimmingCharacters(in: trim)
                guard !text.isEmpty || link != nil else { return }
                rows.append(Self(title: text.nonEmpty ?? String(localized: "Open link"), link: link))
            }
            for run in line {
                guard let address = run.link,
                      let url = webAddress(address) ?? site.flatMap({ ReaderRoute.websiteURL(address, site: $0) }) else {
                    append(run.text)
                    continue
                }
                if let link, link != url {
                    let after = title.hasPrefix(before) ? title.dropFirst(before.count).trimmingCharacters(in: Self.linkSeparators) : ""
                    let heads = before.trimmingCharacters(in: .whitespaces).hasSuffix(":")
                    if heads, after.isEmpty {
                        // Words over several addresses are the name of none of them.
                        rows.append(Self(title: before.trimmingCharacters(in: .whitespacesAndNewlines), link: nil))
                        title = ""
                        appendRow()
                    } else if heads, after.hasSuffix(":") {
                        // "Article: … Slides: …": each address has its own name.
                        title = before
                        appendRow()
                        title = after + " "
                    } else {
                        appendRow()
                        title = ""
                    }
                }
                if link != url { before = title }
                link = url
                // A detector may add the scheme to an address the teacher wrote without one.
                if webAddress(run.text) == nil && !url.absoluteString.hasSuffix("://" + run.text) && run.text != address {
                    append(run.text)
                } else {
                    tookAddress = true
                }
            }
            appendRow()
        }
        return naming(rows)
    }

    /// Lines ending in a colon say what the link below them is, so they become its name rather than rows of
    /// their own. With no link after them, or several, they head what follows and stay as written.
    private static func naming(_ rows: [Self]) -> [Self] {
        var named: [Self] = []
        var labels: [Self] = []
        for (index, row) in rows.enumerated() {
            if row.isLabel {
                labels.append(row)
                continue
            }
            var row = row
            // An address on a line of its own opens the text named above it.
            if row.title == String(localized: "Open link"), labels.isEmpty, let above = named.last, above.link == nil, !above.isLabel {
                named[named.count - 1].link = row.link
                continue
            }
            if row.link != nil, !labels.isEmpty, rows.dropFirst(index + 1).first?.link == nil {
                let label = labels.map(\.title).joined(separator: " ")
                row.title = row.title == String(localized: "Open link") ? String(label.dropLast()) : label + " " + row.title
            } else {
                named += labels
            }
            labels = []
            named.append(row)
        }
        return named + labels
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
