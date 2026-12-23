// The one icon set: SF Symbols. Outline at rest; fill only for active/on states (selected icons,
// pin.fill, star.fill, checkmark.circle.fill for saved, folder.fill for Finder folders, and filled
// warning/error glyphs). Views name icons through `Symbol`, never a string literal, so the same
// action has the same icon everywhere. Symbols or effects requiring macOS 15+ sit behind
// `#available` here.

import SwiftUI

enum Symbol {
    // Actions
    static let close = "xmark"
    static let clearField = "xmark.circle.fill"
    static let refresh = "arrow.clockwise"
    static let refreshFailed = "exclamationmark.arrow.circlepath"
    static let settings = "gearshape"
    static let settingsFilled = "gearshape.fill"
    static let keyboard = "keyboard"
    static let keyboardFilled = "keyboard.fill"
    /// Reset a shortcut to its default.
    static let resetShortcut = "arrow.counterclockwise"
    static let search = "magnifyingglass"
    static let save = "arrow.down.circle"
    static let stop = "stop.circle"
    static let open = "arrow.up.forward.square"
    /// Leaving Laer for the website, next to its words (`WebsiteLink`).
    static let website = "arrow.up.forward"
    static let showInFinder = "folder"
    static var copy: String {
        if #available(macOS 15, *) { "document.on.document" } else { "doc.on.doc" }
    }
    /// Reader page appearance (View and the reader's ⋯ menu): follow the app, dark pages, light pages.
    static let appearanceMatch = "circle.lefthalf.filled"
    static let appearanceDark = "moon"
    static let appearanceLight = "sun.max"
    static let hide = "eye.slash"
    static let unhide = "eye"
    static let back = "chevron.backward"
    static let forward = "chevron.forward"
    static let disclosure = "chevron.forward"
    static let arrowForward = "arrow.forward"
    static let returnKey = "return.left"
    static let actions = "ellipsis"
    static let trash = "trash"
    static let attach = "paperclip"
    static let add = "plus"
    static let send = "arrow.up"
    static let moveUp = "arrow.up"
    static let reorder = "line.3.horizontal"
    static let compose = "square.and.pencil"
    static let star = "star"
    static let starFilled = "star.fill"
    static let comment = "text.bubble"
    static let comments = "bubble.left"
    static let home = "house"
    static let homeFilled = "house.fill"
    static let sidebar = "sidebar.left"
    static let courses = "books.vertical"
    static let coursesFilled = "books.vertical.fill"
    static let expand = "chevron.down"
    static let collapse = "chevron.up"
    static let readerExpand = "arrow.up.left.and.arrow.down.right"
    static let readerContract = "arrow.down.right.and.arrow.up.left"
    /// Focus mode: the file fills the window, as Preview with its toolbar hidden.
    static let readerFocus = "eyeglasses"
    static let archive = "archivebox"
    static let archiveFilled = "archivebox.fill"
    static let grades = "chart.bar"
    static let gradesFilled = "chart.bar.fill"
    static let pin = "pin"
    static let pinFilled = "pin.fill"
    static let unpin = "pin.slash"
    static let moveDrawerLeft = "arrow.left.to.line"
    static let moveDrawerRight = "arrow.right.to.line"
    /// Plans' pin beside a plan title: a round badge reads as a button and sits on the title's line better
    /// than the bare slanted pin (owner, 8 Dec 2026: "very ugly icon").
    static let planPin = "pin.circle"
    static let planPinned = "pin.circle.fill"
    static let planDone = "checkmark.circle.fill"
    static let planNotDone = "checkmark.circle"
    /// From a plan found by searching to where it sits in the course.
    static let showInCourse = "arrow.right.circle"
    static let lecture = "clock"
    static let edit = "pencil"
    static let markup = "pencil.tip.crop.circle"
    static let highlight = "highlighter"
    static let erase = "eraser"
    static let undo = "arrow.uturn.backward"
    static let export = "square.and.arrow.up"
    static let pointer = "text.cursor"
    static let exam = "graduationcap"
    static let swap = "arrow.left.arrow.right"
    static let resetRotation = "arrow.counterclockwise"
    static let checkmark = "checkmark"
    static let swatch = "circle.fill"
    static let filter = "line.3.horizontal.decrease.circle"
    static let filterFilled = "line.3.horizontal.decrease.circle.fill"
    static let sort = "arrow.up.arrow.down"
    /// The plan overview: one line per plan, nested under its topic.
    static let overview = "list.bullet.indent"

    // Things
    static let course = "book.closed"
    static let update = "bell"
    static let updateFilled = "bell.fill"
    static var material: String {
        if #available(macOS 15, *) { "document" } else { "doc" }
    }
    static var materialFilled: String {
        if #available(macOS 15, *) { "document.fill" } else { "doc.fill" }
    }
    static var pdf: String {
        if #available(macOS 15, *) { "richtext.page" } else { "doc.richtext" }
    }
    static var document: String {
        if #available(macOS 15, *) { "text.document" } else { "doc.text" }
    }
    static var page: String {
        if #available(macOS 15, *) { "text.page" } else { "doc.plaintext" }
    }
    static let slides = "play.rectangle.on.rectangle"
    static let sheet = "tablecells"
    static let video = "play.rectangle"
    static let folder = "folder"
    static let folderFilled = "folder.fill"
    static let link = "link"
    static let schoolLinks = "globe"
    static let task = "checklist"
    static let homework = "checkmark.square"
    static let message = "message"
    static let messageFilled = "message.fill"
    static let plans = "list.bullet.rectangle.portrait"
    static let plansFilled = "list.bullet.rectangle.portrait.fill"
    static let plan = "calendar"
    static let calendarDay = "calendar.day.timeline.leading"
    static let calendarWeek = "rectangle.split.3x1"
    static let calendarMonth = "calendar"
    static let account = "person.crop.circle"
    static let accountFilled = "person.crop.circle.fill"
    static let person = "person"
    static let personFilled = "person.fill"
    static let people = "person.2"
    static let room = "mappin.and.ellipse"
    static let sparkles = "sparkles"
    static let tray = "tray"
    static let trayFilled = "tray.fill"
    static let institution = "building.columns"
    static let recognizedText = "text.viewfinder"
    static let offline = "icloud.slash"
    static let directoryOffline = "wifi.slash"
    static let warning = "exclamationmark.triangle.fill"
    static let error = "exclamationmark.circle.fill"
    static let saved = "checkmark.circle.fill"
    static let savedOutline = "checkmark.circle"
    static let unchecked = "circle"
    /// Sign-in finished, before Home takes over.
    static let signedIn = "checkmark.circle.fill"
    static let brief = "list.bullet.rectangle"
    /// Calendar's list of what is due.
    static let agenda = "list.bullet"
    static let appUpdate = "arrow.down.to.line.circle"
    static let rotate = "rotate.right"
    static let newTab = add
    static let announcements = "megaphone"
    static let announcementsFilled = "megaphone.fill"
    static let photo = "photo"
    static let secure = "lock"

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "tif", "tiff", "webp", "svg",
    ]

    /// One symbol per file kind, extending `NewCourseFileKind`.
    static func file(for kind: NewCourseFileKind) -> String {
        switch kind {
        case .folder: folderFilled
        case .link: link
        case .slides: slides
        case .sheet: sheet
        case .video: video
        case .pdf: pdf
        case .document: document
        case .page: page
        case .other: material
        }
    }

    /// One symbol per file name, folder or link, so every screen uses the same file-kind icon map.
    static func file(fileName: String, isFolder: Bool = false, isLink: Bool = false) -> String {
        if isFolder { return folderFilled }
        if isLink { return link }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext.isEmpty { return material }
        if imageExtensions.contains(ext) { return photo }
        return file(for: NewCourseFileKind(fileName: fileName))
    }

    /// One symbol per file extension, so a PDF looks the same in Home, Plans, Files, Search and the viewer.
    static func file(extension ext: String?) -> String {
        let trimmed = (ext ?? "").lowercased()
        if trimmed.isEmpty { return material }
        if imageExtensions.contains(trimmed) { return photo }
        return file(for: NewCourseFileKind(fileName: "file.\(trimmed)"))
    }

    /// Icons a person can give their own links.
    static let linkChoices = [
        "globe", "envelope", "graduationcap", "key", "person.crop.circle", "calendar",
        "doc.text", "book.closed", "building.columns", "video", "link",
    ]

    /// A first guess from a link's name and address; the person can pick another.
    static func linkIcon(title: String, address: String) -> String {
        let text = "\(title) \(address)".lowercased()
        let rules: [([String], String)] = [
            (["mail", "outlook", "gmail"], "envelope"),
            (["exam", "eksam", "prøve"], "graduationcap"),
            (["sso", "login", "sign in", "signin", "auth"], "key"),
            (["calendar", "kalender", "skema", "schedule", "timetable"], "calendar"),
            (["zoom", "teams", "meet"], "video"),
            (["library", "bibliotek"], "book.closed"),
        ]
        return rules.first { $0.0.contains { text.contains($0) } }?.1 ?? "globe"
    }
    /// What each of `linkChoices` is called in the icon menu, so no symbol name shows on screen.
    static func linkChoiceName(_ symbol: String) -> String {
        switch symbol {
        case "globe": String(localized: "Website")
        case "envelope": String(localized: "Mail")
        case "graduationcap": String(localized: "Exam")
        case "key": String(localized: "Sign in")
        case "person.crop.circle": String(localized: "Account")
        case "calendar": String(localized: "Calendar")
        case "doc.text": String(localized: "Document")
        case "book.closed": String(localized: "Library")
        case "building.columns": String(localized: "Institution")
        case "video": String(localized: "Video call")
        default: String(localized: "Link")
        }
    }
}

extension View {
    /// Rotates a symbol once when `value` changes on macOS 15+, suppressed under Reduce Motion.
    @ViewBuilder
    func symbolRotateEffect<Value: Equatable>(value: Value, reduceMotion: Bool) -> some View {
        if #available(macOS 15, *), !reduceMotion {
            symbolEffect(.rotate, value: value)
        } else {
            self
        }
    }
}
