import AppKit
import SwiftUI
import Testing
@testable import Laer

/// The app menu's Sign Out and Remove Local Data… and Change Institution… ask in the main window, which may be closed.
/// Each choice asks its own question, once (bug hunt, 29 Dec 2026).
@MainActor
struct AccountQuestionTests {
    private static let removal = "Sign out and remove local data?"
    private static let institution = "Change institution?"

    /// The question was thrown away with the old views while the window opened, and stayed waiting for the next opening.
    @Test(arguments: [true, false]) func aQuestionChosenWithTheWindowClosedIsAskedOnceAsItOpens(windowFirst: Bool) async throws {
        try await withMainWindow { model, window in
            for (question, title) in [(SettingsConfirmation.localData, Self.removal), (.institution, Self.institution)] {
                window.closeAsAUser()
                window.asked = []
                if windowFirst { window.openAgain() }
                model.accountQuestion = question
                if !windowFirst { window.openAgain() }
                try await window.settle { window.question == title }
                #expect(window.question == title)
                #expect(window.asked == [title])
                #expect(window.takenBack == 0, "a question was thrown away unanswered")

                window.press("Cancel")
                try await window.settle { window.question == nil && model.accountQuestion == nil }
                #expect(model.accountQuestion == nil)

                window.closeAsAUser()
                window.openAgain()
                try await window.settle()
                #expect(window.asked == [title], "an answered question came back")
            }
            #expect(model.hasVerifiedIdentity, "Cancel signed somebody out")
        }
    }

    @Test func aNewerChoiceTakesThePlaceOfOneStillWaiting() async throws {
        try await withMainWindow { model, window in
            window.closeAsAUser()
            model.accountQuestion = .localData
            model.accountQuestion = .institution
            window.openAgain()
            try await window.settle { window.question != nil }
            #expect(window.asked == [Self.institution])

            window.press("Cancel")
            try await window.settle()
            #expect(window.asked == [Self.institution], "the older question followed")
        }
    }

    /// The menus stay open to use while a question is up. The buttons must belong to the question that shows.
    @Test func aNewerChoiceTakesThePlaceOfTheQuestionShowing() async throws {
        try await withMainWindow { model, window in
            model.accountQuestion = .localData
            try await window.settle { window.question == Self.removal }
            try #require(window.question == Self.removal)

            model.accountQuestion = .institution
            try await window.settle { window.question == Self.institution }
            #expect(window.question == Self.institution)
            #expect(window.buttons.contains("Change Institution"))
            #expect(!window.buttons.contains("Sign Out and Remove Local Data"))

            #expect(window.asked == [Self.removal, Self.institution])
            window.press("Cancel")
            try await window.settle()
            #expect(window.question == nil)
            #expect(model.accountQuestion == nil)
            #expect(window.asked == [Self.removal, Self.institution])
        }
    }

    @Test func aQuestionNobodyAnsweredGoesWithItsWindow() async throws {
        try await withMainWindow { model, window in
            model.accountQuestion = .localData
            try await window.settle { window.question != nil }
            window.closeAsAUser()
            #expect(model.accountQuestion == nil)
            window.asked = []
            window.openAgain()
            try await window.settle()
            #expect(window.asked.isEmpty)
        }
    }

    private func withMainWindow(_ body: (AppModel, AskedWindow) async throws -> Void) async throws {
        let (defaults, suite) = try makeTestDefaults("LaerAccountQuestion")
        defer { discardTestDefaults(defaults, suite: suite) }
        try await withTestModel { model in
            let host = NSHostingView(rootView: MainWindow(model: model) { RootView() }
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let window = AskedWindow(host: host)
            defer { window.closeAsAUser() }
            window.openAgain()
            try await window.settle()
            try await body(model, window)
        }
    }
}

/// A main window beside the screens, since only one that is shown lost questions. It keeps the questions asked in it and
/// shows none of them.
@MainActor
private final class AskedWindow: NSWindow {
    private let host: NSView
    private var panel: NSWindow?
    private var answered: ((NSApplication.ModalResponse) -> Void)?
    /// The title of each question, in the order they came.
    var asked: [String] = []
    /// Questions that ended with no button pressed, and no newer question or closing window to end them.
    private(set) var takenBack = 0

    init(host: NSView) {
        self.host = host
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        identifier = NSUserInterfaceItemIdentifier("main")
        contentView = host
    }

    func closeAsAUser() {
        close()
        contentView = nil
    }

    func openAgain() {
        contentView = host
        showAwayFromPointer()
    }

    func settle(until done: () -> Bool = { false }) async throws {
        for _ in 0..<40 where !done() {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    var question: String? { panel?.contentView?.views(NSTextField.self).first { !$0.stringValue.isEmpty }?.stringValue }
    var buttons: [String] { panel?.contentView?.views(NSButton.self).map(\.title) ?? [] }

    /// AppKit ends a sheet it shows with the pressed button's tag. It never got this one, so the press ends it here.
    func press(_ title: String) {
        guard let panel, let button = panel.contentView?.views(NSButton.self).first(where: { $0.title == title }) else { return }
        endSheet(panel, returnCode: .init(button.tag))
    }

    override var attachedSheet: NSWindow? { panel }
    override var sheets: [NSWindow] { panel.map { [$0] } ?? [] }

    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        panel = sheetWindow
        answered = handler
        asked.append(question ?? "")
    }

    override func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        beginSheet(sheetWindow, completionHandler: handler)
    }

    override func endSheet(_ sheetWindow: NSWindow) { endSheet(sheetWindow, returnCode: .stop) }

    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        // Ended before it was ever begun: what the lost question did.
        if panel !== sheetWindow { takenBack += 1 }
        panel = nil
        let answered = answered
        self.answered = nil
        answered?(returnCode)
    }
}
