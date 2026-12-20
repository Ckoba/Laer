import AppKit
import SwiftUI

/// Settings ▸ Keyboard: every command's shortcut, grouped as the menus group them. Click a shortcut to record a new
/// one, Esc to cancel. A clash names the other command and asks what to do; macOS's own keys are refused.
struct KeyboardShortcutsPane: View {
    /// The height of the scrolling list, so the Settings window stays a size that fits a laptop screen.
    static let listHeight: CGFloat = 400
    private static let scrollSpace = "shortcutList"

    @Environment(\.colorScheme) private var scheme
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    @State private var monitor = ShortcutKeyMonitor()
    @State private var editor: ShortcutEditor
    @State private var scrollEdges = NewPaletteScrollEdges.Visibility()
    /// The row whose Clear shows as under the pointer, for snapshots; a pointer cannot be placed offscreen.
    private let revealed: ShortcutCommand?

    init(store: ShortcutStore) {
        _editor = State(initialValue: ShortcutEditor(store: store))
        revealed = nil
    }

    /// A pane in a given state of recording, for snapshots.
    init(editor: ShortcutEditor, revealing revealed: ShortcutCommand? = nil) {
        _editor = State(initialValue: editor)
        self.revealed = revealed
    }

    private var store: ShortcutStore { editor.store }
    private var colors: SettingsColors { SettingsColors(scheme: scheme) }

    var body: some View {
        VStack(spacing: Space.s8) {
            HStack {
                Spacer(minLength: 0)
                SettingsButton(fill: colors.button, edge: colors.edge) { editor.resetAll() } label: {
                    Text("Reset All")
                        .font(.system(size: TypeScale.control, weight: .medium))
                        .padding(.horizontal, Space.s12)
                        .frame(height: SettingsMetrics.buttonHeight)
                }
                .disabled(!store.hasCustomisations)
                .accessibilityLabel("Reset all shortcuts to their defaults")
            }
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Space.block) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: Space.s6) {
                            Text(section.group.title)
                                .font(.system(size: TypeScale.caption, weight: .semibold))
                                .foregroundStyle(colors.ui.muted)
                                .padding(.leading, SettingsMetrics.inset)
                                .accessibilityAddTraits(.isHeader)
                            SettingsGroup {
                                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                                    if index > 0 { SettingsRule() }
                                    switch row {
                                    case .command(let command):
                                        ShortcutRow(command: command, editor: editor, redesigned: usesNewUI, showsClear: command == revealed)
                                            .id(command.rawValue)
                                    case .fixed(let fixed):
                                        FixedShortcutRow(shortcut: fixed)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s4 + Space.pageEdge)
                .padding(.horizontal, Space.s2)
                .onGeometryChange(for: NewPaletteScrollEdges.Visibility.self) { [viewport = Self.listHeight + Space.pageEdge] proxy in
                    let bounds = proxy.frame(in: .named(Self.scrollSpace))
                    // The padding after the last row can scroll into view without hiding a row.
                    return .init(top: bounds.minY < -3, bottom: bounds.maxY - Space.s4 - Space.pageEdge > viewport + 2)
                } action: { scrollEdges = $0 }
            }
            .coordinateSpace(name: Self.scrollSpace)
            .scrollIndicators(.automatic)
            // The list runs down to the window's bottom edge, through the page margin, like a native Settings
            // pane, and fades where rows are cut instead of ending in a hard line above blank margin. The pane's
            // own height stays `listHeight`, so the window does not grow.
            .frame(height: Self.listHeight + Space.pageEdge)
            .modifier(NewPaletteScrollEdges(enabled: true, edges: scrollEdges))
            .padding(.bottom, -Space.pageEdge)
            // The row being changed comes into view, so a clash's choices are never below the fold.
            .onChange(of: editor.recording, initial: true) { _, command in
                if let command { proxy.scrollTo(command.rawValue, anchor: .center) }
            }
            }
        }
        .onChange(of: editor.isListening) { _, listening in
            if listening {
                monitor.start { editor.receive($0) }
            } else {
                monitor.stop()
            }
        }
        .onDisappear {
            monitor.stop()
            editor.cancel()
        }
        // Listening for keys ends when the Settings window loses the keyboard, so ⌘Tab and clicks elsewhere are not
        // swallowed.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            editor.cancel()
        }
    }

    private struct Section: Identifiable {
        enum Row: Identifiable {
            case command(ShortcutCommand)
            case fixed(FixedShortcut)

            var id: String {
                switch self {
                case .command(let command): command.rawValue
                case .fixed(let fixed): "fixed." + fixed.id
                }
            }
        }

        let group: ShortcutGroup
        let rows: [Row]
        var id: Int { group.rawValue }
    }

    private var sections: [Section] {
        ShortcutGroup.allCases.compactMap { group in
            let commands = ShortcutCommand.allCases.filter { $0.group == group && $0.isAvailable(redesigned: usesNewUI) }
            let fixed = FixedShortcut.all.filter { $0.group == group }
            let rows = commands.map(Section.Row.command) + fixed.map(Section.Row.fixed)
            return rows.isEmpty ? nil : Section(group: group, rows: rows)
        }
    }
}

/// One command: its name, the shortcut as a button that records a new one, and Clear and Reset.
private struct ShortcutRow: View {
    @Environment(\.colorScheme) private var scheme
    let command: ShortcutCommand
    let editor: ShortcutEditor
    let redesigned: Bool
    /// Shows Clear as if the pointer were on the row.
    var showsClear = false

    @State private var hovered = false
    @FocusState private var keyFocused: Bool
    @FocusState private var clearFocused: Bool
    @FocusState private var resetFocused: Bool

    private var store: ShortcutStore { editor.store }
    private var colors: SettingsColors { SettingsColors(scheme: scheme) }
    /// Clear shows while the pointer or the keyboard is on the row, so a list of shortcuts is not a column of
    /// crosses. It stays in the row's focus order and in VoiceOver's, and keeps its place when hidden.
    private var revealsClear: Bool { hovered || showsClear || keyFocused || clearFocused || resetFocused }
    private var isRecording: Bool { editor.recording == command }
    private var title: String { command.title(redesigned: redesigned) }
    private var binding: ShortcutBinding? { store.binding(for: command) }

    private var clashes: [ShortcutCommand] { store.clashes(of: command) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            HStack(spacing: Space.s8) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(title).lineLimit(2)
                    if let note {
                        note
                            .font(.system(size: TypeScale.caption))
                            .foregroundStyle(colors.ui.courseOverdue)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                keyButton
                iconSlot(
                    Symbol.close, label: "Clear shortcut for \(title)", shown: binding != nil && !isRecording,
                    visible: !redesigned || revealsClear, focus: $clearFocused
                ) {
                    editor.clear(command)
                }
                // A changed shortcut keeps its Reset showing: it is also the mark that it differs from the default.
                iconSlot(
                    Symbol.resetShortcut, label: "Reset shortcut for \(title)", shown: store.isCustomised(command),
                    visible: true, focus: $resetFocused
                ) {
                    editor.reset(command)
                }
            }
            if isRecording, let feedback = editor.feedback { feedbackView(feedback) }
        }
        .padding(.horizontal, SettingsMetrics.inset)
        .padding(.vertical, Space.s6)
        .frame(minHeight: SettingsMetrics.rowHeight)
        .contentShape(Rectangle())
        .highlightOnHover { hovered = $0 }
        .accessibilityElement(children: .contain)
    }

    /// The line under the name: what a clash is with, or what recording waits for.
    private var note: Text? {
        // Listening says so under the name; the keycap alone would be a small thing to read.
        if isRecording, editor.isListening, editor.feedback == nil { return nil }
        guard !isRecording, !clashes.isEmpty else { return nil }
        let names = clashes.map { $0.qualifiedTitle(redesigned: redesigned) }.formatted(.list(type: .and))
        return Text("\(Image(systemName: Symbol.warning)) \(String(localized: "Also used by \(names)"))")
    }

    private var keyButton: some View {
        SettingsButton(
            fill: isRecording ? colors.ui.press : colors.field, edge: colors.edge, radius: Radius.small,
            focus: $keyFocused
        ) {
            if isRecording { editor.cancel() } else { editor.begin(command) }
        } label: {
            keyLabel
                .font(.system(size: TypeScale.control, weight: .medium))
                .monospacedDigit()
                .padding(.horizontal, Space.s8)
                .frame(minWidth: 88, minHeight: SettingsMetrics.buttonHeight)
        }
        .accessibilityLabel(keyAccessibilityLabel)
        .accessibilityHint(isRecording ? "Press the new shortcut, or Escape to cancel" : "Records a new shortcut")
    }

    @ViewBuilder private var keyLabel: some View {
        if isRecording {
            if case .choosing(let attempted, _)? = editor.feedback {
                Text(attempted.glyphs).foregroundStyle(colors.ui.text)
            } else if case .rejected(let attempted, _)? = editor.feedback {
                Text(attempted.glyphs).foregroundStyle(colors.ui.muted)
            } else {
                Text("Type shortcut").foregroundStyle(colors.ui.muted)
            }
        } else if let binding {
            Text(binding.glyphs).foregroundStyle(clashes.isEmpty ? colors.ui.text : colors.ui.courseOverdue)
        } else {
            Text("None").foregroundStyle(colors.ui.muted)
        }
    }

    private var keyAccessibilityLabel: String {
        if isRecording { return String(localized: "Recording shortcut for \(title)") }
        guard let binding else { return String(localized: "Shortcut for \(title): none") }
        return String(localized: "Shortcut for \(title): \(binding.spokenName)")
    }

    /// Clear and Reset keep their place when hidden, so the shortcuts never shift sideways. A control that is not
    /// `visible` is only transparent: the keyboard still reaches it, and VoiceOver still reads it.
    private func iconSlot(
        _ symbol: String, label: String, shown: Bool, visible: Bool, focus: FocusState<Bool>.Binding,
        action: @escaping () -> Void
    ) -> some View {
        SettingsButton(radius: Radius.small, focus: focus, action: action) {
            Image(systemName: symbol)
                .font(.system(size: GlyphSize.micro, weight: .medium))
                .foregroundStyle(colors.ui.muted)
                .frame(width: SettingsMetrics.buttonHeight, height: SettingsMetrics.buttonHeight)
        }
        .opacity(shown && visible ? 1 : 0)
        .disabled(!shown)
        .accessibilityLabel(label)
        .accessibilityHidden(!shown)
        .help(label)
    }

    @ViewBuilder private func feedbackView(_ feedback: ShortcutEditor.Feedback) -> some View {
        switch feedback {
        case .rejected(let attempted, let validation):
            messageLine(Self.rejection(attempted, validation))
        case .choosing(let attempted, let others):
            let names = others.map { $0.qualifiedTitle(redesigned: redesigned) }.formatted(.list(type: .and))
            VStack(alignment: .leading, spacing: Space.s8) {
                messageLine(String(localized: "\(attempted.glyphs) is already used by \(names)."))
                HStack(spacing: Space.s6) {
                    choice("Replace", hint: "Takes the shortcut from \(names)") { editor.resolve(.replace) }
                    if editor.canSwap {
                        choice("Swap", hint: "Gives \(names) this command's shortcut") { editor.resolve(.swap) }
                    }
                    choice("Keep Both", hint: "Marks both until one is changed") { editor.resolve(.keepBoth) }
                    choice("Cancel", hint: "Keeps the old shortcut") { editor.cancel() }
                }
                if let obstacle = editor.swapObstacle {
                    Text(swapNote(obstacle))
                        .font(.system(size: TypeScale.caption))
                        .foregroundStyle(colors.ui.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Why there is no Swap, so its absence is never a puzzle.
    private func swapNote(_ obstacle: ShortcutStore.SwapObstacle) -> String {
        switch obstacle {
        case .noShortcut:
            return String(localized: "Swap isn't offered: this command has no shortcut to give.")
        case .several:
            return String(localized: "Swap isn't offered: more than one command uses this shortcut.")
        case .blocked(let other, let binding, let validation):
            let name = other.qualifiedTitle(redesigned: redesigned)
            switch validation {
            case .system(let system):
                return String(localized: "Swap isn't offered: \(name) can't take \(binding.glyphs), which is \(system.action) on a Mac.")
            case .laer(let clashing):
                let names = clashing.map { $0.qualifiedTitle(redesigned: redesigned) }.formatted(.list(type: .and))
                return String(localized: "Swap isn't offered: \(name) would share \(binding.glyphs) with \(names).")
            case .fixed, .needsModifier, .ok:
                return String(localized: "Swap isn't offered: \(name) can't use \(binding.glyphs).")
            }
        }
    }

    private func messageLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s4) {
            Image(systemName: Symbol.warning)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(.system(size: TypeScale.caption))
        .foregroundStyle(colors.ui.courseOverdue)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ title: LocalizedStringKey, hint: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        SettingsButton(fill: colors.button, edge: colors.edge, radius: Radius.small, action: action) {
            Text(title)
                .font(.system(size: TypeScale.caption, weight: .medium))
                .padding(.horizontal, Space.s8)
                .frame(height: SettingsMetrics.buttonHeight)
        }
        .accessibilityHint(hint)
    }

    /// The sentence for a key that cannot be used.
    static func rejection(_ attempted: ShortcutBinding, _ validation: ShortcutStore.Validation) -> String {
        let keys = attempted.glyphs
        switch validation {
        case .needsModifier:
            return String(localized: "\(keys) would type instead. Add ⌘ or ⌃.")
        case .system(let system):
            return String(localized: "\(keys) is \(system.action) on a Mac. Laer leaves it alone.")
        case .fixed(let fixed):
            return String(localized: "\(keys) is kept for “\(fixed.title)” and can't be changed.")
        case .ok, .laer:
            return ""
        }
    }
}

/// A key Laer answers in one place, shown so the list is complete.
private struct FixedShortcutRow: View {
    @Environment(\.colorScheme) private var scheme
    let shortcut: FixedShortcut

    var body: some View {
        let colors = SettingsColors(scheme: scheme)
        HStack(spacing: Space.s8) {
            Text(shortcut.title)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(shortcut.keys)
                .font(.system(size: TypeScale.control, weight: .medium))
                .foregroundStyle(colors.ui.muted)
                .padding(.horizontal, Space.s8)
                .frame(minWidth: 88, minHeight: SettingsMetrics.buttonHeight)
            // The same two slots as an editable row, so both kinds line their keys up.
            Color.clear.frame(width: SettingsMetrics.buttonHeight * 2 + Space.s8, height: 1)
        }
        .padding(.horizontal, SettingsMetrics.inset)
        .padding(.vertical, Space.s6)
        .frame(minHeight: SettingsMetrics.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shortcut.title), \(shortcut.spokenKeys), fixed")
        .help("This key can't be changed.")
    }
}

/// Listens for key presses while a shortcut is recorded. It sees keys before the menus do, so ⌘W or ⌘Q is
/// recorded and never run.
@MainActor final class ShortcutKeyMonitor {
    private var token: Any?

    func start(_ handler: @escaping @MainActor (ShortcutKeyOutcome) -> Void) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handler(ShortcutKeyOutcome.interpret(event)) }
            return nil
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
