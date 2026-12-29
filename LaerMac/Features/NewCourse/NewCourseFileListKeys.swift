import AppKit
import LaerCore
import SwiftUI

/// One row of a course's file list that the arrow keys stop at: a file, a link or a folder.
struct NewCourseListItem: Equatable {
    enum Kind: Equatable {
        case folder(isOpen: Bool)
        case file
    }

    var id: String
    var depth = 0
    var kind = Kind.file
    /// The plan that holds the file, in Plans.
    var planID: Int?

    var isFolder: Bool { kind != .file }
}

/// The arrow keys of a Finder list: up and down step through the rows; right opens a folder or steps into an
/// open one; left closes an open folder or steps out to the folder that holds the row.
enum NewCourseListStep: Equatable {
    case select(String)
    case toggle(String)

    /// `start`: the row to begin at when nothing is selected, or the selected row is gone.
    static func step(
        _ direction: MoveCommandDirection, from current: String?, in items: [NewCourseListItem], start: String?
    ) -> NewCourseListStep? {
        guard let index = items.firstIndex(where: { $0.id == current }) else {
            return direction == .up || direction == .down ? start.map { .select($0) } : nil
        }
        let item = items[index]
        switch direction {
        case .up: return index > 0 ? .select(items[index - 1].id) : nil
        case .down: return index + 1 < items.count ? .select(items[index + 1].id) : nil
        case .right:
            guard case .folder(let isOpen) = item.kind else { return nil }
            guard isOpen else { return .toggle(item.id) }
            let next = index + 1
            return next < items.count && items[next].depth > item.depth ? .select(items[next].id) : nil
        case .left:
            if item.kind == .folder(isOpen: true) { return .toggle(item.id) }
            return items[..<index].last { $0.depth < item.depth }.map { .select($0.id) }
        @unknown default: return nil
        }
    }
}

/// The row the keyboard is on in a course's file list. Each row reads only its own mark, so moving redraws the
/// row left and the row reached, never the list.
@MainActor final class NewCourseListCursor {
    @MainActor @Observable final class Mark {
        fileprivate(set) var isOn = false
    }

    /// What floats over the list's top edge: a row reached by keyboard comes to rest below it.
    var topInset: CGFloat
    private var marks: [String: Mark] = [:]
    private(set) var current: String?
    /// The row last opened, by click or key.
    var opened: String?
    /// The row to bring into view once it is drawn. Only a key press asks for it.
    private var revealing: String?
    /// The keyboard opened a file from this list, so closing the reader gives the list the keyboard back.
    var returnsFocus = false
    var isFocused = false {
        didSet { if oldValue != isFocused, let current { mark(for: current).isOn = isFocused } }
    }

    init(topInset: CGFloat) { self.topInset = topInset }

    func mark(for id: String) -> Mark {
        if let mark = marks[id] { return mark }
        let mark = Mark()
        marks[id] = mark
        return mark
    }

    func move(to id: String, reveals: Bool) {
        revealing = reveals ? id : nil
        guard id != current else { return }
        if let current { mark(for: current).isOn = false }
        current = id
        mark(for: id).isOn = isFocused
    }

    /// Scrolls the list just far enough to show the whole row.
    fileprivate func reveal(_ id: String, view: NSView) {
        guard revealing == id, let scroll = view.enclosingScrollView else { return }
        revealing = nil
        let clip = scroll.contentView
        let row = view.convert(view.bounds, to: clip)
        var bounds = clip.bounds
        if row.minY < bounds.minY + topInset {
            bounds.origin.y = row.minY - topInset
        } else if row.maxY + Space.s24 > bounds.maxY {
            bounds.origin.y = row.maxY + Space.s24 - bounds.height
        } else {
            return
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

/// Behind the row the keyboard is on: scrolls it into view once it has a place in the window.
struct NewCourseRowReveal: NSViewRepresentable {
    let cursor: NewCourseListCursor
    let id: String

    final class RevealView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> RevealView { RevealView() }

    func updateNSView(_ view: RevealView, context: Context) {
        DispatchQueue.main.async { [cursor, id, weak view] in
            MainActor.assumeIsolated { if let view { cursor.reveal(id, view: view) } }
        }
    }
}

/// Makes a course list one stop for Tab, whatever the Mac's Keyboard navigation setting: the arrows move
/// between its rows and Return opens the row they are on.
struct NewCourseFileListKeys: ViewModifier {
    @Environment(\.openURL) private var openURL
    @Environment(\.courseTabActive) private var isActive
    @FocusState private var focused: Bool

    let cursor: NewCourseListCursor
    let label: LocalizedStringKey
    /// Read when a key is pressed, so drawing the list never builds them.
    let items: () -> [NewCourseListItem]
    let start: ([NewCourseListItem]) -> String?
    /// The list is on its way to where it opens. Getting the keyboard then marks a row, but moves nothing.
    var isOpening: () -> Bool = { false }
    /// Brings a row that may not be drawn yet close enough to be; the row then shows itself whole.
    let approach: (NewCourseListItem) -> Void
    let open: (NewCourseListItem, OpenURLAction) -> Void

    func body(content: Content) -> some View {
        content
            .keyboardList()
            .focused($focused)
            .onMoveCommand(perform: move)
            .onKeyPress(.return, phases: .down) { press in
                guard isActive, focused, press.modifiers.isEmpty, let item = items().first(where: { $0.id == cursor.current }) else { return .ignored }
                if !item.isFolder { cursor.returnsFocus = true }
                open(item, openURL)
                return .handled
            }
            .onChange(of: focused) { _, focused in
                cursor.isFocused = focused
                // Tab shows where the keyboard is at once; a click on the list's empty space selects nothing.
                guard focused, !NewHomeInput.isPointer else { return }
                let items = items()
                if !items.contains(where: { $0.id == cursor.current }), let first = start(items) {
                    if isOpening() { cursor.move(to: first, reveals: false) } else { select(first, in: items) }
                }
            }
            .background(NewCourseReaderCloseWatch {
                if cursor.returnsFocus { focused = true }
                cursor.returnsFocus = false
            })
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(label))
    }

    private func move(_ direction: MoveCommandDirection) {
        guard isActive else { return }
        let items = items()
        switch NewCourseListStep.step(direction, from: cursor.current, in: items, start: start(items)) {
        case .select(let id): select(id, in: items)
        case .toggle(let id): if let item = items.first(where: { $0.id == id }) { open(item, openURL) }
        case nil: break
        }
    }

    private func select(_ id: String, in items: [NewCourseListItem]) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        cursor.move(to: id, reveals: true)
        approach(item)
    }
}

/// Only this reads whether the reader holds a file, so opening and closing one never redraws the list.
private struct NewCourseReaderCloseWatch: View {
    @Environment(AppModel.self) private var model
    @Environment(\.courseTabActive) private var isActive
    let closed: () -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            // A course page covers Resources in place. Give the list the keys back only once it is visible.
            .onChange(of: isActive && model.reader.item == nil) { _, isClosed in if isClosed { closed() } }
            .accessibilityHidden(true)
    }
}

/// A row that shows the keyboard's place. Only this reads the row's mark.
struct NewCourseMarkedRow<Content: View>: View {
    let keys: (cursor: NewCourseListCursor, id: String)
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        let isOn = keys.cursor.mark(for: keys.id).isOn
        content(isOn)
            .background { if isOn { NewCourseRowReveal(cursor: keys.cursor, id: keys.id) } }
    }
}
