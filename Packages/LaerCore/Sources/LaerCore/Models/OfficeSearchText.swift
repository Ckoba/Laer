import Foundation

/// The text of a saved Word or PowerPoint file, for search. The files come from anyone, so every part is read within
/// limits, nothing outside the file is ever opened, and a file that declares entities is not read at all: Office never
/// writes any.
enum OfficeSearchText {
    static let formats: Set<String> = ["docx", "pptx"]
    /// Slides are mostly pictures, which are never read, so the file itself may be far larger than its text.
    static let maxFileSize = 512 * 1024 * 1024
    static let maxPartSize = 16 * 1024 * 1024
    static let maxUnpackedSize = 64 * 1024 * 1024
    static let maxSlides = 400
    /// Far more than the slides that are read. Each may be given a path as long as its parent's, so those count together.
    static let maxRelations = 2_000
    static let maxPathBytes = 1024 * 1024
    private static let maxSlideText = 24_000

    static func extract(from url: URL, format: String, maxText: Int) throws -> DocumentSearchText.Result {
        guard let file = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? file.close() }
        // Word and PowerPoint keep a file with a password in their older container.
        if let start = try? file.read(upToCount: 4), start == Data([0xD0, 0xCF, 0x11, 0xE0]) { return .encrypted }
        guard var parts = try ZipParts(file, budget: maxUnpackedSize) else { return .unreadable }
        do {
            guard let main = try relations(of: "", in: &parts).first(where: { $0.kind == "officeDocument" })?.target
            else { return .unreadable }
            return format == "docx" ? try document(main, in: &parts, maxText: maxText) : try slides(main, in: &parts, maxText: maxText)
        } catch is EntityDeclared {
            return .unreadable
        }
    }

    private static func document(_ main: String, in parts: inout ZipParts, maxText: Int) throws -> DocumentSearchText.Result {
        guard let body = try text(of: main, in: &parts, limit: maxText) else { return .unreadable }
        var text = body.text
        var partial = body.isPartial
        // Kept as it goes: counting a long text takes a walk through all of it.
        var remaining = maxText - text.count
        var visited: Set<String> = []
        for notes in try relations(of: main, in: &parts)
        where ["footnotes", "endnotes"].contains(notes.kind) && visited.insert(notes.target.lowercased()).inserted {
            try Task.checkCancellation()
            guard remaining > 0 else { partial = true; break }
            guard let more = try self.text(of: notes.target, in: &parts, limit: remaining) else { partial = true; continue }
            text += more.text
            remaining -= more.text.count
            partial = partial || more.isPartial
        }
        guard !isBlank(text) else { return .noText }
        // Where Word breaks its pages is not in the file.
        return .readable([DocumentSearchPage(index: nil, text: text)], partial: partial)
    }

    /// One page per slide the reader shows: Quick Look leaves hidden slides out, so they take no number here either.
    private static func slides(_ main: String, in parts: inout ZipParts, maxText: Int) throws -> DocumentSearchText.Result {
        guard let presentation = try parts.part(main, limit: maxPartSize) else { return .unreadable }
        let order = SlideOrder()
        try parse(presentation.data, with: order)
        let targets = Dictionary(try relations(of: main, in: &parts).filter { $0.kind == "slide" }.map { ($0.id, $0.target) },
                                 uniquingKeysWith: { first, _ in first })
        var pages: [DocumentSearchPage] = []
        var remaining = maxText
        var shown = 0
        var partial = presentation.isCut || order.ids.count > maxSlides
        for id in order.ids.prefix(maxSlides) {
            try Task.checkCancellation()
            guard remaining > 0 else { partial = true; break }
            guard let target = targets[id], let slide = try text(of: target, in: &parts, limit: min(remaining, maxSlideText)) else {
                partial = true
                shown += 1
                continue
            }
            if slide.isHidden { continue }
            partial = partial || slide.isPartial
            if !isBlank(slide.text) {
                pages.append(DocumentSearchPage(index: shown, text: slide.text))
                remaining -= slide.text.count
            }
            shown += 1
        }
        return pages.isEmpty ? .noText : .readable(pages, partial: partial)
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    // MARK: Parts

    struct Relation {
        var id: String
        /// The last step of its type, which is the same in both forms of the format.
        var kind: String
        var target: String
    }

    /// The parts that `part` points to, by full name. The empty name is the file itself.
    static func relations(of part: String, in parts: inout ZipParts) throws -> [Relation] {
        let folder = part.split(separator: "/").dropLast().map(String.init)
        let name = (folder + ["_rels", (part.split(separator: "/").last ?? "") + ".rels"]).joined(separator: "/")
        guard let list = try parts.part(name, limit: maxPartSize) else { return [] }
        let reader = RelationReader()
        try parse(list.data, with: reader)
        let folderBytes = folder.reduce(0) { $0 + $1.utf8.count + 1 }
        var pathBytes = 0
        // Counted before a path is put together, so the ones past the limit are never made.
        return reader.found.prefix {
            pathBytes += folderBytes + $0.target.utf8.count
            return pathBytes <= maxPathBytes
        }.map { relation in
            var path = relation.target.hasPrefix("/") ? [] : folder
            for step in relation.target.split(separator: "/") where step != "." {
                if step == ".." { _ = path.popLast() } else { path.append(String(step)) }
            }
            return Relation(id: relation.id, kind: relation.kind, target: path.joined(separator: "/"))
        }
    }

    private static func text(
        of name: String, in parts: inout ZipParts, limit: Int
    ) throws -> (text: String, isPartial: Bool, isHidden: Bool)? {
        guard let part = try parts.part(name, limit: maxPartSize) else { return nil }
        let reader = TextReader(limit: limit)
        let whole = try parse(part.data, with: reader)
        let text = String(reader.text.prefix(limit))
        return (text, part.isCut || !whole || text.count < reader.text.count, reader.isHidden)
    }

    // MARK: XML

    private struct EntityDeclared: Error {}

    /// Where a file would declare entities, in the encodings Office may use. XMLParser does not say when one names a
    /// file outside, though it opens none; `PartReader` refuses those it does tell of, in any encoding.
    private static let doctype = [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian].compactMap { "<!DOCTYPE".data(using: $0) }

    /// Returns whether the whole part was read. What was read before a fault or a limit counts.
    @discardableResult
    private static func parse(_ data: Data, with reader: PartReader) throws -> Bool {
        if doctype.contains(where: { data.range(of: $0) != nil }) { throw EntityDeclared() }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let whole = parser.parse()
        try Task.checkCancellation()
        if reader.declaresEntity { throw EntityDeclared() }
        return whole
    }

    private class PartReader: NSObject, XMLParserDelegate {
        private(set) var declaresEntity = false
        private var elements = 0

        func open(_ element: String, _ attributes: [String: String], _ parser: XMLParser) {}

        /// The name without its prefix, which each file may choose for itself.
        final func local(_ name: String) -> String { name.lastIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name }

        final func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                          attributes: [String: String]) {
            elements += 1
            if elements.isMultiple(of: 1_000), Task.isCancelled { return parser.abortParsing() }
            open(local(name), attributes, parser)
        }

        final func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { refuse(parser) }
        final func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            refuse(parser)
        }

        private func refuse(_ parser: XMLParser) {
            declaresEntity = true
            parser.abortParsing()
        }
    }

    private final class RelationReader: PartReader {
        /// The ones that lead to text. A long document's pictures take no room from them.
        private static let kinds: Set<String> = ["officeDocument", "slide", "footnotes", "endnotes"]
        private(set) var found: [Relation] = []

        override func open(_ element: String, _ attributes: [String: String], _ parser: XMLParser) {
            guard element == "Relationship", attributes["TargetMode"] != "External", let id = attributes["Id"],
                  let kind = attributes["Type"]?.split(separator: "/").last.map(String.init), Self.kinds.contains(kind),
                  let target = attributes["Target"] else { return }
            guard found.count < maxRelations else { return parser.abortParsing() }
            found.append(Relation(id: id, kind: kind, target: target))
        }
    }

    private final class SlideOrder: PartReader {
        private(set) var ids: [String] = []

        override func open(_ element: String, _ attributes: [String: String], _ parser: XMLParser) {
            // Its own number is a plain `id`; the part it is in has a prefix.
            guard element == "sldId", let id = attributes.first(where: { $0.key.hasSuffix(":id") })?.value else { return }
            ids.append(id)
        }
    }

    private final class TextReader: PartReader {
        private(set) var text = ""
        private(set) var isHidden = false
        private let limit: Int
        private var length = 0
        private var isText = false
        /// How deep inside an older copy of something already read. Word writes both.
        private var fallback = 0

        init(limit: Int) { self.limit = limit }

        override func open(_ element: String, _ attributes: [String: String], _ parser: XMLParser) {
            switch element {
            case "sld": isHidden = ["0", "false"].contains(attributes["show"])
            case "Fallback": fallback += 1
            case "t": isText = true
            case "tab", "br", "cr": add(" ", parser)
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch local(name) {
            case "Fallback": fallback -= 1
            case "t": isText = false
            case "p": add("\n", parser)
            default: break
            }
        }

        /// Also told of the text in CDATA sections, as long as nothing here asks for those apart.
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if isText { add(string, parser) }
        }

        private func add(_ string: String, _ parser: XMLParser) {
            guard fallback == 0 else { return }
            text += string
            length += string.utf8.count
            // Up to four bytes a character, so this never stops short of the limit.
            if length > limit * 4 { parser.abortParsing() }
        }
    }
}
