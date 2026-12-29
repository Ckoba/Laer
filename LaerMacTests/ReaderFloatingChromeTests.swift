import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// The redesigned reader's actions float over the document. The document fills the reader to its top
/// edge and keeps the floating row's height clear above the first page at rest.
@MainActor
struct ReaderFloatingChromeTests {
    private let size = CGSize(width: 680, height: 760)

    @Test func pdfViewScrollsUnderTheTopAndKeepsTheFirstPageClearAtRest() async throws {
        let url = try writeFindFixturePDF(pages: 5)
        defer { try? FileManager.default.removeItem(at: url) }

        let inset = ReaderChrome.chromeHeight + Space.s12
        let controller = PDFController(fileId: "floating-\(UUID())")
        controller.view.topContentInset = inset
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window = unshownWindow(controller.view, size.width, size.height, .borderless, deferred: true)
        defer { window.contentView = nil }

        await controller.load(url)
        controller.go(toPage: 0)
        controller.view.layoutSubtreeIfNeeded()
        #expect(controller.view.documentScrollView?.contentInsets.top == inset)
        #expect(distanceFromTop(ofFirstPageIn: controller.view) >= inset - 0.5)

        // Place a real line of text in the floating row and check the native hit target there.
        let view = controller.view
        let page = try #require(view.document?.page(at: 0))
        let text = try #require(page.selection(for: NSRange(location: 0, length: 10)))
        let textRect = view.convert(text.bounds(for: page), from: page)
        let clip = try #require(view.documentScrollView?.contentView)
        let origin = clip.bounds.origin
        let textCenter = clip.convert(CGPoint(x: textRect.midX, y: textRect.midY), from: view)
        let targetY = view.isFlipped ? ReaderChrome.chromeHeight / 2 : view.bounds.maxY - ReaderChrome.chromeHeight / 2
        let target = CGPoint(x: textRect.midX, y: targetY)
        let targetInClip = clip.convert(target, from: view)
        clip.scroll(to: CGPoint(x: origin.x, y: origin.y + textCenter.y - targetInClip.y))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        view.layoutSubtreeIfNeeded()

        #expect(view.convert(text.bounds(for: page), from: page).contains(target))
        let documentView = try #require(view.documentView)
        let hit = try #require(view.hitTest(view.convert(target, to: view.superview)))
        #expect(hit.isDescendant(of: documentView))
    }

    @Test func theDocumentFillsToTheTopOfTheReader() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF(pages: 5)
            defer { try? FileManager.default.removeItem(at: url) }
            model.reader.item = ViewerItem(id: "floating-reader", title: "Estuary field notes.pdf", fileURL: url)

            let (preferences, suite) = try makeTestDefaults("laer.floating-chrome")
            defer { discardTestDefaults(preferences, suite: suite) }

            let host = NSHostingView(rootView: FileViewerHost()
                .environment(model)
                .defaultAppStorage(preferences)
                .frame(width: size.width, height: size.height))
            let window = unshownWindow(host, size.width, size.height, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func pdf() -> LaerPDFView? { host.views(LaerPDFView.self).first }
            try await host.layOut(300, every: 10, until: pdf()?.document != nil && pdf()?.documentScrollView != nil)
            let view = try #require(pdf())
            view.layoutSubtreeIfNeeded()

            let frame = host.convert(view.bounds, from: view)
            let top = host.isFlipped ? frame.minY : size.height - frame.maxY
            #expect(abs(top) < 0.5, "The document reaches the reader's top edge")
            #expect(view.documentScrollView?.contentInsets.top == ReaderChrome.chromeHeight + Space.s12)
            #expect(view.topContentInset == ReaderChrome.chromeHeight + Space.s12)
        }
    }

    @Test func readerControlsToggleReclaimsSpaceAndPreservesThePDFAndFind() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            model.reader.item = ViewerItem(id: "fixture-find", title: "Estuary.pdf", fileURL: url)

            let (preferences, suite) = try makeTestDefaults("LaerReaderControls")
            defer { discardTestDefaults(preferences, suite: suite) }

            let find = ReaderFind()
            let host = NSHostingView(rootView: ReaderControlsContent(
                commands: LaerCommandContent(model: model, updater: Updater()), find: find
            ).environment(model).defaultAppStorage(preferences))
            let window = unshownWindow(host, size.width, size.height, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func waitUntil(_ condition: () -> Bool) async throws {
                try #require(try await host.layOut(200, every: 10, until: condition()), "Reader state did not settle")
            }

            try await waitUntil {
                guard let pdf = host.views(LaerPDFView.self).first, pdf.document != nil else { return false }
                return pdf.documentScrollView?.contentInsets.top == ReaderChrome.chromeHeight + Space.s12
            }
            let pdf = try #require(host.views(LaerPDFView.self).first)
            try await waitUntil {
                accessibilityElement("Expand reader", in: host) != nil
                    && accessibilityElement("Hide Reader Controls", in: host) != nil
            }
            let toggle = try #require(accessibilityElement("Hide Reader Controls", in: host))
            pdf.autoScales = false
            pdf.scaleFactor *= 1.15
            let zoom = pdf.scaleFactor
            #expect(window.makeFirstResponder(pdf))

            #expect(toggle.accessibilityPerformPress?() == true)
            try await waitUntil { pdf.documentScrollView?.contentInsets.top == 0 }
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == false)
            #expect(accessibilityElement("Expand reader", in: host) == nil)
            #expect(host.views(LaerPDFView.self).first === pdf)
            #expect(pdf.scaleFactor == zoom)
            #expect(window.firstResponder === pdf)

            let restore = try #require(accessibilityElement("Show Reader Controls", in: host))
            #expect(restore.accessibilityPerformPress?() == true)
            try await waitUntil { pdf.documentScrollView?.contentInsets.top == ReaderChrome.chromeHeight + Space.s12 }
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == true)
            #expect(accessibilityElement("Expand reader", in: host) != nil)
            #expect(host.views(LaerPDFView.self).first === pdf)
            #expect(pdf.scaleFactor == zoom)
            #expect(window.firstResponder === pdf)

            let hideAgain = try #require(accessibilityElement("Hide Reader Controls", in: host))
            #expect(hideAgain.accessibilityPerformPress?() == true)
            try await waitUntil { pdf.documentScrollView?.contentInsets.top == 0 }
            find.open(in: pdf.document)
            find.search("tide", in: pdf.document)
            try await waitUntil { find.countText == "1 of 3" }
            let nextMatch = try #require(accessibilityElement("Next match", in: host))
            #expect(nextMatch.accessibilityPerformPress?() == true)
            try await waitUntil { find.countText == "2 of 3" }
            #expect(!window.isVisible)
        }
    }

    @Test func viewMenuRegistersTheReaderControlsShortcut() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderControlsShortcut")
            defer { discardTestDefaults(preferences, suite: suite) }
            let menu = NSHostingMenu(rootView: ReaderViewMenu(
                commands: LaerCommandContent(model: model, updater: Updater())
            ).defaultAppStorage(preferences))
            menu.update()
            let item = try #require(menu.item(withTitle: "Hide Reader Controls"))
            #expect(item.keyEquivalent == "r")
            #expect(item.keyEquivalentModifierMask == [.control, .command])
            let shortcut = try NSEvent.key("r", 0x0F, [.control, .command])
            #expect(menu.performKeyEquivalent(with: shortcut))
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == false)
            menu.update()
            let shown = NSHostingMenu(rootView: ReaderViewMenu(
                commands: LaerCommandContent(model: model, updater: Updater())
            ).defaultAppStorage(preferences))
            shown.update()
            #expect(shown.item(withTitle: "Show Reader Controls") != nil)
            #expect(menu.performKeyEquivalent(with: shortcut))
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == true)
        }
    }

    @Test func fileActionsCanHideReaderControls() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            let file = ViewerItem(id: "fixture-file-menu", title: "Estuary.pdf", fileURL: url)
            let (preferences, suite) = try makeTestDefaults("LaerFileMenuHideAction")
            defer { discardTestDefaults(preferences, suite: suite) }

            let menu = NSHostingMenu(rootView: FileMenu(item: file, controller: nil)
                .environment(model).defaultAppStorage(preferences))
            menu.update()
            let fileActions = try #require(menu.items.first?.submenu)
            fileActions.update()
            let hide = try #require(fileActions.item(withTitle: "Hide Reader Controls"))
            fileActions.performActionForItem(at: fileActions.index(of: hide))
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == false)
        }
    }

    /// The reader's bar is not drawn again when a page turns, so the menu kept Reset Rotation as it was when the tab opened.
    @Test func resetRotationFollowsTheTurnedPages() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            let file = ViewerItem(id: "fixture-rotation-\(UUID().uuidString)", title: "Estuary.pdf", fileURL: url)
            let controller = PDFController(fileId: file.id)
            defer { controller.resetRotation() }
            await controller.load(url)
            let menu = NSHostingMenu(rootView: FileMenu(item: file, controller: controller).environment(model))
            menu.update()
            let fileActions = try #require(menu.items.first?.submenu)
            func press(_ title: String) throws {
                fileActions.performActionForItem(at: fileActions.index(of: try #require(fileActions.item(withTitle: title))))
            }
            func canReset() -> Bool? {
                fileActions.update()
                return fileActions.item(withTitle: "Reset Rotation")?.isEnabled
            }
            #expect(canReset() == false)
            for title in ["Rotate", "Rotate All"] {
                try press(title)
                try #require(controller.hasRotation)
                await waitUntil(timeout: .seconds(2)) { canReset() == true }
                #expect(canReset() == true, "after \(title)")
                try press("Reset Rotation")
                await waitUntil(timeout: .seconds(2)) { canReset() == false }
                #expect(canReset() == false, "after resetting \(title)")
            }
        }
    }

    @Test func viewMenuShowsPDFPageAppearancesInline() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderPageAppearance")
            defer { discardTestDefaults(preferences, suite: suite) }
            let commands = LaerCommandContent(model: model, updater: Updater())
            let menu = NSHostingMenu(rootView: ReaderViewMenu(commands: commands).defaultAppStorage(preferences))
            menu.update()
            for title in ["Match Appearance", "Dark", "Light"] {
                #expect(menu.item(withTitle: title)?.isEnabled == true)
            }
            let dark = try #require(menu.item(withTitle: "Dark"))
            menu.performActionForItem(at: menu.index(of: dark))
            #expect(preferences.string(forKey: ReaderPageAppearance.key) == ReaderPageAppearance.dark.rawValue)
        }
    }

    @Test func viewMenuTogglesReaderSizeWithControlsHiddenOrShown() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderSizeShortcut")
            defer { discardTestDefaults(preferences, suite: suite) }
            let commands = LaerCommandContent(model: model, updater: Updater())
            func makeMenu() -> NSMenu {
                let menu = NSHostingMenu(rootView: ReaderViewMenu(commands: commands).defaultAppStorage(preferences))
                menu.update()
                return menu
            }
            let shortcut = try NSEvent.key("F", 0x03, [.shift, .command], base: "f")
            let dimmed = try #require(makeMenu().item(withTitle: "Expand Reader"))
            #expect(!dimmed.isEnabled)
            model.reader.openNewTab()
            for showsControls in [true, false] {
                preferences.set(showsControls, forKey: LaerScenePreferences.showsReaderControlsKey)
                let menu = makeMenu()
                let item = try #require(menu.item(withTitle: "Expand Reader"))
                #expect(item.keyEquivalent.lowercased() == "f")
                #expect(item.keyEquivalentModifierMask == [.shift, .command])
                #expect(menu.performKeyEquivalent(with: shortcut))
                #expect(model.reader.isFull)
                let restore = makeMenu()
                #expect(restore.item(withTitle: "Restore Split View") != nil)
                #expect(restore.performKeyEquivalent(with: shortcut))
                #expect(!model.reader.isFull)
            }
        }
    }

    @Test func findStaysInTheEditMenuAndDimsWithNoDocument() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let commands = LaerCommandContent(model: model, updater: Updater())
            let menu = NSHostingMenu(rootView: Group { commands.readerFindMenu })
            menu.update()
            let find = try #require(menu.item(withTitle: "Find"))
            #expect(find.submenu?.items.map(\.title) == ["Find…", "Find Next", "Find Previous"])
            #expect(find.submenu?.items.allSatisfy { !$0.isEnabled && $0.keyEquivalent.isEmpty } == true)
        }
    }

    @Test func readerCanHideItsControlsWhenNoFileIsLoaded() async throws {
        try await withTestModel { model in
            model.reader.openNewTab()
            let (preferences, suite) = try makeTestDefaults("LaerReaderHideAction")
            defer { discardTestDefaults(preferences, suite: suite) }
            let host = NSHostingView(rootView: FileViewerHost()
                .environment(model)
                .environment(model.navigation)
                .defaultAppStorage(preferences))
            let window = unshownWindow(host, size.width, size.height, .borderless, deferred: true)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            let hide = try #require(accessibilityElement("Hide Reader Controls", in: host))
            #expect(hide.accessibilityPerformPress?() == true)
            #expect(preferences.object(forKey: LaerScenePreferences.showsReaderControlsKey) as? Bool == false)
            #expect(!window.isVisible)
        }
    }

    private func accessibilityElement(_ title: String, in view: NSView) -> AnyObject? {
        func find(in container: AnyObject) -> AnyObject? {
            let children = (container.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            return children.first { AccessibilityTree.label(of: $0) == title || AccessibilityTree.title(of: $0) == title }
                ?? children.lazy.compactMap { find(in: $0) }.first
        }
        return find(in: view) ?? view.subviews.lazy.compactMap { accessibilityElement(title, in: $0) }.first
    }

    /// How far the first page's top edge is below the view's top edge; negative once it has scrolled under it.
    private func distanceFromTop(ofFirstPageIn view: PDFView) -> CGFloat {
        guard let first = view.document?.page(at: 0) else { return .nan }
        let rect = view.convert(first.bounds(for: .cropBox), from: first)
        return view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
    }

}

private struct ReaderControlsContent: View {
    var commands: LaerCommandContent
    let find: ReaderFind

    var body: some View {
        VStack(spacing: 0) {
            commands.toolbar
            FileViewerHost(find: find)
        }
    }
}

private struct ReaderViewMenu: View {
    var commands: LaerCommandContent

    var body: some View { commands.toolbar }
}
