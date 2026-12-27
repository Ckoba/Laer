import Foundation

/// A styled stretch of text inside a block. A line break inside a block is a "\n" in `text`.
public struct RichRun: Hashable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
    public var link: String?
    public var imageSource: String?
    public var underline = false
    public var strikethrough = false

    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, link: String? = nil, imageSource: String? = nil,
                underline: Bool = false, strikethrough: Bool = false) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.link = link
        self.imageSource = imageSource
        self.underline = underline
        self.strikethrough = strikethrough
    }

    fileprivate func sameStyle(as other: RichRun) -> Bool {
        bold == other.bold && italic == other.italic && code == other.code && link == other.link
            && underline == other.underline && strikethrough == other.strikethrough
    }
}

/// One cell of a simple table. Spans are ignored; every cell takes one column.
public struct RichTableCell: Hashable, Sendable {
    public var runs: [RichRun]
    public var isHeader: Bool

    public init(runs: [RichRun], isHeader: Bool = false) {
        self.runs = runs
        self.isHeader = isHeader
    }
}

/// Course text reduced to blocks a native view can draw. Scripts, styles, forms and frames are
/// dropped, and so are the author's colours, fonts and sizes, so text follows the app's theme.
public enum RichBlock: Hashable, Sendable {
    case heading(level: Int, runs: [RichRun])
    case paragraph([RichRun])
    /// `number` is nil for text that continues the item above, after something else interrupted it.
    case listItem(ordered: Bool, number: Int?, depth: Int, runs: [RichRun])
    case quote([RichRun])
    case code(String)
    case image(source: String, alt: String?)
    case embed(source: String)
    case media(sources: [String], kind: CourseMedia.Kind)
    case table(rows: [[RichTableCell]])
    case rule
}

/// A small HTML reader for course text. It is not a browser: unknown tags are ignored and their text kept.
public enum RichText {
    public static func blocks(fromHTML html: String) -> [RichBlock] {
        guard containsMarkup(html) else { return plainBlocks(html) }
        var reader = Reader()
        reader.read(html)
        return reader.finish()
    }

    static func links(in html: String) -> [String] {
        func links(in runs: [RichRun]) -> [String] { runs.flatMap { [$0.link, $0.imageSource].compactMap { $0 } } }
        return blocks(fromHTML: html).flatMap { block in
            switch block {
            case .heading(_, let runs), .paragraph(let runs), .quote(let runs), .listItem(_, _, _, let runs):
                return links(in: runs)
            case .table(let rows):
                return rows.flatMap { $0.flatMap { links(in: $0.runs) } }
            case .image(let source, _), .embed(let source):
                return [source]
            case .media(let sources, _):
                return sources
            case .code, .rule:
                return []
            }
        }
    }

    /// Plain text with paragraph breaks, for accessibility and copying.
    public static func plainText(_ blocks: [RichBlock]) -> String {
        lines(blocks).joined(separator: "\n\n")
    }

    /// Plain text with one line per block, for search and stored text.
    public static func lines(_ blocks: [RichBlock]) -> [String] {
        blocks.compactMap { block -> String? in
            switch block {
            case .heading(_, let runs), .paragraph(let runs), .quote(let runs), .listItem(_, _, _, let runs):
                return runs.map(\.text).joined()
            case .code(let text): return text
            case .image(_, let alt): return alt.flatMap { $0.isEmpty ? nil : $0 }
            case .table(let rows):
                return rows.map { $0.map { $0.runs.map(\.text).joined() }.joined(separator: "\t") }.joined(separator: "\n")
            case .embed, .media, .rule: return nil
            }
        }
    }

    /// One line for a row's preview: every break and run of spaces becomes a single space.
    public static func preview(_ blocks: [RichBlock]) -> String {
        lines(blocks).joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Plain text

    /// True when the text has at least one HTML tag. Messages and some descriptions arrive as plain
    /// text, where line breaks are the author's and must not be collapsed as HTML would.
    static func containsMarkup(_ text: String) -> Bool {
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "<") {
            if text[open...].hasPrefix("<!--") { return true }
            index = text.index(after: open)
            guard let end = Reader.tagEnd(in: text, after: open) else { continue }
            let tag = text[index..<end]
            if htmlTags.contains(Reader.tagName(tag)) || tag.lowercased().hasPrefix("!doctype") { return true }
        }
        return false
    }

    /// Anything else in angle brackets, such as a placeholder or an address, is the author's text.
    private static let htmlTags = Set("""
        a abbr acronym address applet area article aside audio b base basefont bdi bdo big blink blockquote body br button \
        canvas caption center cite code col colgroup data datalist dd del details dfn dialog dir div dl dt em embed \
        fieldset figcaption figure font footer form frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html i iframe \
        img input ins kbd label legend li link main map mark marquee math menu menuitem meta meter nav nobr noframes \
        noscript object ol optgroup option output p param picture pre progress q rp rt ruby s samp script section select \
        slot small source span strike strong style sub summary sup svg table tbody td template textarea tfoot th thead \
        time title tr track tt u ul var video wbr
        """.split(separator: " ").map(String.init))

    /// Plain text as paragraphs at blank lines, keeping single line breaks, with web and mail
    /// addresses made into links.
    static func plainBlocks(_ text: String) -> [RichBlock] {
        let decoded = Entities.decode(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return decoded.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression) }
            .split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map { RichBlock.paragraph(linkified($0.joined(separator: "\n"))) }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func linkified(_ text: String) -> [RichRun] {
        guard let detector, text.contains(".") else { return [RichRun(text: text)] }
        var runs: [RichRun] = []
        var cursor = text.startIndex
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let url = match.url,
                  let link = Reader.safeLink(url.absoluteString), link.contains(":") else { continue }
            if cursor < range.lowerBound { runs.append(RichRun(text: String(text[cursor..<range.lowerBound]))) }
            runs.append(RichRun(text: String(text[range]), link: link))
            cursor = range.upperBound
        }
        if cursor < text.endIndex { runs.append(RichRun(text: String(text[cursor...]))) }
        return runs.isEmpty ? [RichRun(text: text)] : runs
    }

    // MARK: - Reader

    private struct ListContext {
        var ordered: Bool
        var nextNumber = 1
        var item: ListItem?
    }

    /// An open `<li>`, and the block holding its text so far.
    private struct ListItem {
        var number: Int
        var block: Int?
    }

    /// Inline styling an open tag adds; nil leaves the outer style alone.
    private struct InlineFrame {
        var tag: String
        var bold: Bool?
        var italic: Bool?
        var underline: Bool?
        var strikethrough: Bool?
        var code: Bool?
    }

    private struct Reader {
        var blocks: [RichBlock] = []
        var runs: [RichRun] = []
        var inline: [InlineFrame] = []
        var links: [String?] = []
        var lists: [ListContext] = []
        var headingLevel: Int?
        var quoteDepth = 0
        var preText: String?
        var skipDepth = 0
        /// An open `<li>` outside any list.
        var looseItem: ListItem?
        var tableDepth = 0
        var tableRows: [[RichTableCell]] = []
        var tableRow: [RichTableCell]?
        var cell: RichTableCell?
        var tableMedia: [RichBlock] = []
        var media: (kind: CourseMedia.Kind, sources: [String])?

        mutating func read(_ html: String) {
            var index = html.startIndex
            while index < html.endIndex {
                if html[index...].hasPrefix("<!--") {
                    index = html[index...].range(of: "-->")?.upperBound ?? html.endIndex
                } else if html[index] == "<", let close = Self.tagEnd(in: html, after: index) {
                    let tag = html[html.index(after: index)..<close]
                    if Self.isAddress(tag) {
                        let address = String(tag)
                        links.append(Self.safeLink(address))
                        text(address.lowercased().hasPrefix("mailto:") ? String(address.dropFirst(7)) : address)
                        links.removeLast()
                    } else {
                        handle(tag: String(tag))
                    }
                    index = html.index(after: close)
                } else {
                    let next = html[index...].firstIndex(of: "<") ?? html.endIndex
                    if next == index {
                        // A "<" that opens no tag: keep it as text.
                        text("<")
                        index = html.index(after: index)
                    } else {
                        text(String(html[index..<next]))
                        index = next
                    }
                }
            }
        }

        /// A tag's lowercased name, without the slash that closes it.
        static func tagName(_ tag: Substring) -> String {
            (tag.hasPrefix("/") ? tag.dropFirst() : tag).prefix { !$0.isWhitespace && $0 != "/" }.lowercased()
        }

        /// `<https://…>` and `<mailto:…>`, as mail apps write addresses.
        static func isAddress(_ tag: Substring) -> Bool {
            let lower = tag.lowercased()
            return ["http://", "https://", "mailto:"].contains(where: lower.hasPrefix) && !lower.contains(where: \.isWhitespace)
        }

        /// The ">" of the tag that "<" opens, or nil when it opens none, as in "x < 3" or "a<b and c>d".
        static func tagEnd(in html: String, after start: String.Index) -> String.Index? {
            guard let end = closingBracket(in: html, after: start) else { return nil }
            let tag = html[html.index(after: start)..<end]
            if tag.hasPrefix("!") || tag.hasPrefix("?") || isAddress(tag) { return end }
            let name = tagName(tag)
            guard let first = name.unicodeScalars.first, ("a"..."z").contains(first),
                  name.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || "0123456789:-_.".unicodeScalars.contains($0)) })
            else { return nil }
            // A one-letter tag takes only known bare attributes, so "a<b and c>d" compares.
            let rest = tag.drop { $0 == "/" }.dropFirst(name.count)
            if name.count == 1, !rest.contains("="),
               !rest.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).allSatisfy({ bareAttributes.contains($0.lowercased()) }) { return nil }
            return end
        }

        /// Attributes that may stand without a value in a one-letter tag.
        private static let bareAttributes: Set<String> = [
            "align", "class", "contenteditable", "dir", "download", "draggable", "hidden", "href", "id", "inert", "itemscope",
            "lang", "name", "nowrap", "rel", "spellcheck", "style", "target", "title", "translate",
        ]

        private static func closingBracket(in html: String, after start: String.Index) -> String.Index? {
            var quote: Character?
            var index = html.index(after: start)
            while index < html.endIndex {
                let character = html[index]
                if let openQuote = quote {
                    if character == openQuote { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if character == ">" {
                    return index
                } else if character == "<" {
                    return nil
                }
                html.formIndex(after: &index)
            }
            return nil
        }

        mutating func finish() -> [RichBlock] {
            finishMedia()
            finishPre()
            if tableDepth > 0 {
                tableDepth = 1
                closeTable()
            }
            flush()
            return blocks
        }

        mutating func text(_ raw: String) {
            guard skipDepth == 0, media == nil else { return }
            let decoded = Entities.decode(raw)
            if preText != nil {
                preText! += decoded
                return
            }
            let collapsed = decoded.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            guard !collapsed.isEmpty else { return }
            if collapsed == " ", runs.isEmpty { return }
            append(collapsed)
        }

        mutating func append(_ text: String) {
            var run = RichRun(text: text, link: links.last ?? nil)
            for frame in inline {
                if let value = frame.bold { run.bold = value }
                if let value = frame.italic { run.italic = value }
                if let value = frame.underline { run.underline = value }
                if let value = frame.strikethrough { run.strikethrough = value }
                if let value = frame.code { run.code = value }
            }
            if var last = runs.last, last.sameStyle(as: run) {
                last.text += text
                runs[runs.count - 1] = last
            } else {
                runs.append(run)
            }
        }

        mutating func handle(tag raw: String) {
            if raw.hasPrefix("!") || raw.hasPrefix("?") { return }
            let isClosing = raw.hasPrefix("/")
            let body = isClosing ? String(raw.dropFirst()) : raw
            let name = Self.tagName(raw[...])
            let attributes = Attributes(body)

            if ["script", "style", "noscript", "template", "form", "select", "button", "textarea", "svg", "head", "title"].contains(name) {
                if raw.hasSuffix("/") { return }
                skipDepth += isClosing ? (skipDepth > 0 ? -1 : 0) : 1
                return
            }
            guard skipDepth == 0 else { return }

            // A video left open in a table cell ends with the cell, or it would swallow the rest of the text.
            if tableDepth > 0, ["td", "th", "tr", "table"].contains(name) { finishMedia() }
            if media != nil {
                if (name == "video" || name == "audio") && isClosing {
                    finishMedia()
                } else if name == "source", !isClosing, let source = attributes["src"].flatMap(Self.safeLink) {
                    media?.sources.append(source)
                }
                return
            }

            if let frame = Self.inlineFrame(name, attributes: attributes, inPre: preText != nil) {
                if isClosing {
                    if let index = inline.lastIndex(where: { $0.tag == name }) { inline.remove(at: index) }
                } else if !raw.hasSuffix("/") {
                    inline.append(frame)
                }
                return
            }

            switch (name, isClosing) {
            case ("a", false): links.append(attributes["href"].flatMap(Self.safeLink))
            case ("a", true): if !links.isEmpty { links.removeLast() }
            case ("br", _):
                if preText != nil { preText! += "\n" } else { append("\n") }
            case ("table", false):
                flush()
                tableDepth += 1
                if tableDepth == 1 {
                    tableRows = []
                    tableRow = nil
                    cell = nil
                }
            case ("table", true):
                if tableDepth == 1 { closeTable() } else { flush() }
                tableDepth = max(0, tableDepth - 1)
            case ("tr", _) where tableDepth == 1:
                closeRow()
                if !isClosing { tableRow = [] }
            case ("td", false) where tableDepth == 1, ("th", false) where tableDepth == 1:
                closeCell()
                if tableRow == nil { tableRow = [] }
                cell = RichTableCell(runs: [], isHeader: name == "th")
            case ("td", true) where tableDepth == 1, ("th", true) where tableDepth == 1:
                closeCell()
            case ("td", true), ("th", true):
                append(" ")
            case ("p", _), ("div", _), ("section", _), ("article", _), ("header", _), ("footer", _), ("main", _),
                 ("aside", _), ("nav", _), ("center", _), ("address", _), ("details", _), ("summary", _),
                 ("tr", _), ("figure", _), ("figcaption", _), ("caption", _), ("dl", _), ("dt", _), ("dd", _):
                flush()
            case ("h1", false), ("h2", false), ("h3", false), ("h4", false), ("h5", false), ("h6", false):
                flush()
                headingLevel = Int(name.dropFirst())
            case ("h1", true), ("h2", true), ("h3", true), ("h4", true), ("h5", true), ("h6", true):
                flush()
                headingLevel = nil
            case ("ul", false), ("ol", false):
                flush()
                let start = attributes["start"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1
                lists.append(ListContext(ordered: name == "ol", nextNumber: start))
            case ("ul", true), ("ol", true):
                flush()
                if !lists.isEmpty { lists.removeLast() }
            case ("li", false):
                flush()
                if let index = lists.indices.last {
                    let value = attributes["value"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    let number = value ?? lists[index].nextNumber
                    lists[index].item = ListItem(number: number)
                    lists[index].nextNumber = number < Int.max ? number + 1 : Int.max
                } else {
                    looseItem = ListItem(number: 1)
                }
            case ("li", true):
                flush()
                if lists.isEmpty { looseItem = nil } else { lists[lists.count - 1].item = nil }
            case ("blockquote", false):
                flush()
                quoteDepth += 1
            case ("blockquote", true):
                flush()
                quoteDepth = max(0, quoteDepth - 1)
            case ("pre", false):
                flush()
                preText = ""
            case ("pre", true):
                finishPre()
            case ("hr", _):
                flush()
                if cell == nil { blocks.append(.rule) }
            case ("img", false):
                let alt = attributes["alt"].map(Entities.decode).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let source = attributes["src"].flatMap(Self.safeLink), !source.lowercased().hasPrefix("mailto:") {
                    flush()
                    if cell != nil {
                        if !cell!.runs.isEmpty { cell!.runs.append(RichRun(text: "\n")) }
                        cell!.runs.append(RichRun(text: alt ?? "", imageSource: source))
                    } else {
                        blocks.append(.image(source: source, alt: alt))
                    }
                } else if let alt, !alt.isEmpty {
                    // Unsupported sources, such as inline data, keep their descriptions.
                    append(alt)
                }
            case ("video", false), ("audio", false):
                let source = attributes["src"].flatMap(Self.safeLink)
                media = (name == "video" ? .video : .audio, source.map { [$0] } ?? [])
                if raw.hasSuffix("/") { finishMedia() }
            case ("iframe", false), ("embed", false), ("object", false):
                appendMedia(.embed(source: (attributes["src"] ?? attributes["data"]).flatMap(Self.safeLink) ?? ""))
            default:
                break
            }
        }

        mutating func finishPre() {
            guard let text = preText else { return }
            preText = nil
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let code = text.trimmingCharacters(in: .newlines)
            if cell != nil { runs.append(RichRun(text: code, code: true)) } else { blocks.append(.code(code)) }
        }

        mutating func finishMedia() {
            guard let media else { return }
            self.media = nil
            appendMedia(.media(sources: media.sources, kind: media.kind))
        }

        /// A cell holds only runs, so media inside one follows its table.
        mutating func appendMedia(_ block: RichBlock) {
            if cell != nil {
                tableMedia.append(block)
            } else {
                flush()
                blocks.append(block)
            }
        }

        /// The inline styling a tag stands for, or nil when the tag is not an inline style tag.
        /// The `style` attribute counts only for weight, slant and decoration.
        static func inlineFrame(_ name: String, attributes: Attributes, inPre: Bool) -> InlineFrame? {
            var frame = InlineFrame(tag: name)
            switch name {
            case "b", "strong": frame.bold = true
            case "i", "em", "cite", "dfn", "var": frame.italic = true
            case "u", "ins": frame.underline = true
            case "s", "strike", "del": frame.strikethrough = true
            case "code", "kbd", "samp", "tt": frame.code = inPre ? nil : true
            case "span", "font", "mark", "small", "big", "sup", "sub", "abbr", "q", "label", "time": break
            default: return nil
            }
            if let style = attributes["style"] { apply(style: style, to: &frame) }
            return frame
        }

        static func apply(style: String, to frame: inout InlineFrame) {
            for declaration in style.lowercased().split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                let value = parts[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
                switch parts[0] {
                case "font-weight":
                    if value == "bold" || value == "bolder" { frame.bold = true }
                    else if value == "normal" || value == "lighter" { frame.bold = false }
                    else if let weight = Int(value) { frame.bold = weight >= 600 }
                case "font-style":
                    if value.hasPrefix("italic") || value.hasPrefix("oblique") { frame.italic = true }
                    else if value == "normal" { frame.italic = false }
                case "text-decoration", "text-decoration-line":
                    if value.contains("underline") { frame.underline = true }
                    if value.contains("line-through") { frame.strikethrough = true }
                    if value == "none" {
                        frame.underline = false
                        frame.strikethrough = false
                    }
                default:
                    // Colours, fonts and sizes are the author's; the app's theme decides those.
                    break
                }
            }
        }

        mutating func closeCell() {
            guard cell != nil else { return }
            flush()
            tableRow = (tableRow ?? []) + [cell!]
            cell = nil
        }

        mutating func closeRow() {
            closeCell()
            if let row = tableRow, !row.isEmpty { tableRows.append(row) }
            tableRow = nil
        }

        mutating func closeTable() {
            closeRow()
            flush()
            defer {
                blocks += tableMedia
                tableMedia = []
            }
            let rows = tableRows.filter { $0.contains { !$0.runs.isEmpty } }
            tableRows = []
            guard !rows.isEmpty else { return }
            if rows.count == 1, rows[0].count == 1 {
                // A one-cell table is layout, not data: its text reads as a paragraph.
                blocks.append(.paragraph(rows[0][0].runs))
            } else {
                blocks.append(.table(rows: rows))
            }
        }

        mutating func flush() {
            var trimmed = runs
            while let first = trimmed.first, first.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                trimmed.removeFirst()
            }
            while let last = trimmed.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                trimmed.removeLast()
            }
            runs = []
            guard !trimmed.isEmpty else { return }
            trimmed[0].text = String(trimmed[0].text.drop { $0 == " " || $0 == "\n" })
            trimmed[trimmed.count - 1].text = String(trimmed[trimmed.count - 1].text.reversed().drop { $0 == " " || $0 == "\n" }.reversed())

            if cell != nil {
                // Paragraphs inside a cell become lines of that cell.
                if !cell!.runs.isEmpty { cell!.runs.append(RichRun(text: "\n")) }
                cell!.runs += trimmed
            } else if let headingLevel {
                blocks.append(.heading(level: headingLevel, runs: trimmed))
            } else if var item = lists.isEmpty ? looseItem : lists.last?.item {
                if let block = item.block, block == blocks.count - 1,
                   case .listItem(let ordered, let number, let depth, let runs) = blocks[block] {
                    // Later paragraphs of an item become lines of that item.
                    blocks[block] = .listItem(ordered: ordered, number: number, depth: depth, runs: runs + [RichRun(text: "\n")] + trimmed)
                } else {
                    blocks.append(.listItem(ordered: lists.last?.ordered ?? false, number: item.block == nil ? item.number : nil,
                                            depth: max(0, lists.count - 1), runs: trimmed))
                    item.block = blocks.count - 1
                    if lists.isEmpty { looseItem = item } else { lists[lists.count - 1].item = item }
                }
            } else if quoteDepth > 0 {
                blocks.append(.quote(trimmed))
            } else {
                blocks.append(.paragraph(trimmed))
            }
        }

        /// Only web and mail links survive. `javascript:`, data URLs and in-page anchors are dropped.
        static func safeLink(_ value: String) -> String? {
            let link = Entities.decode(value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !link.isEmpty, !link.hasPrefix("#") else { return nil }
            let lower = link.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("/") {
                return link
            }
            if lower.contains(":") { return nil }
            return link
        }
    }

    private struct Attributes {
        private var values: [String: String] = [:]

        init(_ tag: String) {
            guard tag.contains("=") else { return }
            let pattern = #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+))"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            let range = NSRange(tag.startIndex..., in: tag)
            for match in regex.matches(in: tag, range: range) {
                guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
                let value = [3, 4, 5].lazy.compactMap { Range(match.range(at: $0), in: tag) }.first.map { String(tag[$0]) } ?? ""
                values[tag[nameRange].lowercased()] = value
            }
        }

        subscript(name: String) -> String? { values[name] }
    }

    enum Entities {
        static let named: [String: String] = {
            var table: [String: String] = [
                "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "quest": "?",
                "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "rsquo": "\u{2019}", "lsquo": "\u{2018}",
                "rdquo": "\u{201D}", "ldquo": "\u{201C}", "sbquo": "\u{201A}", "bdquo": "\u{201E}", "bull": "\u{2022}",
                "euro": "\u{20AC}", "trade": "\u{2122}", "larr": "\u{2190}", "rarr": "\u{2192}", "uarr": "\u{2191}",
                "darr": "\u{2193}", "le": "\u{2264}", "ge": "\u{2265}", "ne": "\u{2260}", "minus": "\u{2212}",
                "thinsp": "\u{2009}", "ensp": "\u{2002}", "emsp": "\u{2003}", "zwnj": "", "zwj": "",
                "OElig": "\u{0152}", "oelig": "\u{0153}", "Scaron": "\u{0160}", "scaron": "\u{0161}",
            ]
            // Latin-1, in code point order from U+00A0.
            let latin1 = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 \
            acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde \
            Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc \
            Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring \
            aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml \
            divide oslash ugrave uacute ucirc uuml yacute thorn yuml
            """
            for (offset, name) in latin1.split(separator: " ").enumerated() {
                table[String(name)] = String(Character(Unicode.Scalar(UInt8(0xA0 + offset))))
            }
            table["shy"] = ""
            // Greek in code point order. U+03A2 is unassigned.
            let greek = """
            Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho - Sigma Tau Upsilon \
            Phi Chi Psi Omega
            """
            for (offset, name) in greek.split(separator: " ").enumerated() where name != "-" {
                table[String(name)] = String(Character(Unicode.Scalar(UInt32(0x391 + offset))!))
                table[name.lowercased()] = String(Character(Unicode.Scalar(UInt32(0x3B1 + offset))!))
            }
            let symbols = """
            sigmaf ς thetasym ϑ upsih ϒ piv ϖ fnof ƒ circ ˆ tilde ˜ Yuml Ÿ dagger † Dagger ‡ permil ‰ prime ′ Prime ″ \
            lsaquo ‹ rsaquo › oline ‾ frasl ⁄ image ℑ weierp ℘ real ℜ alefsym ℵ harr ↔ crarr ↵ lArr ⇐ uArr ⇑ rArr ⇒ \
            dArr ⇓ hArr ⇔ forall ∀ part ∂ exist ∃ empty ∅ nabla ∇ isin ∈ notin ∉ ni ∋ prod ∏ sum ∑ lowast ∗ radic √ \
            prop ∝ infin ∞ ang ∠ and ∧ or ∨ cap ∩ cup ∪ int ∫ there4 ∴ sim ∼ cong ≅ asymp ≈ equiv ≡ sub ⊂ sup ⊃ nsub ⊄ \
            sube ⊆ supe ⊇ oplus ⊕ otimes ⊗ perp ⊥ sdot ⋅ lceil ⌈ rceil ⌉ lfloor ⌊ rfloor ⌋ loz ◊ spades ♠ clubs ♣ \
            hearts ♥ diams ♦
            """.split(separator: " ")
            for index in stride(from: 0, to: symbols.count, by: 2) { table[String(symbols[index])] = String(symbols[index + 1]) }
            table["lang"] = "\u{2329}"
            table["rang"] = "\u{232A}"
            table["lrm"] = ""
            table["rlm"] = ""
            return table
        }()

        static func decode(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var output = ""
            var index = text.startIndex
            while index < text.endIndex {
                if text[index] == "&",
                   let end = text[index...].prefix(12).firstIndex(of: ";") {
                    let entity = text[text.index(after: index)..<end]
                    if let value = value(for: entity) {
                        output += value
                        index = text.index(after: end)
                        continue
                    }
                }
                output.append(text[index])
                index = text.index(after: index)
            }
            return output
        }

        /// As in browsers, 128 to 159 are the Windows-1252 characters, not control codes.
        private static func character(_ code: UInt32) -> String? {
            if (0x80...0x9F).contains(code), let text = String(bytes: [UInt8(code)], encoding: .windowsCP1252) { return text }
            return Unicode.Scalar(code).map { String(Character($0)) }
        }

        private static func value(for entity: Substring) -> String? {
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                return UInt32(entity.dropFirst(2), radix: 16).flatMap(character)
            }
            if entity.hasPrefix("#") {
                return UInt32(entity.dropFirst()).flatMap(character)
            }
            // Case matters for letters (Æ and æ); fall back to lowercase for "&AMP;" and friends.
            return named[String(entity)] ?? named[entity.lowercased()]
        }
    }
}

extension PlanPreview.Column {
    /// Preserve named HTML links and detect bare addresses in both formats. Plain columns
    /// are literal text, even when a teacher writes angle brackets or ampersands.
    public var readingLines: [[RichRun]] {
        guard isShown, let text else { return [] }
        var lines: [[RichRun]] = [[]]
        func append(_ run: RichRun) {
            for (index, part) in run.text.components(separatedBy: .newlines).enumerated() {
                if index > 0 { lines.append([]) }
                guard !part.isEmpty else { continue }
                if let link = run.link {
                    lines[lines.count - 1].append(RichRun(text: part, link: link))
                } else {
                    lines[lines.count - 1] += RichText.linkified(part)
                }
            }
        }
        if isPlainText == true {
            append(RichRun(text: text))
        } else {
            for block in RichText.blocks(fromHTML: text) {
                switch block {
                case .heading(_, let runs), .paragraph(let runs), .quote(let runs), .listItem(_, _, _, let runs):
                    for run in runs { append(run) }
                case .table(let rows):
                    for row in rows {
                        for cell in row {
                            for run in cell.runs { append(run) }
                            lines.append([])
                        }
                    }
                default:
                    append(RichRun(text: RichText.plainText([block])))
                }
                lines.append([])
            }
        }
        return lines.filter { !$0.isEmpty }
    }
}
