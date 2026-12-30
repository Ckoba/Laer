import AppKit
import SwiftUI

/// The right-click menu of a reading the teacher only wrote down: a book, or an article to fetch.
struct ReadingActions: View {
    @Environment(AppModel.self) private var model
    let reference: String

    var body: some View {
        CopyReferenceButton(reference: reference)
        if let site = model.site { SearchLibraryButton(customerId: site.customerId, account: model.accountKey, reference: reference) }
    }
}

/// The reading as the teacher wrote it, for a reference list.
struct CopyReferenceButton: View {
    let reference: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(reference, forType: .string)
        } label: { Label("Copy Reference", systemImage: Symbol.copy) }
    }
}

/// Opens the browser on the student's own school library with the reading already searched. Absent without a library.
private struct SearchLibraryButton: View {
    @Environment(\.openURL) private var openURL
    @AppStorage private var ownAddress: String
    let customerId: Int
    let reference: String

    init(customerId: Int, account: String?, reference: String) {
        self.customerId = customerId
        self.reference = reference
        _ownAddress = AppStorage(wrappedValue: "", LibrarySearchAddress.preferenceKey(account: account))
    }

    var body: some View {
        if let url = LibrarySearchAddress.address(customerId: customerId, own: ownAddress)?
            .url(for: LibrarySearchWords.words(in: reference)) {
            Button { openURL(url) } label: { Label("Search Library", systemImage: Symbol.search) }
        }
    }
}

/// Laid over selectable text, it lets a right-click through to the row's own menu, which AppKit's menu for the text
/// would otherwise replace. Words already selected keep AppKit's menu, with its Copy and Look Up.
struct RightClickPastText: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Shield() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Shield: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control),
                  let hit = super.hitTest(point) else { return nil }
            // Which view holds selectable text differs between macOS versions; what it says is selected does not.
            if let text = window?.firstResponder as? NSView, text.accessibilitySelectedTextRange().length > 0,
               text.bounds.contains(text.convert(event.locationInWindow, from: nil)) { return nil }
            return hit
        }

        /// The row's menu, from the view around this one that has it. Without a menu here AppKit passes the click up,
        /// and SwiftUI in macOS 15 gives it to the text after all, which selects itself and opens AppKit's menu.
        override func menu(for event: NSEvent) -> NSMenu? {
            sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0?.menu(for: event) }.first
        }
    }
}
