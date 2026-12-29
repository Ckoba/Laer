import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ReaderPDFMarkup {
    enum Tool { case select, highlight, note, erase }

    private weak var view: LaerPDFView?
    private var source: URL?
    private var markup: ReaderMarkup?
    private var marksByPage: [Int: [ReaderMark]] = [:]
    /// Not observed: `layoutMarks()` sets it as the page view is laid out, which asked for another layout every time.
    @ObservationIgnored private var highlightOverlays: [ReaderMark.Ink: PDFFindMarkOverlay] = [:]
    private let pins = ReaderNotePins()
    private var notePopover: NSPopover?
    /// The note being typed. It is saved when the popover closes, unless Cancel dropped it.
    @ObservationIgnored private(set) var noteDraft: ReaderNoteDraft?
    @ObservationIgnored private var noteDelegate: ReaderNotePopoverDelegate?
    private(set) var loadFailed = false
    private(set) var isOpen = false
    private(set) var tool: Tool = .select
    /// The colour last chosen. The toolbar shows it as chosen only while a drag marks with it.
    private(set) var ink: ReaderMark.Ink = .yellow

    /// How many marked pages `layoutMarks()` has converted into view coordinates.
    @ObservationIgnored private(set) var layoutTransformCount = 0

    init(view: LaerPDFView) { self.view = view }

    var isAvailable: Bool { source != nil }
    var canUndo: Bool { markup?.canUndo == true }
    var canRedo: Bool { markup?.canRedo == true }
    var hasMarks: Bool { markup?.marks.isEmpty == false }
    var interceptsPageClicks: Bool { tool == .note || tool == .erase }
    var marksDrags: Bool { markup != nil && tool == .highlight }

    /// Whether the toolbar shows this colour as chosen: dragging over text marks it in this colour.
    func isChosen(_ ink: ReaderMark.Ink) -> Bool { tool == .highlight && self.ink == ink }

    /// From here each drag over text marks it in `ink`, until another tool is chosen. Text already selected is marked now.
    func choose(_ ink: ReaderMark.Ink) {
        self.ink = ink
        select(.highlight)
        highlightSelection()
    }

    func attach(source: URL, store: ReaderMarkupStore) {
        guard self.source != source else { return }
        self.source = source
        loadFailed = false
        do {
            markup = try ReaderMarkup(store: store)
        } catch {
            markup = nil
            loadFailed = true
        }
        reloadMarks()
    }

    func detach() {
        leave()
        source = nil
        markup = nil
        loadFailed = false
        reloadMarks()
    }

    func toggle() {
        if isOpen {
            close()
        } else if loadFailed {
            showError(String(localized: "Couldn’t load annotations."))
        } else if isAvailable {
            isOpen = true
        }
    }

    /// Puts the tools away. A note that could not be saved keeps them and its editor open.
    func close() {
        guard saveNote() else { return }
        isOpen = false
        tool = .select
    }

    /// The page goes, with its tab, its file or Laer, so the note's editor cannot stay open.
    func leave(quitting: Bool = false) {
        if !commitNote(), let draft = noteDraft {
            noteDraft = nil
            offerUnsavedNote(draft.text, quitting)
        }
        close()
    }

    /// Shows the text of a note that could not be saved, to copy it. Quitting waits for the answer.
    @ObservationIgnored var offerUnsavedNote: (_ text: String, _ quitting: Bool) -> Void = { text, quitting in
        let ask = {
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn’t save your note")
            alert.informativeText = text
            alert.addButton(withTitle: String(localized: "Copy Note"))
            alert.addButton(withTitle: String(localized: "Discard"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        // A tab closes in the middle of a view update, which must end before anything waits.
        if quitting { ask() } else { DispatchQueue.main.async(execute: ask) }
    }

    func select(_ tool: Tool) {
        guard saveNote() else { return }
        self.tool = tool
    }

    /// Saves the draft and closes its editor, which stays open when the save fails.
    @discardableResult
    func saveNote() -> Bool {
        guard commitNote() else { return false }
        notePopover?.close()
        return true
    }

    /// Saves the draft once. A closed popover, a tab switch and a tool change all end up here, so the
    /// text is kept; only Cancel clears the draft first. False when the save failed: the draft is still there.
    func commitNote() -> Bool {
        guard let draft = noteDraft else { return true }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != draft.originalText else {
            noteDraft = nil
            return true
        }
        let saved = edit(reportsFailure: false) { markup in
            if var mark = draft.mark {
                mark.content = .note(at: draft.anchor, text: text)
                try markup.replace(mark)
            } else {
                try markup.add([.note(page: draft.pageIndex, at: draft.anchor, text: text)])
            }
        }
        draft.saveFailed = !saved
        guard saved else { return false }
        noteDraft = nil
        if tool == .note { tool = .select }
        return true
    }

    /// Cancel: the only way to throw a note away.
    func cancelNote() {
        noteDraft = nil
        notePopover?.close()
    }

    func highlightSelection() {
        guard let view, let document = view.document, let selection = view.currentSelection else { return }
        let lines = selection.selectionsByLine()
        let marks = selection.pages.compactMap { page -> ReaderMark? in
            let rects = lines.filter { $0.pages.contains(page) }.map { $0.bounds(for: page) }.filter { !$0.isEmpty }
            guard !rects.isEmpty, let index = document.number(of: page) else { return nil }
            return .highlight(page: index, lines: rects, color: ink)
        }
        guard !marks.isEmpty, edit({ try $0.add(marks) }) else { return }
        if tool != .highlight { tool = .select }
        view.clearSelection()
    }

    func undo() { _ = edit { try $0.undo() } }
    func redo() { _ = edit { try $0.redo() } }

    func export(title: String) {
        guard let view, let window = view.window, let source, let document = view.document,
              let marks = markup?.marks, !marks.isEmpty else { return }
        let rotations = (0..<document.pageCount).map { document.page(at: $0)?.rotation ?? 0 }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = String(localized: "\(ViewerFiles.baseName(title, of: source)) — Annotated.pdf")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            let unlocked = UnlockedPDFCopy(of: document, source: source)
            Task { await FileExport.annotatedPDF(from: source, unlocked: unlocked, marks: marks, rotations: rotations, to: destination) }
        }
    }

    func handleClick(at viewPoint: CGPoint) -> Bool {
        guard markup != nil, let view, let page = view.page(for: viewPoint, nearest: false) else { return false }
        let point = view.convert(viewPoint, to: page)
        switch tool {
        case .erase:
            if let mark = mark(at: point, on: page) { erase(mark) }
            return true
        case .note:
            // A click beside a note being written ends it, as with any popover, and starts no other.
            let open = note(at: point, on: page)
            if open == nil, noteDraft?.text.isBlank == false {
                saveNote()
            } else {
                showNote(mark: open, on: page, at: point)
            }
            return true
        case .select, .highlight:
            guard let note = note(at: point, on: page) else { return false }
            showNote(mark: note, on: page, at: point)
            return true
        }
    }

    func noteAction(at viewPoint: CGPoint) -> (() -> Void)? {
        guard markup != nil, let view, let page = view.page(for: viewPoint, nearest: false) else { return nil }
        let point = view.convert(viewPoint, to: page)
        return { [weak self] in self?.showNote(mark: self?.note(at: point, on: page), on: page, at: point) }
    }

    private func erase(_ mark: ReaderMark) {
        _ = edit { try $0.erase(mark) }
        if !hasMarks { tool = .select }
    }

    /// The mark on top there, among all of them or only the notes.
    private func mark(at point: CGPoint, on page: PDFPage, notesOnly: Bool = false) -> ReaderMark? {
        guard let index = view?.document?.number(of: page) else { return nil }
        return marksByPage[index]?.reversed().first { mark in
            switch mark.content {
            case let .highlight(lines, _): !notesOnly && lines.contains { $0.contains(point) }
            case let .note(anchor, _): ReaderMark.noteBounds(at: anchor).contains(point)
            }
        }
    }

    private func note(at point: CGPoint, on page: PDFPage) -> ReaderMark? { mark(at: point, on: page, notesOnly: true) }

    func showNote(mark: ReaderMark?, on page: PDFPage, at point: CGPoint) {
        guard let view, view.window != nil, let index = view.document?.number(of: page) else { return }
        let anchor: CGPoint
        let text: String
        if let mark, case let .note(savedPoint, savedText) = mark.content {
            anchor = savedPoint
            text = savedText
        } else {
            let bounds = page.bounds(for: view.displayBox)
            anchor = CGPoint(x: min(max(bounds.minX, point.x), bounds.maxX - min(ReaderMark.noteSize, bounds.width)),
                             y: min(max(bounds.minY, point.y), bounds.maxY - min(ReaderMark.noteSize, bounds.height)))
            text = ""
        }
        guard saveNote() else { return }
        let draft = ReaderNoteDraft(mark: mark, pageIndex: index, anchor: anchor, originalText: text)
        noteDraft = draft
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = NewHomeInput.isPointer && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delegate = ReaderNotePopoverDelegate { [weak self, weak draft] in
            // An outside click or Esc closes the popover once what was typed is saved.
            guard let self, let draft, noteDraft === draft else { return true }
            return commitNote()
        }
        popover.delegate = delegate
        noteDelegate = delegate
        popover.contentViewController = ReaderNoteController(rootView: ReaderNoteEditor(
            draft: draft,
            cancel: { [weak self] in self?.cancelNote() },
            save: { [weak self] in self?.saveNote() }
        ))
        notePopover = popover
        let rect = view.convert(ReaderMark.noteBounds(at: anchor), from: page)
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxX)
    }

    private func edit(reportsFailure: Bool = true, _ change: (inout ReaderMarkup) throws -> Void) -> Bool {
        guard var markup else { return false }
        do {
            try change(&markup)
            self.markup = markup
            reloadMarks()
            return true
        } catch {
            if reportsFailure { showError(Self.saveFailure) }
            return false
        }
    }

    private func reloadMarks() {
        marksByPage = Dictionary(grouping: markup?.marks ?? [], by: \.page)
        view?.updatePageOverlays()
    }

    /// Keep the marks over PDFKit's tiles, in the same page coordinates used for export.
    func layoutMarks() {
        guard let view, let document = view.document, !marksByPage.isEmpty else {
            for overlay in highlightOverlays.values { overlay.removeFromSuperview() }
            pins.show([])
            pins.removeFromSuperview()
            return
        }

        var highlights: [ReaderMark.Ink: [CGRect]] = [:]
        var visiblePins: [ReaderNotePins.Pin] = []
        for page in view.pagesInView {
            guard let marks = document.number(of: page).flatMap({ marksByPage[$0] }) else { continue }
            layoutTransformCount += 1
            let place = view.transform(from: page)
            for mark in marks {
                switch mark.content {
                case let .highlight(lines, ink):
                    highlights[ink, default: []].append(contentsOf: lines.map { $0.applying(place) })
                case let .note(point, text):
                    let rect = ReaderMark.noteBounds(at: point).applying(place)
                    guard view.bounds.intersects(rect) else { continue }
                    visiblePins.append(.init(id: mark.id, rect: rect, text: text) { [weak self] in
                        guard let self else { return }
                        if self.tool == .erase { self.erase(mark) }
                        else { self.showNote(mark: mark, on: page, at: point) }
                    })
                }
            }
        }
        for ink in ReaderMark.Ink.allCases {
            let rects = highlights[ink] ?? []
            guard !rects.isEmpty else {
                highlightOverlays[ink]?.removeFromSuperview()
                continue
            }
            let overlay = highlightOverlays[ink] ?? PDFFindMarkOverlay(color: ink.color.withAlphaComponent(0.55))
            highlightOverlays[ink] = overlay
            if overlay.superview == nil {
                let find = view.findMarks.superview === view ? view.findMarks : nil
                view.addSubview(overlay, positioned: find == nil ? .above : .below, relativeTo: find)
            }
            overlay.frame = view.bounds
            let blend: PDFFindMarkOverlay.Blend = view.usesDarkPages ? .tint(ink.color.withAlphaComponent(0.34)) : .multiply
            overlay.show(rects.map { overlay.convert($0, from: view) }, blend: blend)
        }
        if !visiblePins.isEmpty, pins.superview == nil { view.addSubview(pins, positioned: .above, relativeTo: nil) }
        pins.frame = view.bounds
        pins.show(visiblePins)
    }

    fileprivate static let saveFailure = String(localized: "Couldn’t save annotations.")

    private func showError(_ message: String) {
        guard let window = view?.window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }
}

private final class ReaderNotePins: NSView {
    struct Pin {
        let id: UUID
        let rect: CGRect
        let text: String
        let action: () -> Void
    }

    private var buttons: [UUID: NSButton] = [:]
    private var actions: [UUID: () -> Void] = [:]

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func show(_ pins: [Pin]) {
        let active = Set(pins.map(\.id))
        for id in Array(buttons.keys) where !active.contains(id) {
            buttons.removeValue(forKey: id)?.removeFromSuperview()
            actions[id] = nil
        }
        for pin in pins {
            let button = buttons[pin.id] ?? makeButton(id: pin.id)
            actions[pin.id] = pin.action
            button.setAccessibilityLabel(String(localized: "Page note: \(pin.text)"))
            let rect = convert(pin.rect, from: superview)
            let size = max(24, min(32, rect.width))
            button.frame = CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        }
    }

    private func makeButton(id: UUID) -> NSButton {
        let label = String(localized: "Open page note")
        let button = NSButton(image: NSImage(systemSymbolName: Symbol.comment, accessibilityDescription: label) ?? NSImage(),
                              target: self, action: #selector(openPin(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        button.isBordered = false
        button.imageScaling = .scaleNone
        button.contentTintColor = .black
        button.toolTip = label
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.systemYellow.cgColor
        button.layer?.cornerRadius = 4
        addSubview(button)
        buttons[id] = button
        return button
    }

    @objc private func openPin(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        actions[id]?()
    }
}

struct ReaderMarkupToolbar: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: PDFController
    let title: String

    private var markup: ReaderPDFMarkup { controller.markup }

    var body: some View {
        HStack(spacing: Space.s2) {
            ReaderActionButton(Symbol.pointer, label: "Select text", help: "Select text", selected: markup.tool == .select) {
                markup.select(.select)
            }
            ReaderActionButton(Symbol.highlight, label: "Highlight selection", help: "Highlight selected text") {
                markup.highlightSelection()
            }
            .disabled(!controller.hasSelection)
            ForEach(ReaderMark.Ink.allCases, id: \.self) { ink in
                NewHomeButton(selected: markup.isChosen(ink), action: { markup.choose(ink) }) {
                    Group {
                        if markup.isChosen(ink) {
                            Image(systemName: Symbol.saved)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.black, Color(nsColor: ink.color))
                        } else {
                            Image(systemName: Symbol.swatch)
                                .foregroundStyle(Color(nsColor: ink.color))
                        }
                    }
                    .overlay {
                        Image(systemName: Symbol.swatchRim)
                            .foregroundStyle(NewUITokens(scheme: scheme).markupSwatchRim(ink))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 15))
                    .frame(width: ReaderChrome.actionTarget, height: ReaderChrome.actionTarget)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(ink.name)
                .accessibilityAddTraits(markup.isChosen(ink) ? .isSelected : [])
                .help(ink.name)
            }
            ReaderActionButton(Symbol.comment, label: "Pin a note", help: "Click a spot on the page to pin a note",
                               selected: markup.tool == .note) { markup.select(.note) }
            ReaderActionButton(Symbol.erase, label: "Erase annotation", help: "Click an annotation to erase it",
                               selected: markup.tool == .erase) { markup.select(.erase) }
                .disabled(!markup.hasMarks)
            ReaderActionButton(Symbol.undo, label: "Undo annotation", help: "Undo annotation") { markup.undo() }
                .disabled(!markup.canUndo)
            ReaderActionButton(Symbol.export, label: "Export annotated PDF", help: "Export annotated PDF") {
                markup.export(title: title)
            }
            .disabled(!markup.hasMarks)
            NewHomeButton(action: markup.close) {
                Text("Done")
                    .font(Type.t12)
                    .foregroundStyle(Color.text)
                    .padding(.horizontal, Space.s8)
                    .frame(height: ReaderChrome.actionTarget)
            }
        }
        .padding(.horizontal, Space.s4)
        .frame(height: ReaderChrome.actionHeight)
        .readerSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotation tools")
        .onExitCommand(perform: markup.close)
    }
}

@MainActor
@Observable
final class ReaderNoteDraft {
    let mark: ReaderMark?
    let pageIndex: Int
    let anchor: CGPoint
    let originalText: String
    var text: String
    /// The last try to save failed, and nothing was typed since.
    var saveFailed = false

    init(mark: ReaderMark?, pageIndex: Int, anchor: CGPoint, originalText: String) {
        self.mark = mark
        self.pageIndex = pageIndex
        self.anchor = anchor
        self.originalText = originalText
        text = originalText
    }
}

@MainActor
private final class ReaderNotePopoverDelegate: NSObject, NSPopoverDelegate {
    private let mayClose: () -> Bool
    init(mayClose: @escaping () -> Bool) { self.mayClose = mayClose }
    func popoverShouldClose(_ popover: NSPopover) -> Bool { mayClose() }
}

/// Keeps the note's typing steps to itself. AppKit asks up from the popover to the reader's window for an undo list, and
/// the steps left there outlived the note's text view: ⌘Z on one crashed.
private final class ReaderNoteController: NSHostingController<ReaderNoteEditor> {
    private let typing = UndoManager()
    override var undoManager: UndoManager? { typing }
}

private struct ReaderNoteEditor: View {
    let draft: ReaderNoteDraft
    @State private var text: String
    @FocusState private var focused: Bool
    let cancel: () -> Void
    let save: () -> Void

    init(draft: ReaderNoteDraft, cancel: @escaping () -> Void, save: @escaping () -> Void) {
        self.draft = draft
        _text = State(initialValue: draft.text)
        self.cancel = cancel
        self.save = save
    }

    private let limit = 240
    private var cleanText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Text("Page note").font(Type.t13)
            TextEditor(text: $text)
                .font(Type.body)
                .frame(height: 76)
                .focused($focused)
                .accessibilityLabel("Page note")
                .onChange(of: text) {
                    if text.count > limit { text = String(text.prefix(limit)) }
                    draft.text = text
                    draft.saveFailed = false
                }
            HStack {
                Text(draft.saveFailed ? ReaderPDFMarkup.saveFailure : "\(text.count) / \(limit)")
                    .font(Type.t11.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                // Esc closes the popover and keeps the text, so only this button throws it away.
                Button("Cancel", action: cancel)
                Button("Save") { draft.text = cleanText; save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanText.isEmpty)
            }
        }
        .padding(Space.s12)
        .frame(width: 280)
        .onAppear { focused = true }
    }
}
