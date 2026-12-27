import Foundation

/// Where a group of shortcuts sits in the menus, and in the Keyboard pane.
enum ShortcutGroup: Int, CaseIterable, Sendable {
    case file, edit, view, go, window, calendar, messages, search, reader, home, course, general

    var title: String {
        switch self {
        case .file: String(localized: "File")
        case .edit: String(localized: "Edit")
        case .view: String(localized: "View")
        case .go: String(localized: "Go")
        case .window: String(localized: "Window")
        case .calendar: String(localized: "Calendar")
        case .messages: String(localized: "Messages")
        case .search: String(localized: "Search")
        case .reader: String(localized: "Reader")
        case .home: String(localized: "Home")
        case .course: String(localized: "Course")
        case .general: String(localized: "Everywhere")
        }
    }
}

/// Where a command can run. Two commands clash only where both can run, so Day, Week and Month in Calendar and the
/// four course tabs can share ⌃⌘1 to ⌃⌘4: no screen has both.
enum ShortcutContext: Hashable, Sendable {
    case anywhere, home, course, calendar, messages
}

/// Every Laer command a person can give a shortcut. The raw value is the stored id, so it never changes once shipped.
enum ShortcutCommand: String, CaseIterable, Codable, Hashable, Sendable {
    // File
    case newTab, reopenClosedTab, closeTab
    // Edit ▸ Find
    case find, findNext, findPrevious
    // View
    case refresh, toggleSidebar, expandReader, showReaderControls, focusMode, zoomIn, zoomOut, zoomToFit
    // Go
    case back, forward, search, goToPage, home, assignments, calendar, messages, nextCourse, previousCourse
    case courseTab1, courseTab2, courseTab3, courseTab4
    // Window
    case previousTab, nextTab, previousTabAlternate, nextTabAlternate
    case fileTab1, fileTab2, fileTab3, fileTab4, fileTab5, fileTab6, fileTab7, fileTab8, lastFileTab
    // Calendar and Home's schedule
    case calendarDay, calendarWeek, calendarMonth, previousPeriod, nextPeriod
    // Messages
    case newMessage

    var group: ShortcutGroup {
        switch self {
        case .newTab, .reopenClosedTab, .closeTab: .file
        case .find, .findNext, .findPrevious: .edit
        case .refresh, .toggleSidebar, .expandReader, .showReaderControls, .focusMode, .zoomIn, .zoomOut, .zoomToFit: .view
        case .back, .forward, .search, .goToPage, .home, .assignments, .calendar, .messages, .nextCourse, .previousCourse,
             .courseTab1, .courseTab2, .courseTab3, .courseTab4: .go
        case .previousTab, .nextTab, .previousTabAlternate, .nextTabAlternate, .fileTab1, .fileTab2, .fileTab3, .fileTab4, .fileTab5, .fileTab6, .fileTab7,
             .fileTab8, .lastFileTab: .window
        case .calendarDay, .calendarWeek, .calendarMonth, .previousPeriod, .nextPeriod: .calendar
        case .newMessage: .messages
        }
    }

    /// The name in the menu, or on the control the shortcut belongs to. The course tabs are named for the interface
    /// that shows them.
    func title(redesigned: Bool = true) -> String {
        switch self {
        case .newTab: String(localized: "New Tab")
        case .reopenClosedTab: String(localized: "Reopen Closed Tab")
        case .closeTab: String(localized: "Close Tab")
        case .find: String(localized: "Find…")
        case .findNext: String(localized: "Find Next")
        case .findPrevious: String(localized: "Find Previous")
        case .refresh: String(localized: "Refresh")
        case .toggleSidebar: String(localized: "Show or Hide Sidebar")
        case .expandReader: String(localized: "Expand Reader")
        case .showReaderControls: String(localized: "Show Reader Controls")
        case .focusMode: String(localized: "Enter Focus Mode")
        case .zoomIn: String(localized: "Zoom In")
        case .zoomOut: String(localized: "Zoom Out")
        case .zoomToFit: String(localized: "Zoom to Fit")
        case .back: String(localized: "Back")
        case .forward: String(localized: "Forward")
        case .search: String(localized: "Search…")
        case .goToPage: String(localized: "Go to Page…")
        case .home: String(localized: "Home")
        case .assignments: String(localized: "Assignments")
        case .calendar: String(localized: "Calendar")
        case .messages: String(localized: "Messages")
        case .nextCourse: String(localized: "Next Course")
        case .previousCourse: String(localized: "Previous Course")
        case .courseTab1, .courseTab2, .courseTab3, .courseTab4: Self.courseTabTitle(position: courseTabPosition ?? 0, redesigned: redesigned)
        case .previousTab: String(localized: "Show Previous Tab")
        case .nextTab: String(localized: "Show Next Tab")
        case .previousTabAlternate: String(localized: "Show Previous Tab (Alternate)")
        case .nextTabAlternate: String(localized: "Show Next Tab (Alternate)")
        case .fileTab1, .fileTab2, .fileTab3, .fileTab4, .fileTab5, .fileTab6, .fileTab7, .fileTab8:
            String(localized: "Show Tab \(fileTabPosition ?? 1)")
        case .lastFileTab: String(localized: "Show Last Tab")
        case .calendarDay: String(localized: "Day")
        case .calendarWeek: String(localized: "Week")
        case .calendarMonth: String(localized: "Month")
        case .previousPeriod: String(localized: "Previous Day, Week or Month")
        case .nextPeriod: String(localized: "Next Day, Week or Month")
        case .newMessage: String(localized: "New Message")
        }
    }

    /// Whether the interface in use has this command at all. The pane lists only what the menus and screens show.
    func isAvailable(redesigned: Bool) -> Bool {
        switch self {
        case .showReaderControls, .focusMode: redesigned
        default: true
        }
    }

    /// "Go ▸ Plans": the name a clash message gives.
    func qualifiedTitle(redesigned: Bool = true) -> String { "\(group.title) ▸ \(title(redesigned: redesigned))" }

    var contexts: Set<ShortcutContext> {
        switch self {
        case .courseTab1, .courseTab2, .courseTab3, .courseTab4: [.course]
        case .calendarDay, .calendarWeek, .calendarMonth: [.calendar]
        case .previousPeriod, .nextPeriod: [.home, .calendar]
        case .newMessage: [.messages]
        default: [.anywhere]
        }
    }

    /// The shortcut a fresh install has: what the menus showed before the pane existed, except that ⌘1 to ⌘9 now
    /// pick the open file's tabs and the course tabs moved to ⌃⌘1 to ⌃⌘4 (owner, 10 Dec 2026).
    var defaultBinding: ShortcutBinding? {
        typealias B = ShortcutBinding
        switch self {
        case .newTab: return B("t", [.command])
        case .reopenClosedTab: return B("t", [.command, .shift])
        case .closeTab: return B("w", [.command])
        case .find: return B("f", [.command])
        case .findNext: return B("g", [.command])
        case .findPrevious: return B("g", [.command, .shift])
        case .refresh: return B("r", [.command])
        case .toggleSidebar: return B("s", [.control, .command])
        case .expandReader: return B("f", [.shift, .command])
        case .showReaderControls: return B("r", [.control, .command])
        case .focusMode: return B("t", [.option, .command])
        case .zoomIn: return B("+", [.command])
        case .zoomOut: return B("-", [.command])
        // ⌘0 and ⌘9, the usual keys, are Home and the last tab.
        case .zoomToFit: return nil
        // As in Preview.
        case .goToPage: return B("g", [.command, .option])
        case .back: return B("[", [.command])
        case .forward: return B("]", [.command])
        case .search: return B("k", [.command])
        case .home: return B("0", [.command])
        case .assignments: return B("0", [.command, .shift])
        case .calendar: return B("0", [.command, .option])
        case .messages: return B("0", [.command, .control])
        case .nextCourse: return B(.down, [.command, .option])
        case .previousCourse: return B(.up, [.command, .option])
        case .courseTab1, .courseTab2, .courseTab3, .courseTab4:
            return B(String(courseTabPosition ?? 1), [.control, .command])
        case .previousTab: return B("[", [.command, .shift])
        case .nextTab: return B("]", [.command, .shift])
        // The second pair browsers accept. A menu item holds one key, so each has its own command.
        case .previousTabAlternate: return B(.tab, [.control, .shift])
        case .nextTabAlternate: return B(.tab, [.control])
        case .fileTab1, .fileTab2, .fileTab3, .fileTab4, .fileTab5, .fileTab6, .fileTab7, .fileTab8:
            return B(String(fileTabPosition ?? 1), [.command])
        case .lastFileTab: return B("9", [.command])
        case .calendarDay: return B("1", [.control, .command])
        case .calendarWeek: return B("2", [.control, .command])
        case .calendarMonth: return B("3", [.control, .command])
        case .previousPeriod: return B(.left, [.command])
        case .nextPeriod: return B(.right, [.command])
        case .newMessage: return B("n", [.command])
        }
    }

    /// 1 to 4 for the course tab commands.
    var courseTabPosition: Int? {
        switch self {
        case .courseTab1: 1
        case .courseTab2: 2
        case .courseTab3: 3
        case .courseTab4: 4
        default: nil
        }
    }

    /// 1 to 8 for the numbered file tab commands.
    var fileTabPosition: Int? {
        switch self {
        case .fileTab1: 1
        case .fileTab2: 2
        case .fileTab3: 3
        case .fileTab4: 4
        case .fileTab5: 5
        case .fileTab6: 6
        case .fileTab7: 7
        case .fileTab8: 8
        default: nil
        }
    }

    static func courseTab(position: Int) -> ShortcutCommand? {
        [.courseTab1, .courseTab2, .courseTab3, .courseTab4][safe: position - 1]
    }

    static func fileTab(position: Int) -> ShortcutCommand? {
        [.fileTab1, .fileTab2, .fileTab3, .fileTab4, .fileTab5, .fileTab6, .fileTab7, .fileTab8][safe: position - 1]
    }

    /// The course tabs ⌃⌘1…⌃⌘4 reach, by position, in the head the person sees.
    private static func courseTabTitle(position: Int, redesigned: Bool) -> String {
        let tabs: [CourseTab] = redesigned
            ? CourseTab.redesigned
            : CourseTab.allCases.filter { $0 != .participants && $0 != .grades }
        guard let tab = tabs[safe: position - 1] else { return String(localized: "Course Tab \(position)") }
        return redesigned ? tab.redesignedTitle : tab.title
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// A key Laer answers in one place only, such as Esc closing a panel. It appears in the Keyboard pane so the list is
/// complete, and it cannot be changed.
struct FixedShortcut: Hashable, Identifiable, Sendable {
    let id: String
    let group: ShortcutGroup
    let title: String
    let keys: String
    /// Set where Laer keeps the exact shortcut for itself, so no command can take it.
    var reserved: ShortcutBinding?

    /// The keys as VoiceOver should say them: "Command 1 to Command 6", "Up Arrow, Down Arrow".
    var spokenKeys: String {
        let words: [Character: String] = [
            "⌘": "Command", "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⎋": "Escape", "↩": "Return",
            "⌫": "Delete", "⌦": "Forward Delete", "⇞": "Page Up", "⇟": "Page Down",
            "↑": "Up Arrow", "↓": "Down Arrow", "←": "Left Arrow", "→": "Right Arrow",
        ]
        func say(_ chord: Substring) -> String {
            // Glyphs become words; a run of letters or digits ("Space", "T", "1") stays as it is.
            var parts: [String] = []
            var plain = ""
            for character in chord {
                if let word = words[character] {
                    if !plain.isEmpty { parts.append(plain); plain = "" }
                    parts.append(NSLocalizedString(word, comment: "Spoken key name"))
                } else {
                    plain.append(character)
                }
            }
            if !plain.isEmpty { parts.append(plain) }
            return parts.joined(separator: " ")
        }
        return keys.split(whereSeparator: \.isWhitespace).map { token in
            token.split(separator: "–").map(say).joined(separator: " " + String(localized: "to") + " ")
        }.joined(separator: ", ")
    }

    /// Every key Laer handles in a single place, taken from the screens that handle them.
    static var all: [FixedShortcut] {
        [
            FixedShortcut(id: "palette.kind", group: .search, title: String(localized: "Show a kind of result"), keys: "⌘1–⌘6"),
            FixedShortcut(id: "palette.move", group: .search, title: String(localized: "Move between results"), keys: "↑ ↓"),
            FixedShortcut(id: "palette.close", group: .search, title: String(localized: "Close Search"), keys: "⎋"),
            FixedShortcut(id: "palette.token", group: .search, title: String(localized: "Remove the course filter"), keys: "⌫"),
            FixedShortcut(id: "reader.focusExit", group: .reader, title: String(localized: "Close Find, then leave Focus Mode"), keys: "⎋"),
            FixedShortcut(id: "reader.findClose", group: .reader, title: String(localized: "Close Find"), keys: "⎋"),
            FixedShortcut(id: "home.today", group: .home, title: String(localized: "Go to Today"), keys: "T"),
            FixedShortcut(id: "home.move", group: .home, title: String(localized: "Move in a list"), keys: "↑ ↓"),
            FixedShortcut(id: "home.stack", group: .home, title: String(localized: "Expand or collapse a stack"), keys: "← →"),
            FixedShortcut(id: "home.open", group: .home, title: String(localized: "Open the selected item"), keys: "↩  Space"),
            FixedShortcut(id: "home.settle", group: .home, title: String(localized: "Clear the selected notification"), keys: "⌫  ⌦"),
            FixedShortcut(id: "home.undo", group: .home, title: String(localized: "Undo clearing a notification"), keys: "Z"),
            FixedShortcut(id: "calendar.period", group: .calendar, title: String(localized: "Previous or next period"), keys: "⇞  ⇟"),
            FixedShortcut(id: "calendar.details", group: .calendar, title: String(localized: "Show an event's details"), keys: "⇧↩"),
            FixedShortcut(id: "calendar.clear", group: .calendar, title: String(localized: "Clear the selected event"), keys: "⎋"),
            FixedShortcut(id: "course.search", group: .course, title: String(localized: "Clear the search and leave it"), keys: "⎋"),
            FixedShortcut(id: "course.overview", group: .course, title: String(localized: "Close the plan overview"), keys: "⎋"),
            FixedShortcut(id: "messages.send", group: .messages, title: String(localized: "Send the message"), keys: "↩"),
            FixedShortcut(id: "messages.newLine", group: .messages, title: String(localized: "Start a new line in a message"), keys: "⌘↩  ⇧↩",
                          reserved: ShortcutBinding(.return, [.command])),
            FixedShortcut(id: "dialog.default", group: .general, title: String(localized: "Confirm in a dialog"), keys: "↩"),
            FixedShortcut(id: "dialog.cancel", group: .general, title: String(localized: "Cancel a dialog or panel"), keys: "⎋"),
            FixedShortcut(id: "settings.panes", group: .general, title: String(localized: "Switch Settings sections"), keys: "← →"),
        ]
    }
}
