import LaerCore
import SwiftUI

/// Places the shared menu content in the native menu bar.
struct LaerCommands: Commands {
    var content: LaerCommandContent

    var body: some Commands {
        CommandGroup(replacing: .newItem) { content.newItem }
        CommandGroup(before: .windowArrangement) { content.windowArrangement }
        CommandGroup(after: .toolbar) { content.toolbar }
        CommandMenu("Go") { content.go }
        CommandGroup(after: .appSettings) { content.appSettings }
        CommandGroup(after: .appInfo) { content.updates }
    }
}

/// The same button and toggle builders also run in an offscreen view with installed dynamic properties.
@MainActor
struct LaerCommandContent: DynamicProperty {
    let model: AppModel
    let updater: Updater
    @FocusedValue(\.courseTab) private var courseTab
    @FocusedValue(\.refreshCurrent) private var refreshCurrent
    @FocusedValue(\.openPalette) private var openPalette
    @FocusedValue(\.history) private var history
    @FocusedValue(\.fileTabs) private var fileTabs
    @AppStorage(LaerScenePreferences.showsMenuBarKey) private var showsMenuBarExtra = true

    @ViewBuilder var newItem: some View {
        Button("New Tab") { model.openNewTab() }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!isReady)
        // Only while a tab shows, so otherwise ⌘W reaches the window's own Close.
        if let fileTabs {
            Button("Close Tab") { fileTabs.actions.close() }
                .keyboardShortcut("w", modifiers: .command)
        }
    }

    @ViewBuilder var windowArrangement: some View {
        // Shift-⌘-[ and ], beside Back and Forward on ⌘[ and ].
        Button("Show Previous Tab") { fileTabs?.actions.previous() }
            .keyboardShortcut("{", modifiers: .command)
            .disabled(fileTabs?.availability != true)
        Button("Show Next Tab") { fileTabs?.actions.next() }
            .keyboardShortcut("}", modifiers: .command)
            .disabled(fileTabs?.availability != true)
        Divider()
    }

    @ViewBuilder var toolbar: some View {
        Button("Refresh") {
            let current = refreshCurrent
            Task {
                await model.refreshAll()
                await current?.actions()
            }
        }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!isReady)
        Divider()
    }

    @ViewBuilder var go: some View {
        Button("Back") { history?.actions.back() }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!isReady || history?.availability.canGoBack != true)
        Button("Forward") { history?.actions.forward() }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!isReady || history?.availability.canGoForward != true)
        Divider()
        Button("Search…") { openPalette?.actions() }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!isReady || openPalette == nil)
        Divider()
        Button("Home") { model.navigation.show(.home) }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(!isReady)
        Button("Assignments") { model.navigation.show(.upcoming) }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            .disabled(!isReady)
        if ParityGate.personalCalendar {
            Button("Calendar") { model.navigation.show(.calendar) }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(!isReady)
        }
        if ParityGate.messages {
            Button("Messages") { model.navigation.show(.messages) }
                .keyboardShortcut("0", modifiers: [.command, .control])
                .disabled(!isReady)
        }
        Button("Next course") { model.navigation.moveCourse(by: 1) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!isReady || model.courses.isEmpty)
        Button("Previous course") { model.navigation.moveCourse(by: -1) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(!isReady || model.courses.isEmpty)
        Divider()
        ForEach(Array(model.navigation.availableCourseTabs().enumerated()), id: \.element) { index, tab in
            Button(tab.title) { courseTab?.actions(tab) }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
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
        Button("Sign out") {
            Task { await model.signOut() }
        }
        .disabled(!isReady)
        Button("Sign out and remove local data") { model.confirmsRemovingLocalData = true }
            .disabled(!isReady)
        Button("Change institution") { Task { await model.changeInstitution() } }
            .disabled(model.site == nil)
    }

    var updates: some View {
        Button("Check for Updates…") { updater.checkNow() }
            .disabled(updater.isBusy || !updater.canCheck)
    }

    private var isReady: Bool {
        if case .ready = model.authState { return true }
        return false
    }
}

extension AppModel.Selection {
    /// Rail then sidebar order, for keyboard movement.
    static func sidebarOrder(courses: [Course]) -> [AppModel.Selection] {
        var order: [AppModel.Selection] = [.home, .upcoming]
        if ParityGate.personalCalendar { order.append(.calendar) }
        if ParityGate.messages { order.append(.messages) }
        return order + courses.map { .course($0.courseId) }
    }
}
