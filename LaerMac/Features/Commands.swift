import AppKit
import LaerCore
import SwiftUI

/// Places the shared menu content in the native menu bar.
struct LaerCommands: Commands {
    var content: LaerCommandContent

    var body: some Commands {
        CommandGroup(replacing: .newItem) { content.newItem }
        // The one ⌘W item. Beside the system Close, Close Tab lost its shortcut and ⌘W closed the window.
        CommandGroup(replacing: .saveItem) { content.closeItem }
        CommandGroup(before: .windowArrangement) { content.windowArrangement }
        CommandGroup(after: .textEditing) { content.readerFindMenu }
        CommandGroup(after: .toolbar) { content.toolbar }
        CommandMenu("Go") { content.go }
        CommandGroup(after: .appSettings) { content.appSettings }
        CommandGroup(after: .appInfo) { content.updates }
        #if DEBUG
        if SemesterCopy.student == nil { CommandMenu("Debug") { content.debug } }
        #endif
    }
}

/// The same button and toggle builders also run in an offscreen view with installed dynamic properties.
@MainActor
struct LaerCommandContent: DynamicProperty {
    let model: AppModel
    let updater: Updater
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.checkForUpdate) private var checkForUpdate
    @FocusedValue(\.courseTab) private var courseTab
    @FocusedValue(\.refreshCurrent) private var refreshCurrent
    @FocusedValue(\.openPalette) private var openPalette
    @FocusedValue(\.sidebar) private var sidebar
    @FocusedValue(\.history) private var history
    @FocusedValue(\.fileTabs) private var fileTabs
    @FocusedValue(\.readerFind) private var readerFind
    @FocusedValue(\.pageFind) private var pageFind
    @FocusedValue(\.readerPage) private var readerPage
    @AppStorage(LaerScenePreferences.showsMenuBarKey) private var showsMenuBarExtra = true
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    @AppStorage(ReaderPageAppearance.key) private var pageAppearance = ReaderPageAppearance.matchAppearance

    #if DEBUG
    /// Debug builds only: try each welcome version on the running app, without a rebuild
    /// or a reset of data or sign-in.
    @ViewBuilder var debug: some View {
        Menu("Onboarding Preview") {
            ForEach(Array(Onboarding.welcomeNames.enumerated()), id: \.offset) { index, name in
                Button("New user \(index + 1): \(name)") { model.previewOnboarding(.welcome(index + 1)) }
            }
            Divider()
            Button("Reset Seen State") { model.resetOnboardingSeen() }
        }
        .disabled(!model.hasVerifiedIdentity)
    }
    #endif

    @ViewBuilder var newItem: some View {
        Button(ShortcutCommand.newTab.title()) { inWindow { model.reader.openNewTab() } }
            .shortcut(.newTab, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(ShortcutCommand.reopenClosedTab.title()) { inWindow { model.reader.reopenClosedTab() } }
            .shortcut(.reopenClosedTab, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || !model.reader.canReopenClosedTab)
    }

    /// ⌘W closes the showing tab in the main window, and otherwise the front window (Settings, or the
    /// main window with no tab).
    @ViewBuilder var closeItem: some View {
        Button(closesTab ? "Close Tab" : "Close") {
            if let fileTabs {
                fileTabs.actions.close()
            } else if Self.mainWindowIsKey, let item = model.reader.item {
                model.reader.closeTab(item)
            } else {
                (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil)
            }
        }
        .shortcut(.closeTab, in: model.shortcuts)
        // Close Window is ⇧⌘W in every tabbed Mac app (Safari, Finder). It stays when ⌘W closes the window anyway.
        Button("Close Window") { (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil) }
            .keyboardShortcut("w", modifiers: [.command, .shift])
    }

    /// Brings the window forward to show what a command did there: it may be closed, or behind Settings.
    private func inWindow(_ change: () -> Void) {
        change()
        if !Self.mainWindowIsKey { openWindow(id: "main") }
    }

    private var closesTab: Bool { fileTabs != nil || (Self.mainWindowIsKey && model.reader.item != nil) }

    /// SwiftUI names the window of `Window("Laer", id: "main")` after its id.
    private static var mainWindowIsKey: Bool {
        NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true
    }

    @ViewBuilder var windowArrangement: some View {
        // Shift-⌘-[ and ], beside Back and Forward on ⌘[ and ].
        Button(ShortcutCommand.previousTab.title()) { fileTabs?.actions.previous() }
            .shortcut(.previousTab, in: model.shortcuts)
            .disabled(fileTabs?.availability != true)
        Button(ShortcutCommand.nextTab.title()) { fileTabs?.actions.next() }
            .shortcut(.nextTab, in: model.shortcuts)
            .disabled(fileTabs?.availability != true)
        Divider()
        // ⌘1 to ⌘8 show the open tab at that place and ⌘9 the last one, in the normal reader, maximised and in
        // focus mode alike. A tab that is not open has no item, so its number does nothing.
        if !model.reader.tabs.isEmpty {
            ForEach(Array(model.reader.tabs.prefix(Self.numberedTabLimit).enumerated()), id: \.element.id) { index, item in
                let number = index + 1
                Toggle(item.title, isOn: Binding(
                    get: { model.reader.item?.id == item.id },
                    set: { _ in fileTabs?.actions.show(number) }
                ))
                .shortcut(ShortcutCommand.fileTab(position: number) ?? .lastFileTab, in: model.shortcuts)
                .disabled(!canShowNumberedTab)
            }
            Button(ShortcutCommand.lastFileTab.title()) { fileTabs?.actions.show(ReaderTabs.lastTabNumber) }
                .shortcut(.lastFileTab, in: model.shortcuts)
                .disabled(!canShowNumberedTab)
            Divider()
        }
    }

    static let numberedTabLimit = 8

    /// The open search palette uses ⌘1 to ⌘6 for its own tabs, so the numbered file tabs step aside, as the
    /// course tabs do.
    private var canShowNumberedTab: Bool { fileTabs != nil && !model.navigation.isPaletteOpen }

    /// Find stays in the Edit menu with no document and dims, as menu items do when they do not apply. Dimmed, it
    /// gives up its keys: a disabled menu item still takes its key, and ⌘F is also the Plans and Home search field's.
    @ViewBuilder var readerFindMenu: some View {
        // With a course page and the side reader both offering Find, the pane last clicked or focused owns it.
        // The actions pick again when run, as the owner can change after the menu was last built.
        let (reader, page) = (readerFind, pageFind)
        let current = { FindPaneTracker.shared.pick(reader: reader, page: page) }
        let readerFind = current()
        let canStep = reader?.availability == true || page?.availability == true
        Menu("Find") {
            Button(ShortcutCommand.find.title()) { current()?.actions.open() }
                .keyboardShortcut(readerFind == nil ? nil : model.shortcuts.keyboardShortcut(for: .find))
                .disabled(readerFind == nil)
            Button(ShortcutCommand.findNext.title()) { current()?.actions.step(.next) }
                .keyboardShortcut(canStep ? model.shortcuts.keyboardShortcut(for: .findNext) : nil)
                .disabled(!canStep)
            Button(ShortcutCommand.findPrevious.title()) { current()?.actions.step(.previous) }
                .keyboardShortcut(canStep ? model.shortcuts.keyboardShortcut(for: .findPrevious) : nil)
                .disabled(!canStep)
        }
    }

    @ViewBuilder var toolbar: some View {
        Button(ShortcutCommand.refresh.title()) {
            let current = refreshCurrent
            Task {
                await model.refreshAll()
                await current?.actions()
            }
        }
            .shortcut(.refresh, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(sidebar?.availability == true ? "Hide Sidebar" : "Show Sidebar") { sidebar?.actions() }
            .shortcut(.toggleSidebar, in: model.shortcuts)
            .disabled(sidebar == nil)
        Button(model.reader.isFull ? "Restore Split View" : "Expand Reader") {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.reader.isFull.toggle() }
        }
        .shortcut(.expandReader, in: model.shortcuts)
        // With no file open, or in focus mode, which hides the split, there is nothing to expand or restore.
        .disabled(model.reader.item == nil || model.reader.isFocused)
        // Named for what it does next, like Expand Reader and Focus Mode beside it.
        Button(showsReaderControls ? "Hide Reader Controls" : ShortcutCommand.showReaderControls.title()) { showsReaderControls.toggle() }
            .shortcut(.showReaderControls, in: model.shortcuts)
        // ⌥⌘T, as Preview's Hide Toolbar.
        Button(model.reader.isFocused ? "Exit Focus Mode" : "Enter Focus Mode") { model.reader.toggleFocus() }
            .shortcut(.focusMode, in: model.shortcuts)
            .disabled(!model.reader.isFocused && !model.reader.canFocus)
        Divider()
        Group {
            Button(ShortcutCommand.zoomIn.title()) { readerPage?.actions.zoom(.larger) }
                .shortcut(.zoomIn, in: model.shortcuts)
            Button(ShortcutCommand.zoomOut.title()) { readerPage?.actions.zoom(.smaller) }
                .shortcut(.zoomOut, in: model.shortcuts)
            Button(ShortcutCommand.zoomToFit.title()) { readerPage?.actions.zoom(.fit) }
                .shortcut(.zoomToFit, in: model.shortcuts)
        }
        .disabled(readerPage == nil)
        Divider()
        Picker("PDF Page Appearance", selection: $pageAppearance) {
            ForEach(ReaderPageAppearance.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .pickerStyle(.inline)
        Divider()
    }

    @ViewBuilder var go: some View {
        Button(ShortcutCommand.back.title()) { history?.actions.back() }
            .shortcut(.back, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || history?.availability.canGoBack != true)
        Button(ShortcutCommand.forward.title()) { history?.actions.forward() }
            .shortcut(.forward, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || history?.availability.canGoForward != true)
        Divider()
        Button(ShortcutCommand.search.title()) { openPalette?.actions() }
            .shortcut(.search, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || openPalette == nil)
        Button(ShortcutCommand.goToPage.title()) { readerPage?.actions.goToPage() }
            .shortcut(.goToPage, in: model.shortcuts)
            .disabled(readerPage == nil)
        Divider()
        Button(ShortcutCommand.home.title()) { inWindow { model.navigation.show(.home) } }
            .shortcut(.home, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(ShortcutCommand.assignments.title()) { inWindow { model.navigation.show(.upcoming) } }
            .shortcut(.assignments, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(ShortcutCommand.calendar.title()) { inWindow { model.navigation.show(.calendar) } }
            .shortcut(.calendar, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(ShortcutCommand.messages.title()) { inWindow { model.navigation.show(.messages) } }
            .shortcut(.messages, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity)
        Button(ShortcutCommand.nextCourse.title()) { inWindow { model.navigation.moveCourse(by: 1) } }
            .shortcut(.nextCourse, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || (model.account?.courses.all ?? []).isEmpty || model.navigation.courseDestination(by: 1) == nil)
        Button(ShortcutCommand.previousCourse.title()) { inWindow { model.navigation.moveCourse(by: -1) } }
            .shortcut(.previousCourse, in: model.shortcuts)
            .disabled(!model.hasVerifiedIdentity || (model.account?.courses.all ?? []).isEmpty || model.navigation.courseDestination(by: -1) == nil)
        Divider()
        ForEach(Array(model.navigation.menuCourseTabs().enumerated()), id: \.element.tab) { index, item in
            let tab = item.tab
            Button(item.title) { courseTab?.actions(tab) }
                // ⌃⌘1 to ⌃⌘4; ⌘1 to ⌘9 belong to the open file's tabs.
                .keyboardShortcut(ShortcutCommand.courseTab(position: index + 1).flatMap(model.shortcuts.keyboardShortcut(for:)))
                .disabled(courseTab == nil)
        }
    }

    @ViewBuilder var appSettings: some View {
        Toggle("Show Laer in Menu Bar", isOn: $showsMenuBarExtra)
        // Shown only where Apple's on-device model can run. Off until the person turns it on (decision 0014).
        if model.briefs.isAvailable {
            Toggle("Make Lecture Briefs on This Mac", isOn: Binding(
                get: { model.briefs.isEnabled },
                set: { enabled in Task { await model.setOnDeviceBriefs(enabled) } }
            ))
        }
        Divider()
        Button("Sign Out") {
            Task { await model.signOut() }
        }
        .disabled(!model.hasVerifiedIdentity)
        // The question is asked in the window, which may be closed. While one is up, both wait: macOS takes both questions
        // away when one is chosen over the other.
        Button("Sign Out and Remove Local Data…") {
            openWindow(id: "main")
            model.accountQuestion = .localData
        }
        .disabled(!model.hasVerifiedIdentity || model.accountQuestion != nil)
        // Signed in, it asks first, as Settings does; the ellipsis says so (owner, 16 Dec 2026).
        Button("Change Institution…") {
            openWindow(id: "main")
            if SettingsAccountAction(state: model.authState, hasInstitution: true) == .signOut { model.accountQuestion = .institution }
            else { Task { await model.changeInstitution() } }
        }
        .disabled(model.site == nil || model.accountQuestion != nil)
    }

    var updates: some View {
        Button("Check for Updates…") {
            if let checkForUpdate {
                checkForUpdate.actions()
            } else if model.hasVerifiedIdentity {
                inWindow { updater.checkAndAnswer() }
            } else {
                // Signed out, the window has no sidebar to answer in.
                updater.checkNow()
            }
        }
        .disabled(updater.isBusy || !updater.canCheck)
    }
}

extension AppModel.Selection {
    /// Rail then sidebar order, for keyboard movement. Assignments is only in the Go menu.
    static func sidebarOrder(courses: [Course]) -> [AppModel.Selection] {
        [.home, .calendar, .messages] + courses.map { .course($0.courseId) }
    }
}
