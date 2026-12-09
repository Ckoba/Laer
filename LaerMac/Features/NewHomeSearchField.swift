import AppKit
import SwiftUI

struct NewHomeSearchField: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    @Binding var text: String
    var inPopover = false
    var placeholder = String(localized: "Search notifications")
    var move: ((Int) -> Bool)?
    var submit: (() -> Void)?
    /// True while the field holds keyboard focus.
    var editingChanged: (Bool) -> Void = { _ in }
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.cell = Cell(textCell: "")
        // A text-cell replacement starts out neither editable nor selectable.
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NewUITokens.nativeFont(.content)
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel(placeholder)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.focusChanged = { [weak coordinator = context.coordinator] in coordinator?.parent.editingChanged($0) }
        return field
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        field.focusChanged = nil
        coordinator.parent.editingChanged(false)
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        let tokens = NewUITokens(scheme: scheme)
        let color = NSColor(tokens.text)
        field.textColor = color
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                // An attributed placeholder without a font is drawn at AppKit's default size, not the field's.
                .font: NewUITokens.nativeFont(.content),
                .foregroundColor: NSColor(tokens.notificationSearchPlaceholder(inPopover: inPopover)),
            ]
        )
        if let cell = field.cell as? Cell {
            cell.editor.selectedTextAttributes = [.backgroundColor: NSColor(tokens.selection)]
            cell.editor.insertionPointColor = color
            cell.editor.focusRingType = .none
        }
        if field.stringValue != text { field.stringValue = text }
    }

    final class Field: NSTextField {
        var focusChanged: ((Bool) -> Void)?

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { focusChanged?(true) }
            return became
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            Task { @MainActor [weak self, weak window] in
                guard let self, self.window === window else { return }
                window?.makeFirstResponder(self)
            }
        }
    }

    final class Cell: NSTextFieldCell {
        lazy var editor: NSTextView = {
            let view = NSTextView()
            view.isFieldEditor = true
            return view
        }()

        override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NewHomeSearchField

        init(_ parent: NewHomeSearchField) { self.parent = parent }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.editingChanged(false)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.cancel()
                return true
            case #selector(NSResponder.moveDown(_:)): return parent.move?(1) ?? false
            case #selector(NSResponder.moveUp(_:)): return parent.move?(-1) ?? false
            case #selector(NSResponder.insertNewline(_:)):
                guard let submit = parent.submit else { return false }
                submit()
                return true
            default: return false
            }
        }
    }
}
