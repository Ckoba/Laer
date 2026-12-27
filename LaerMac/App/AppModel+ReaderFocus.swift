import AppKit
import Foundation

/// Focus mode, as Preview's View ▸ Hide Toolbar: the open file fills the window and the title bar shows only the
/// window buttons and "<file> – Page N of M". It hides the sidebar, course, tabs and reader controls without
/// changing them, so leaving it shows the window exactly as it was (owner, 9 Dec 2026).
extension AppModel {
    /// A file is open in the reader. A New tab or a file that only opens on the website has nothing to read.
    var canFocusReader: Bool {
        guard let item = viewerItem else { return false }
        return !item.isNewTab && item.websiteURL == nil
    }

    /// Enters or leaves focus mode. Only a click on the reader's own control slides in; leaving, a key, a menu
    /// command (even one clicked with the mouse) and Esc snap, so the window's title never shows over the old
    /// controls coming back (docs/ui-redesign.md, focus mode).
    func setReaderFocused(_ focused: Bool, slides: Bool = false) {
        guard readerIsFocused != focused, !focused || canFocusReader else { return }
        if focused, slides { readerFocusSlideCount += 1 }
        readerFocusSlides = focused && slides
        readerIsFocused = focused
    }

    /// Enters focus mode from the reader's control: a mouse click slides, a key press on it snaps.
    func focusReaderFromControl() {
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp: setReaderFocused(true, slides: true)
        default: setReaderFocused(true)
        }
    }

    func toggleReaderFocus() { setReaderFocused(!readerIsFocused) }
}

/// The title focus mode shows, as Preview: "Notes.pdf – Page 2 of 15". Page numbers count from the first page,
/// like the page ticks and the "Page N of M" label elsewhere in the reader.
enum ReaderFocusTitle {
    static func text(title: String, page: Int?, pageCount: Int?) -> String {
        guard let page, let pageCount, pageCount > 0 else { return title }
        let position = String(localized: "Page \(min(max(page, 0), pageCount - 1) + 1) of \(pageCount)")
        return "\(title) – \(position)"
    }
}
