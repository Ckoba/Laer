import Foundation

/// Small Word and PowerPoint files, and the ZIP files they are, written by hand.
public enum OfficeFileFixture {
    public struct Slide: Sendable {
        var text: String
        var isHidden: Bool

        public init(_ text: String, isHidden: Bool = false) {
            self.text = text
            self.isHidden = isHidden
        }
    }

    public static func docx(_ paragraphs: [String], footnote: String? = nil, doctype: String = "") -> Data {
        let body = paragraphs.map { "<w:p><w:r><w:t>\($0)</w:t></w:r></w:p>" }.joined()
        return docx(body: body, footnote: footnote, doctype: doctype)
    }

    public static func docx(body: String, footnote: String? = nil, doctype: String = "") -> Data {
        let names = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006""#
        var parts = [
            ("_rels/.rels", relations([("rId1", "officeDocument", "word/document.xml")])),
            ("word/document.xml", "\(doctype)<w:document \(names)><w:body>\(body)</w:body></w:document>"),
        ]
        if let footnote {
            parts.append(("word/_rels/document.xml.rels", relations([("rId1", "footnotes", "footnotes.xml")])))
            parts.append(("word/footnotes.xml", "<w:footnotes \(names)><w:footnote><w:p><w:r><w:t>\(footnote)</w:t></w:r></w:p></w:footnote></w:footnotes>"))
        }
        return zip(parts.map { ($0.0, Data($0.1.utf8)) })
    }

    /// The slides in the order given, in files numbered the other way round, as after they were moved.
    public static func pptx(_ slides: [Slide]) -> Data {
        let names = #"xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#
        func file(_ index: Int) -> String { "slide\(slides.count - index).xml" }
        let order = slides.indices.map { #"<p:sldId id="\#(256 + $0)" r:id="rId\#($0 + 1)"/>"# }.joined()
        let parts = [
            ("_rels/.rels", relations([("rId1", "officeDocument", "/ppt/presentation.xml")])),
            ("ppt/presentation.xml", "<p:presentation \(names)><p:sldIdLst>\(order)</p:sldIdLst></p:presentation>"),
            ("ppt/_rels/presentation.xml.rels", relations(slides.indices.map { ("rId\($0 + 1)", "slide", "slides/\(file($0))") })),
        ] + slides.enumerated().map { index, slide in
            ("ppt/slides/\(file(index))", """
                <p:sld \(names)\(slide.isHidden ? #" show="0""# : "")><p:cSld><p:spTree><p:sp><p:txBody>\
                <a:p><a:r><a:t>\(slide.text)</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>
                """)
        }
        return zip(parts.map { ($0.0, Data($0.1.utf8)) })
    }

    public static func relations(_ list: [(id: String, kind: String, target: String)]) -> String {
        let items = list.map {
            #"<Relationship Id="\#($0.id)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/\#($0.kind)" Target="\#($0.target)"/>"#
        }
        return #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\#(items.joined())</Relationships>"#
    }

    /// Checksums are left empty.
    public static func zip(_ parts: [(name: String, data: Data)]) -> Data {
        func number(_ value: Int, _ width: Int) -> Data { Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var file = Data(), directory = Data()
        for part in parts {
            let name = Data(part.name.utf8)
            // Foundation's zlib is the bare deflate stream that ZIP holds.
            let packed = (try? (part.data as NSData).compressed(using: .zlib) as Data) ?? Data()
            let about = number(20, 2) + number(0, 2) + number(8, 2) + number(0, 4) + number(0, 4)
                + number(packed.count, 4) + number(part.data.count, 4) + number(name.count, 2) + number(0, 2)
            directory += number(0x0201_4b50, 4) + number(20, 2) + about + number(0, 6) + number(0, 4) + number(file.count, 4) + name
            file += number(0x0403_4b50, 4) + about + name + packed
        }
        let end = number(0x0605_4b50, 4) + number(0, 4) + number(parts.count, 2) + number(parts.count, 2)
            + number(directory.count, 4) + number(file.count, 4) + number(0, 2)
        return file + directory + end
    }
}
