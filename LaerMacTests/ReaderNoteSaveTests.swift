import AppKit
import PDFKit
import Testing
@testable import Laer

/// A PDF note with text is saved when its popover closes (outside click, tab switch, Esc).
/// Only Cancel throws it away.
@MainActor
struct ReaderNoteSaveTests {
    @MainActor private struct Rig {
        let controller: PDFController
        let window: NSWindow
        let page: PDFPage
        let store: ReaderMarkupStore
        let root: URL
        var markup: ReaderPDFMarkup { controller.markup }
        func savedMarks() throws -> [ReaderMark] { try ReaderMarkup(store: store).marks }
    }

    private func makeRig() async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let url = root.appending(component: "notes.pdf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try readerFindFixture(pages: 2).write(to: url)
        let controller = PDFController(fileId: "note-save-\(UUID())")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 760), styleMask: .borderless,
                              backing: .buffered, defer: true)
        controller.view.frame = CGRect(x: 0, y: 0, width: 680, height: 760)
        window.contentView = controller.view
        await controller.load(url)
        controller.go(toPage: 0)
        let store = ReaderMarkupStore(accountDirectory: root.appending(component: "account"), fileID: "notes")
        controller.view.readerMarkup = controller.markup
        controller.markup.attach(source: url, store: store)
        let page = try #require(controller.view.document?.page(at: 0))
        return Rig(controller: controller, window: window, page: page, store: store, root: root)
    }

    private func finish(_ rig: Rig) {
        rig.markup.close()
        rig.window.contentView = nil
        try? FileManager.default.removeItem(at: rig.root)
    }

    @Test func closingTheNoteKeepsItsText() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        let draft = try #require(rig.markup.noteDraft)
        draft.text = "Check the sample size."
        rig.markup.close()

        let marks = try rig.savedMarks()
        #expect(marks.count == 1)
        if case let .note(_, text)? = marks.first?.content { #expect(text == "Check the sample size.") }
        #expect(rig.markup.noteDraft == nil)
    }

    @Test func cancelAndEmptyTextSaveNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }

        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "   "
        rig.markup.close()
        #expect(try rig.savedMarks().isEmpty)

        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "Thrown away."
        rig.markup.cancelNote()
        rig.markup.close()
        #expect(try rig.savedMarks().isEmpty)
    }

    @Test func switchingToAnotherToolKeepsTheText() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "Ask about the method."
        rig.markup.select(.erase)
        #expect(try rig.savedMarks().count == 1)
    }
}
