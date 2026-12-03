import Foundation
import libxml2

/// The overview is parsed locally. Only the description and media URLs reach the reader.
public enum ActivityContent {
    private static let description = """
    //*[@data-activity-description
        or contains(concat(' ', normalize-space(@class), ' '), ' itsl-rich-text ')
        or contains(concat(' ', normalize-space(@class), ' '), ' itsl-text-format ')
        or contains(concat(' ', normalize-space(@class), ' '), ' activity-description ')
        or (self::div or self::section or self::article) and
            contains(translate(@id, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'abcdefghijklmnopqrstuvwxyz'), 'description')]
    """
    private static let richMedia = "descendant::video | descendant::audio | descendant::iframe | descendant::embed | descendant::object"
    /// Shared with the signed-in viewer's isolated DOM inspection.
    public static let passwordInputXPath = "//input[translate(@type, 'PASSWORD', 'password') = 'password']"

    public static func body(in data: Data) -> String? {
        withDocument(data) { document in
            guard nodes(passwordInputXPath, in: document).isEmpty else { return nil }
            let descriptions = nodes(description, in: document)
            let candidates = descriptions.isEmpty
                ? nodes("//main | //*[@role='main']", in: document).filter {
                    !nodes(richMedia, in: document, from: $0).isEmpty
                }
                : descriptions
            let roots = Set(candidates)
            let markup = candidates.filter { node in
                var parent = node.pointee.parent
                while let ancestor = parent {
                    if roots.contains(ancestor) { return false }
                    parent = ancestor.pointee.parent
                }
                return true
            }.compactMap { innerHTML(of: $0, in: document) }.joined(separator: "\n")
            return RichText.blocks(fromHTML: markup).isEmpty ? nil : markup
        }
    }

    /// Counts fixed HTML tag and attribute types. The report never includes page text or attribute values.
    public static func diagnosticShape(in data: Data) -> String? {
        withDocument(data) { document in
            let counts = ["video", "audio", "source", "iframe", "object", "embed", "main"].map { tag in
                "\(tag): \(nodes("//" + tag, in: document).count)"
            }
            let attributes = ["video": ["src"], "audio": ["src"], "source": ["src", "type"],
                              "iframe": ["src", "srcdoc"], "object": ["data"], "embed": ["src"]]
            let media = attributes.keys.sorted().flatMap { tag in
                (attributes[tag] ?? []).map { attribute in
                    let count = nodes("//\(tag)[@\(attribute)]", in: document).count
                    return "\(tag).\(attribute): string (\(count))"
                }
            }
            return (counts + media + ["description matches: \(nodes(description, in: document).count)",
                                       "password inputs: \(nodes(passwordInputXPath, in: document).count)"]).joined(separator: "\n")
        }
    }

    private static func withDocument(_ data: Data, _ body: (htmlDocPtr) -> String?) -> String? {
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else { return nil }
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NODEFDTD.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(bytes.count), nil, "UTF-8", Int32(options))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        return body(document)
    }

    private static func nodes(_ query: String, in document: htmlDocPtr, from node: xmlNodePtr? = nil) -> [xmlNodePtr] {
        guard let context = xmlXPathNewContext(document) else { return [] }
        defer { xmlXPathFreeContext(context) }
        if let node { context.pointee.node = node }
        guard let result = query.withCString({ xmlXPathEvalExpression($0, context) }) else { return [] }
        defer { xmlXPathFreeObject(result) }
        guard let found = result.pointee.nodesetval?.pointee, let pointers = found.nodeTab else { return [] }
        return (0..<Int(found.nodeNr)).compactMap { pointers[$0] }
    }

    private static func innerHTML(of node: xmlNodePtr, in document: htmlDocPtr) -> String? {
        guard let buffer = xmlBufferCreate() else { return nil }
        defer { xmlBufferFree(buffer) }
        var child = node.pointee.children
        while let current = child {
            htmlNodeDump(buffer, document, current)
            child = current.pointee.next
        }
        return xmlBufferContent(buffer).map { String(cString: $0) }
    }
}
