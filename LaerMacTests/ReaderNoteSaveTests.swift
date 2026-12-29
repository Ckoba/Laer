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
        controller.view.frame = CGRect(x: 0, y: 0, width: 680, height: 760)
        let window = unshownWindow(controller.view, 680, 760, .borderless, deferred: true)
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
        guard case let .note(_, text)? = marks.first?.content else {
            Issue.record("Expected a saved note")
            return
        }
        #expect(text == "Check the sample size.")
        #expect(rig.markup.noteDraft == nil)
    }

    @Test func aClickOutsideTheNoteSavesItAndOpensNoOther() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let view = rig.controller.view
        view.layoutDocumentView()
        rig.markup.select(.note)

        #expect(rig.markup.handleClick(at: view.convert(CGPoint(x: 100, y: 300), from: rig.page)))
        let draft = try #require(rig.markup.noteDraft)
        draft.text = "Check the sample size."
        #expect(rig.markup.handleClick(at: view.convert(CGPoint(x: 250, y: 400), from: rig.page)))

        #expect(try rig.savedMarks().count == 1)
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

    /// A file where the folder for marks belongs, so nothing can be saved.
    private func breakSaving(_ rig: Rig) throws -> URL {
        let folder = rig.root.appending(components: "account", "ReaderMarkup")
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: folder)
        return folder
    }

    @Test func aFailedSaveKeepsTheTextInItsEditor() async throws {
        let rig = try await makeRig()
        defer { finish(rig); rig.window.close() }
        let blocker = try breakSaving(rig)
        let box = try await openEditor(rig)
        box.insertText("Worth keeping", replacementRange: NSRange(location: NSNotFound, length: 0))
        await waitUntil { rig.markup.noteDraft?.text == "Worth keeping" }

        #expect(!rig.markup.saveNote())
        rig.markup.select(.erase)
        rig.markup.close()
        #expect(rig.markup.noteDraft?.text == "Worth keeping")
        #expect(rig.markup.noteDraft?.saveFailed == true)
        #expect(box.window?.isVisible == true, "the editor closed on text that was not saved")
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 200, y: 300))
        #expect(rig.markup.noteDraft?.text == "Worth keeping", "another note took the unsaved one's place")

        try FileManager.default.removeItem(at: blocker)
        #expect(rig.markup.saveNote())
        #expect(rig.markup.noteDraft == nil)
        #expect(try rig.savedMarks().count == 1)
    }

    @Test func aNoteUndoneWhileItIsEditedIsSavedAgain() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "First words"
        #expect(rig.markup.saveNote())
        let mark = try #require(try rig.savedMarks().first)
        rig.markup.showNote(mark: mark, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "Worth keeping"
        rig.markup.undo()
        try #require(try rig.savedMarks().isEmpty)
        #expect(rig.markup.saveNote())
        guard case let .note(_, text)? = try rig.savedMarks().first?.content else {
            Issue.record("the edited note is gone")
            return
        }
        #expect(text == "Worth keeping")
    }

    @Test func closingTheFileOffersAnUnsavedNotesText() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try breakSaving(rig)
        var offered: [String] = []
        rig.markup.offerUnsavedNote = { text, _ in offered.append(text) }
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        rig.markup.noteDraft?.text = "Worth keeping"
        rig.controller.tearDown()
        #expect(offered == ["Worth keeping"])
        #expect(rig.markup.noteDraft == nil && !rig.markup.isOpen)
    }

    /// Typing in the note box once left steps in the reader window's undo list. They outlived the box's text view, and
    /// ⌘Z after closing and reopening the file crashed on them.
    @Test func typingInTheNoteBoxLeavesNothingToUndoInTheWindow() async throws {
        let rig = try await makeRig()
        defer { finish(rig); rig.window.close() }
        showWindow(rig)
        let undo = try #require(rig.window.undoManager)
        let other = UndoTarget()
        undo.registerUndo(withTarget: other) { $0.undone += 1 }
        try await Task.sleep(for: .milliseconds(20))

        let box = try await openEditor(rig)
        box.insertText("A note", replacementRange: NSRange(location: NSNotFound, length: 0))
        box.breakUndoCoalescing()
        await waitUntil { rig.markup.noteDraft?.text == "A note" }
        #expect(box.undoManager !== undo, "the note box types into the window's undo list")
        #expect(box.undoManager?.canUndo == true, "typing in the note box can no longer be undone there")
        // ⌘Z in the box undoes the typing in it, not the student's step before it.
        box.window?.tryToPerform(#selector(LaerPDFView.undo(_:)), with: nil)
        #expect(box.string.isEmpty && other.undone == 0)
        box.insertText("A note", replacementRange: NSRange(location: NSNotFound, length: 0))
        await waitUntil { rig.markup.noteDraft?.text == "A note" }
        rig.markup.close()
        #expect(try rig.savedMarks().count == 1)

        undo.undo()
        #expect(other.undone == 1, "the student's own last step is still the next one to undo")
        #expect(!undo.canUndo)
    }

    /// A popover only appears beside a window that is on screen, and only a titled one lends it its undo list.
    private func showWindow(_ rig: Rig) {
        rig.window.styleMask = [.titled, .closable]
        rig.window.isReleasedWhenClosed = false
        rig.window.alphaValue = 0.02
        rig.window.ignoresMouseEvents = true
        rig.window.orderBack(nil)
    }

    private func openEditor(_ rig: Rig) async throws -> NSTextView {
        showWindow(rig)
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        rig.markup.showNote(mark: nil, on: rig.page, at: CGPoint(x: 100, y: 300))
        var editor: NSTextView?
        await waitUntil {
            editor = NSApp.windows.lazy.filter { !known.contains(ObjectIdentifier($0)) }
                .compactMap { $0.contentView?.views(NSTextView.self).first }.first
            return editor != nil
        }
        let box = try #require(editor)
        box.window?.makeFirstResponder(box)
        return box
    }

    private final class UndoTarget { var undone = 0 }

}
