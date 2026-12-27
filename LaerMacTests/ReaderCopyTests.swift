import AppKit
import PDFKit
import Testing
@testable import Laer

/// Copying from a PDF, and what Laer says when the PDF's author turned copying off.
@MainActor
struct ReaderCopyTests {
    private static let frame = CGRect(x: 0, y: 0, width: 600, height: 700)

    private func reader(copying: Bool) throws -> LaerPDFView {
        let url = try writeFindFixturePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        if !copying {
            let plain = try #require(PDFDocument(data: Data(contentsOf: url)))
            #expect(plain.write(to: url, withOptions: [
                .ownerPasswordOption: "owner", .userPasswordOption: "", .accessPermissionsOption: 0
            ]))
        }
        let view = LaerPDFView(frame: Self.frame)
        view.document = LaerPDFDocument(data: try Data(contentsOf: url))
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// The menu for a right-click on the page's fourth letter.
    private func menu(of view: LaerPDFView) throws -> NSMenu {
        let page = try #require(view.document?.page(at: 0))
        let letter = page.characterBounds(at: 3)
        let place = view.convert(view.convert(CGPoint(x: letter.midX, y: letter.midY), from: page), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        let menu = try #require(view.menu(for: event))
        menu.update()
        return menu
    }

    private func inWindow(_ view: LaerPDFView, _ body: () throws -> Void) rethrows {
        let window = NSWindow(contentRect: Self.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        defer { window.contentView = nil }
        try body()
    }

    @Test func copyComesFirstAndPageLayoutMovesToASubmenu() throws {
        let view = try reader(copying: true)
        try inWindow(view) {
            let page = try #require(view.document?.page(at: 0))
            let phrase = try #require(page.selection(for: NSRange(location: 0, length: 12)))
            view.setCurrentSelection(phrase, animate: false)
            let menu = try menu(of: view)
            #expect(menu.items.first?.title == "Copy")
            #expect(menu.items.first?.isEnabled == true)
            #expect(menu.items.filter { $0.title == "Copy" }.count == 1)
            // A right-click inside the selection keeps all of it.
            #expect(view.currentSelection?.string == phrase.string)
            let layout = try #require(menu.items.first { $0.submenu != nil && $0.title == "Page View" }?.submenu)
            #expect(layout.items.contains { $0.action == #selector(PDFView.zoomIn(_:)) })
            #expect(!menu.items.contains { $0.action == #selector(PDFView.zoomIn(_:)) })
        }
    }

    @Test func aPDFThatForbidsCopyingSaysSo() throws {
        let view = try reader(copying: false)
        try inWindow(view) {
            var explained = 0
            view.explainRefusedCopy = { explained += 1 }
            let first = try #require(try menu(of: view).items.first)
            #expect(first.title == "This PDF Doesn’t Allow Copying")
            #expect(!first.isEnabled)
            // ⌘C arrives through a menu item, which AppKit first asks the view to allow.
            let edit = NSMenu()
            let copy = edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            copy.target = view
            let commandC = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8
            ))
            #expect(edit.performKeyEquivalent(with: commandC))
            #expect(explained == 1)
        }
    }
}
