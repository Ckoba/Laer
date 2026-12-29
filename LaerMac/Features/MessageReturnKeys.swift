import AppKit
import SwiftUI

extension View {
    /// Return in a message's field sends; with ⌘ or ⇧ it starts a new line at the cursor. A plain field would select
    /// all its text on Return, and the next key would then replace it.
    /// After the send the keyboard goes back to where it was; `send` tells `keyboard` first.
    func messageReturnKeys(
        _ keyboard: MessageKeyboard, isSending: Bool, canSend: @escaping () -> Bool, send: @escaping () -> Void
    ) -> some View {
        modifier(MessageReturnKeys(keyboard: keyboard, isSending: isSending, canSend: canSend, send: send))
    }
}

/// The keyboard around a send. The fields are off while a message goes, which takes the keyboard from the one that has it.
@MainActor final class MessageKeyboard {
    fileprivate weak var view: NSView?
    private weak var field: NSTextField?
    private weak var sendingField: NSTextField?
    private var cursor = NSRange(location: 0, length: 0)

    fileprivate var editor: NSTextView? { view?.window?.firstResponder as? NSTextView }

    /// The person is typing in another field than the one the message was sent from.
    var isElsewhere: Bool { editor.map { ($0.delegate as? NSTextField) !== sendingField } ?? false }

    /// Before the fields are off.
    func willSend() {
        field = editor?.delegate as? NSTextField
        sendingField = field
        cursor = editor?.selectedRange() ?? cursor
    }

    /// Unless the person has gone on to something else meanwhile.
    fileprivate func sendEnded() {
        // The fields are on again once SwiftUI has updated them.
        DispatchQueue.main.async { [self] in
            defer { field = nil }
            guard let field, field.isEnabled, let window = view?.window, field.window === window else { return }
            // Nothing has the keyboard: it is with the window, or with a view the field is in.
            guard window.firstResponder === window || (window.firstResponder as? NSView).map(field.isDescendant(of:)) == true,
                  window.makeFirstResponder(field), let editor else { return }
            // A field that gets the keyboard selects its text, and the next key would erase a draft that was not sent.
            let length = (editor.string as NSString).length
            let start = min(cursor.location, length)
            editor.setSelectedRange(NSRange(location: start, length: min(cursor.length, length - start)))
        }
    }
}

private struct MessageReturnKeys: ViewModifier {
    let keyboard: MessageKeyboard
    let isSending: Bool
    let canSend: () -> Bool
    let send: () -> Void

    func body(content: Content) -> some View {
        content
            // Return, and Enter on the number pad.
            .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: [.down, .repeat]) { press in
                // ⌥Return starts a new line by itself.
                guard let editor = keyboard.editor, press.modifiers.isDisjoint(with: [.option, .control]) else { return .ignored }
                if editor.hasMarkedText() {
                    keepCursor(in: editor)
                    return .ignored
                }
                if !press.modifiers.isDisjoint(with: [.command, .shift]) {
                    editor.insertNewlineIgnoringFieldEditor(nil)
                } else if press.phase == .down, canSend() {
                    send()
                }
                return .handled
            }
            .onChange(of: isSending) { if !isSending { keyboard.sendEnded() } }
            .background { WindowReader(keyboard: keyboard).accessibilityHidden(true) }
    }

    /// Return ends the word being composed, which is the input method's to do. Where it passes the key on as well, the
    /// field selects all its text: the cursor then goes back to the end of the word.
    private func keepCursor(in editor: NSTextView) {
        let after = (editor.string as NSString).length - NSMaxRange(editor.markedRange())
        let field = editor.delegate
        DispatchQueue.main.async { [weak editor, weak field] in
            // The window's fields share one editor, so it must still be this field's.
            guard let editor, let field, editor.delegate === field, editor.window?.firstResponder === editor,
                  !editor.hasMarkedText() else { return }
            let length = (editor.string as NSString).length
            guard length > 0, editor.selectedRange() == NSRange(location: 0, length: length) else { return }
            editor.setSelectedRange(NSRange(location: max(0, length - after), length: 0))
        }
    }

    /// Finds the window the field is in.
    private struct WindowReader: NSViewRepresentable {
        let keyboard: MessageKeyboard

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            keyboard.view = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { keyboard.view = view }
    }
}
