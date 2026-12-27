import Foundation
import LaerFixtures
import Testing
@testable import LaerCore

/// What search reads in saved Word and PowerPoint files, and what it refuses.
struct OfficeSearchTextTests {
    private func extract(_ data: Data, as format: String) throws -> DocumentSearchText.Result {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(format)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DocumentSearchText.extract(from: url)
    }

    @Test func aWordFileGivesItsTextAndNotesOnce() throws {
        let body = """
            <w:p><w:r><w:t>Tide</w:t></w:r><w:r><w:t>pools</w:t><w:tab/><w:t>&amp; æbler</w:t></w:r></w:p>
            <w:p><w:r><w:delText>struck out</w:delText><w:instrText>PAGE</w:instrText></w:r></w:p>
            <mc:AlternateContent><mc:Choice><w:p><w:r><w:t>Boxed</w:t></w:r></w:p></mc:Choice>
            <mc:Fallback><w:p><w:r><w:t>Boxed</w:t></w:r></w:p></mc:Fallback></mc:AlternateContent>
            """
        #expect(try extract(OfficeFileFixture.docx(body: body, footnote: "See chapter two"), as: "docx") == .readable([
            DocumentSearchPage(index: nil, text: "Tidepools & æbler\n\nBoxed\nSee chapter two\n"),
        ], partial: false))
    }

    /// The reader's pages come from Quick Look, which leaves hidden slides out.
    @Test func slidesAreNumberedAsTheReaderShowsThem() throws {
        let file = OfficeFileFixture.pptx([.init("Opening"), .init("Backup", isHidden: true), .init(""), .init("Closing")])
        #expect(try extract(file, as: "pptx") == .readable([
            DocumentSearchPage(index: 0, text: "Opening\n"), DocumentSearchPage(index: 2, text: "Closing\n"),
        ], partial: false))
    }

    @Test(arguments: [
        #"<!DOCTYPE w [<!ENTITY a "lol"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>"#,
        #"<!DOCTYPE w [<!ENTITY a SYSTEM "file:///etc/hosts">]>"#,
        #"<!DOCTYPE w [<!ENTITY % a SYSTEM "http://example.itslearning.com/a.dtd"> %a;]>"#,
    ])
    func aFileThatDeclaresEntitiesIsNotRead(doctype: String) throws {
        #expect(try extract(OfficeFileFixture.docx(["Before"], doctype: doctype), as: "docx") == .unreadable)
    }

    /// 200 MB of text in some 200 KB: only the first part of it is unpacked, and less is kept.
    @Test func aPartThatUnpacksToFarMoreIsCutOff() throws {
        let start = Data("<w:document><w:body><w:p><w:r><w:t>Start".utf8)
        let bomb = OfficeFileFixture.zip([
            ("_rels/.rels", Data(OfficeFileFixture.relations([("rId1", "officeDocument", "word/document.xml")]).utf8)),
            ("word/document.xml", start + Data(repeating: UInt8(ascii: " "), count: 200 * 1024 * 1024)),
        ])
        try #require(bomb.count < 1024 * 1024)
        guard case .readable(let pages, partial: true) = try extract(bomb, as: "docx") else {
            Issue.record("the start of the file was not read as part of it")
            return
        }
        #expect(pages.count == 1 && pages[0].text.hasPrefix("Start") && pages[0].text.count <= 400_000)

        let handle = try temporaryHandle(bomb)
        var parts = try #require(try ZipParts(handle, budget: 1_000))
        let part = try #require(try parts.part("word/document.xml", limit: .max - 1))
        #expect(part.data.count <= 1_000 && part.isCut)
        #expect(try parts.part("_rels/.rels", limit: 1_000) == nil, "the budget is for the whole file")
    }

    /// Every relationship is given its parent's path, so a long one and many short ones would fill the memory.
    @Test func relationshipsAndTheirPathsAreLimited() throws {
        let folder = String(repeating: "a", count: 10_000)
        for (parent, count) in [("\(folder)/document.xml", 1_000), ("word/document.xml", 5_000)] {
            let name = parent.replacingOccurrences(of: "document.xml", with: "_rels/document.xml.rels")
            let list = OfficeFileFixture.relations((0..<count).map { ("rId\($0)", "footnotes", "n\($0)") })
            var parts = try #require(try ZipParts(temporaryHandle(OfficeFileFixture.zip([(name, Data(list.utf8))])), budget: 1 << 26))
            let found = try OfficeSearchText.relations(of: parent, in: &parts)
            #expect(!found.isEmpty && found.count <= 2_000)
            #expect(found.reduce(0) { $0 + $1.target.utf8.count } <= 1024 * 1024)
        }
    }

    /// The part starts well and breaks off, so it is only known to be damaged after all that work.
    @Test func aDamagedPartIsPaidForAndReadOnce() throws {
        var file = OfficeFileFixture.zip([("a.xml", Data((0..<100_000).flatMap { "\($0 * 7_919 % 100_003) ".utf8 }))])
        // Over the start of the packed bytes: 60,000 bytes stored as they are, then a block of the kind that is not allowed.
        let start = 30 + 5, size = 60_000
        let stored = [0, UInt8(size & 0xFF), UInt8(size >> 8), UInt8(~size & 0xFF), UInt8((~size >> 8) & 0xFF)]
        let bytes = Data(stored) + Data(repeating: UInt8(ascii: "a"), count: size) + Data(repeating: 0xFF, count: 16)
        try #require(file.count > start + bytes.count + 1_000)
        file.replaceSubrange(start..<(start + bytes.count), with: bytes)
        var parts = try #require(try ZipParts(temporaryHandle(file), budget: 1 << 26))
        #expect(try parts.part("a.xml", limit: 1 << 24) == nil)
        let left = parts.budget
        #expect(left <= (1 << 26) - size, "the failed attempt cost nothing")
        #expect(try parts.part("A.xml", limit: 1 << 24) == nil)
        #expect(parts.budget == left, "the damaged part was read again")
    }

    @Test func aNotesPartNamedManyTimesIsReadOnce() throws {
        let notes = (0..<1_500).map { ("rId\($0)", $0.isMultiple(of: 2) ? "footnotes" : "endnotes", $0.isMultiple(of: 3) ? "Notes.xml" : "gone.xml") }
        func words(_ text: String) -> Data { Data("<w:p><w:t>\(text)</w:t></w:p>".utf8) }
        let file = OfficeFileFixture.zip([
            ("_rels/.rels", Data(OfficeFileFixture.relations([("rId1", "officeDocument", "word/document.xml")]).utf8)),
            ("word/document.xml", words("Body")), ("word/notes.xml", words("Note")),
            ("word/_rels/document.xml.rels", Data(OfficeFileFixture.relations(notes).utf8)),
        ])
        #expect(try extract(file, as: "docx") == .readable([DocumentSearchPage(index: nil, text: "Body\nNote\n")], partial: true))
    }

    @Test func textInACDATASectionIsFound() throws {
        let file = OfficeFileFixture.docx(body: "<w:p><w:r><w:t>Tide <![CDATA[pools & æbler]]></w:t></w:r></w:p><![CDATA[not text]]>")
        #expect(try extract(file, as: "docx") == .readable([DocumentSearchPage(index: nil, text: "Tide pools & æbler\n")], partial: false))
    }

    /// A target may climb out of the archive or name a file on the Mac: it is looked up in the archive and nowhere else.
    @Test(arguments: ["../../../../etc/hosts", "/etc/hosts", "file:///etc/hosts"])
    func aPathOutOfTheFileFindsNothing(target: String) throws {
        let file = OfficeFileFixture.zip([("_rels/.rels", Data(OfficeFileFixture.relations([("rId1", "officeDocument", target)]).utf8))])
        #expect(try extract(file, as: "docx") == .unreadable)
    }

    @Test func damagedAndLockedFilesAreRefused() throws {
        let whole = OfficeFileFixture.docx(["Tide pools"])
        #expect(try extract(Data([0xD0, 0xCF, 0x11, 0xE0]) + Data(count: 600), as: "docx") == .encrypted)
        #expect(try extract(Data("not an archive, only some text".utf8), as: "pptx") == .unreadable)
        // Cut anywhere or with any byte changed, it may be read or not, but never past its end.
        for size in stride(from: 0, to: whole.count, by: 7) { _ = try extract(whole.prefix(size), as: "docx") }
        for index in stride(from: 0, to: whole.count, by: 3) {
            var damaged = whole
            damaged[index] = 0xFF
            _ = try extract(damaged, as: "docx")
        }
    }

    private func temporaryHandle(_ data: Data) throws -> FileHandle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).zip")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try FileHandle(forReadingFrom: url)
    }
}
