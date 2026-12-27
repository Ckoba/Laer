import Foundation
import Testing

/// The Quick Look helper's own copy of the document it converts.
struct PreviewStagingTests {
    /// A scratch folder with a document and an empty output folder, as the app makes it.
    private struct Scratch {
        let folder: URL
        let document: URL
        let output: URL
        let elsewhere: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let real = realpath(root.path, nil).map { path in
                defer { free(path) }
                return String(cString: path)
            } ?? root.path
            folder = URL(fileURLWithPath: real).appendingPathComponent("LaerStagingSpec-\(UUID().uuidString)", isDirectory: true)
            document = folder.appendingPathComponent("Document.docx")
            output = folder.appendingPathComponent("Complete", isDirectory: true)
            elsewhere = folder.appendingPathComponent("Elsewhere", isDirectory: true)
            for directory in [folder, output, elsewhere] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            try Data("original".utf8).write(to: document)
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    @Test func convertsTheCheckedDocumentAndHandsTheResultBack() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        var staging = PreviewStaging(source: scratch.document.path, output: scratch.output.path)
        let source = try #require(staging?.source)
        let output = try #require(staging?.output)
        // Swapped after the checks, while Quick Look would be running.
        try FileManager.default.removeItem(at: scratch.document)
        try Data("swapped".utf8).write(to: scratch.document)
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "original")

        try Data("page".utf8).write(to: URL(fileURLWithPath: output).appendingPathComponent("Preview.html"))
        #expect(staging?.deliver() == true)
        #expect(try String(contentsOf: scratch.output.appendingPathComponent("Preview.html"), encoding: .utf8) == "page")
        staging = nil
        #expect(!FileManager.default.fileExists(atPath: source))
    }

    @Test func refusesALinkInPlaceOfTheDocument() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let secret = scratch.elsewhere.appendingPathComponent("Secret.docx")
        try Data("secret".utf8).write(to: secret)
        try FileManager.default.removeItem(at: scratch.document)
        try FileManager.default.createSymbolicLink(at: scratch.document, withDestinationURL: secret)
        #expect(PreviewStaging(source: scratch.document.path, output: scratch.output.path) == nil)
    }

    @Test func writesNothingThroughALinkInPlaceOfTheOutput() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let staging = try #require(PreviewStaging(source: scratch.document.path, output: scratch.output.path))
        try Data("page".utf8).write(to: URL(fileURLWithPath: staging.output).appendingPathComponent("Preview.html"))
        try FileManager.default.removeItem(at: scratch.output)
        try FileManager.default.createSymbolicLink(at: scratch.output, withDestinationURL: scratch.elsewhere)
        #expect(!staging.deliver())
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.elsewhere.path).isEmpty)
    }
}
