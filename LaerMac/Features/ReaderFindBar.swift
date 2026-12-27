import AppKit
import SwiftUI

struct ReaderFindBar: View {
    @Environment(AppModel.self) private var model
    let query: String
    let countText: String?
    let canStep: Bool
    let focusRequest: Int
    let search: (String) -> Void
    let step: (ReaderFind.Direction) -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: Space.s4) {
            Image(systemName: Symbol.search)
                .font(Type.t13)
                .foregroundStyle(Color.readerChromeSecondary)
                .accessibilityHidden(true)
            ReaderFindField(query: query, focusRequest: focusRequest, search: search, step: step, close: close)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: Size.controlSmall, maxHeight: Size.controlSmall)
            Text(countText ?? "")
                .font(Type.t12.monospacedDigit())
                .foregroundStyle(Color.readerChromeSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: ReaderChrome.countWidth, alignment: .trailing)
                .accessibilityHidden(countText == nil)
            ReaderActionButton(Symbol.collapse, label: "Previous match", help: LocalizedStringKey(model.shortcuts.hint("Previous match", .findPrevious, also: "⇧↩"))) {
                step(.previous)
            }
            .disabled(!canStep)
            ReaderActionButton(Symbol.expand, label: "Next match", help: LocalizedStringKey(model.shortcuts.hint("Next match", .findNext, also: "↩"))) {
                step(.next)
            }
            .disabled(!canStep)
            Rectangle()
                .fill(Color.readerChromeSecondary.opacity(0.30))
                .frame(width: ReaderChrome.separatorWidth, height: ReaderChrome.separatorHeight)
                .accessibilityHidden(true)
            ReaderActionButton(Symbol.close, label: "Close Find", help: "Close Find (Esc)", action: close)
        }
        .padding(.leading, Space.s12)
        .padding(.trailing, Space.s6)
        .frame(height: ReaderChrome.findHeight)
        .frame(maxWidth: ReaderChrome.findWidth)
        .readerGlass()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in document")
        .onExitCommand(perform: close)
        .transition(.identity)
        .transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }
}

struct ReaderActionButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    let label: LocalizedStringKey
    let help: LocalizedStringKey
    let selected: Bool
    let tint: Color?
    let animatesSymbolReplace: Bool
    /// The side of the square that takes the click.
    let target: CGFloat
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey, selected: Bool = false,
         tint: Color? = nil, animatesSymbolReplace: Bool = false,
         target: CGFloat = ReaderChrome.actionTarget, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.help = help
        self.selected = selected
        self.tint = tint
        self.animatesSymbolReplace = animatesSymbolReplace
        self.target = target
        self.action = action
    }

    var body: some View {
        let animateReplace = animatesSymbolReplace && !reduceMotion
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(animateReplace ? .symbolEffect(.replace) : .identity)
                .font(Type.t13)
                .frame(width: target, height: target)
                .contentShape(Rectangle())
        }
        .buttonStyle(ReaderActionStyle(selected: selected, tint: tint))
        .focusEffectDisabled()
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(Text(help))
        .transaction {
            if !animateReplace {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        }
    }
}

/// A ⋯ menu in reader chrome, drawn like `ReaderActionButton`: the dots in the chrome ink, a capsule fill on hover and focus.
struct ReaderActionMenu<Items: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let items: () -> Items
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Menu(content: items) {
            Image(systemName: Symbol.actions)
                .symbolRenderingMode(.hierarchical)
                .font(Type.t13)
                .foregroundStyle(hovered || focused ? Color.text : Color.readerChromeSecondary)
                .frame(width: ReaderChrome.actionTarget, height: ReaderChrome.actionTarget)
                .background { Capsule().fill(hovered || focused ? Color.hover : Color.clear) }
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .focused($focused)
        .highlightOnHover { hovered = $0 }
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }
}

private struct ReaderActionStyle: ButtonStyle {
    let selected: Bool
    var tint: Color? = nil
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let emphasized = enabled && (selected || focused || hovered)
        let ink = tint ?? (emphasized ? Color.text : Color.readerChromeSecondary)
        configuration.label
            .foregroundStyle(enabled ? ink : Color.readerChromeDisabled)
            .background {
                Capsule().fill(configuration.isPressed ? Color.pressed : emphasized ? Color.hover : Color.clear)
            }
            .onHover { hovered = $0 }
    }
}

extension View {
    func readerGlass() -> some View {
        modifier(ReaderGlassSurface())
            .background {
                Capsule().fill(Color.raised.opacity(0.90))
                    .floatShadow()
            }
            .overlay {
                ReaderGlassEdge().allowsHitTesting(false)
            }
    }
}

/// The reader controls' glass. The new interface edges it once, with `ReaderGlassEdge`; the classic one keeps its
/// solid-glass hairline under Reduce Transparency, drawn on the edge as before, so it looks as it did.
private struct ReaderGlassSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault

    func body(content: Content) -> some View {
        content
            .newUIGlass(in: Capsule(), edged: false)
            .overlay {
                if !usesNewUI, NewUIAccessibility.shared.reduceTransparency {
                    Capsule().stroke(NewUITokens(scheme: scheme).glassHairline, lineWidth: 0.5).allowsHitTesting(false)
                }
            }
    }
}

/// The reader controls' rim: the shared strong border, or the 3:1 glass hairline under Increase Contrast.
private struct ReaderGlassEdge: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Capsule().strokeBorder(
            NewUIAccessibility.shared.increaseContrast ? NewUITokens(scheme: scheme).glassHairline : Color.borderStrong,
            lineWidth: 0.5
        )
    }
}

/// A borderless native field so Find can select the previous query and handle both forms of Return.
struct ReaderFindField: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    let query: String
    let focusRequest: Int
    let search: (String) -> Void
    let step: (ReaderFind.Direction) -> Void
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.cell = NewHomeSearchField.Cell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.font = ReaderChrome.queryFont
        field.setAccessibilityLabel(String(localized: "Find in document"))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let textColor = NSColor(Color.text)
        field.textColor = textColor
        field.placeholderAttributedString = NSAttributedString(
            string: String(localized: "Find in document"), attributes: [.foregroundColor: NSColor(Color.readerChromeSecondary)]
        )
        if let cell = field.cell as? NewHomeSearchField.Cell {
            cell.editor.selectedTextAttributes = [.backgroundColor: NSColor(NewUITokens(scheme: scheme).selection)]
            cell.editor.insertionPointColor = textColor
            cell.editor.focusRingType = .none
            cell.editor.isAutomaticSpellingCorrectionEnabled = false
            cell.editor.isAutomaticQuoteSubstitutionEnabled = false
            cell.editor.isAutomaticDashSubstitutionEnabled = false
        }
        if field.stringValue != query { field.stringValue = query }
        field.onAttach = { [weak field, weak coordinator] in
            guard let field, let coordinator else { return }
            coordinator.focus(field)
        }
        field.onAttach?()
    }

    final class Field: NSTextField {
        var onAttach: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ReaderFindField
        private var fulfilledFocus: Int?

        init(_ parent: ReaderFindField) { self.parent = parent }

        func focus(_ field: Field) {
            guard field.window?.isKeyWindow == true, fulfilledFocus != parent.focusRequest else { return }
            let request = parent.focusRequest
            Task { @MainActor [weak self, weak field] in
                guard let self, let field, field.window?.isKeyWindow == true,
                      parent.focusRequest == request, fulfilledFocus != request else { return }
                fulfilledFocus = request
                field.selectText(nil)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.search(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                let previous = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                parent.step(previous ? .previous : .next)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.close()
                return true
            default:
                return false
            }
        }
    }
}
