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
    private var highlightOverlays: [ReaderMark.Ink: PDFFindMarkOverlay] = [:]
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
        close()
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

    func close() {
        isOpen = false
        commitNote()
        tool = .select
        notePopover?.close()
    }

    func select(_ tool: Tool) {
        commitNote()
        notePopover?.close()
        self.tool = tool
    }

    /// Saves the draft once. A closed popover, a tab switch and a tool change all end up here, so the
    /// text is kept; only Cancel clears the draft first.
    func commitNote() {
        guard let draft = noteDraft else { return }
        noteDraft = nil
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != draft.originalText else { return }
        let saved = edit { markup in
            if var mark = draft.mark {
                mark.content = .note(at: draft.anchor, text: text)
                try markup.replace(mark)
            } else {
                try markup.add([.note(page: draft.pageIndex, at: draft.anchor, text: text)])
            }
        }
        if saved, tool == .note { tool = .select }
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
            guard !rects.isEmpty else { return nil }
            return .highlight(page: document.index(for: page), lines: rects, color: ink)
        }
        guard !marks.isEmpty, edit({ try $0.add(marks) }) else { return }
        if tool != .highlight { tool = .select }
        view.clearSelection()
    }

    func undo() { _ = edit { try $0.undo() } }

    func export(title: String) {
        guard let view, let window = view.window, let source, let document = view.document,
              let marks = markup?.marks, !marks.isEmpty else { return }
        let rotations = (0..<document.pageCount).map { document.page(at: $0)?.rotation ?? 0 }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = String(localized: "\(ViewerFiles.baseName(title, of: source)) — Annotated.pdf")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            Task { await FileExport.annotatedPDF(from: source, marks: marks, rotations: rotations, to: destination) }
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
            showNote(mark: note(at: point, on: page), on: page, at: point)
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

    private func mark(at point: CGPoint, on page: PDFPage) -> ReaderMark? {
        guard let index = view?.document?.index(for: page) else { return nil }
        return marksByPage[index]?.reversed().first { mark in
            switch mark.content {
            case let .highlight(lines, _): lines.contains { $0.contains(point) }
            case let .note(anchor, _): ReaderMark.noteBounds(at: anchor).contains(point)
            }
        }
    }

    private func note(at point: CGPoint, on page: PDFPage) -> ReaderMark? {
        guard let index = view?.document?.index(for: page) else { return nil }
        return marksByPage[index]?.reversed().first { mark in
            guard case let .note(anchor, _) = mark.content else { return false }
            return ReaderMark.noteBounds(at: anchor).contains(point)
        }
    }

    func showNote(mark: ReaderMark?, on page: PDFPage, at point: CGPoint) {
        guard let view, view.window != nil, let document = view.document else { return }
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
        commitNote()
        notePopover?.close()
        let draft = ReaderNoteDraft(mark: mark, pageIndex: document.index(for: page), anchor: anchor, originalText: text)
        noteDraft = draft
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = NewHomeInput.isPointer && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delegate = ReaderNotePopoverDelegate { [weak self, weak draft] in
            // An outside click or Esc closes the popover: keep what was typed.
            if let draft, self?.noteDraft === draft { self?.commitNote() }
        }
        popover.delegate = delegate
        noteDelegate = delegate
        popover.contentViewController = ReaderNoteController(rootView: ReaderNoteEditor(
            draft: draft,
            cancel: { [weak self] in self?.cancelNote() },
            save: { [weak self, weak popover] in
                self?.commitNote()
                popover?.close()
            }
        ))
        notePopover = popover
        let rect = view.convert(ReaderMark.noteBounds(at: anchor), from: page)
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxX)
    }

    private func edit(_ change: (inout ReaderMarkup) throws -> Void) -> Bool {
        guard var markup else { return false }
        do {
            try change(&markup)
            self.markup = markup
            reloadMarks()
            return true
        } catch {
            showError(String(localized: "Couldn’t save annotations."))
            return false
        }
    }

    private func reloadMarks() {
        marksByPage = Dictionary(grouping: markup?.marks ?? [], by: \.page)
        view?.updatePageOverlays()
    }

    private func candidatePages(in view: LaerPDFView, document: PDFDocument) -> ClosedRange<Int>? {
        let pageCount = document.pageCount
        guard pageCount > 0 else { return nil }

        let visible = view.visiblePages
        let usedFallback = visible.isEmpty
        let seeds: [PDFPage]
        if !visible.isEmpty {
            seeds = visible
        } else {
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            let nearby = [view.currentPage, view.page(for: center, nearest: true)].compactMap { $0 }
            seeds = nearby.isEmpty ? [document.page(at: 0)].compactMap { $0 } : nearby
        }
        guard !seeds.isEmpty else { return nil }

        var lower = pageCount - 1
        var upper = 0
        for page in seeds {
            let index = document.index(for: page)
            guard index != NSNotFound, index >= 0, index < pageCount else { continue }
            if index < lower { lower = index }
            if index > upper { upper = index }
        }
        guard lower <= upper else { return nil }

        // PDFKit's visiblePages can omit pages sitting under the floating controls' content insets
        // (or be empty in an offscreen window). Expand by at least one page on each side, and
        // further only if small/zoomed-out pages could still fit inside the inset or viewport.
        let scale = max(view.scaleFactor, 0.01)
        let topMargin = usedFallback ? view.bounds.height : max(view.topContentInset, 0)
        let bottomMargin = usedFallback ? view.bounds.height : max(view.bottomContentInset, 0)

        var covered: CGFloat = 0
        while lower > 0 {
            lower -= 1
            guard let page = document.page(at: lower) else { break }
            let box = page.bounds(for: view.displayBox)
            let extent = (page.rotation % 180 == 0 ? box.height : box.width) * scale
            covered += max(extent, 1)
            if covered >= topMargin { break }
        }

        covered = 0
        while upper + 1 < pageCount {
            upper += 1
            guard let page = document.page(at: upper) else { break }
            let box = page.bounds(for: view.displayBox)
            let extent = (page.rotation % 180 == 0 ? box.height : box.width) * scale
            covered += max(extent, 1)
            if covered >= bottomMargin { break }
        }

        return lower...upper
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
        if let candidates = candidatePages(in: view, document: document) {
            for index in candidates {
                guard let marks = marksByPage[index], let page = document.page(at: index) else { continue }
                layoutTransformCount += 1
                let place = view.transform(from: page)
                guard view.bounds.intersects(page.bounds(for: view.displayBox).applying(place)) else { continue }
                for mark in marks {
                    switch mark.content {
                    case let .highlight(lines, ink):
                        highlights[ink, default: []].append(contentsOf: lines.map { $0.applying(place) })
                    case let .note(point, _):
                        let rect = ReaderMark.noteBounds(at: point).applying(place)
                        guard view.bounds.intersects(rect) else { continue }
                        visiblePins.append(.init(id: mark.id, rect: rect) { [weak self] in
                            guard let self else { return }
                            if self.tool == .erase { self.erase(mark) }
                            else { self.showNote(mark: mark, on: page, at: point) }
                        })
                    }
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
        button.setAccessibilityLabel(label)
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
        .readerGlass()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotation tools")
        .onExitCommand(perform: markup.close)
    }
}

@MainActor
final class ReaderNoteDraft {
    let mark: ReaderMark?
    let pageIndex: Int
    let anchor: CGPoint
    let originalText: String
    var text: String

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
    private let didClose: () -> Void
    init(didClose: @escaping () -> Void) { self.didClose = didClose }
    func popoverDidClose(_ notification: Notification) { didClose() }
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
                }
            HStack {
                Text("\(text.count) / \(limit)")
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
