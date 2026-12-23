import AppKit
import SwiftUI

@main
enum LaerEntryPoint {
    @MainActor
    static func main() {
        if NSClassFromString("XCTestCase") != nil {
            TestHostApp.main()
        } else if let probe = debugProbeRequest {
            probe()
        } else {
            LaerApp.main()
        }
    }

    /// A live probe the Debug app was launched to run instead of its windows. Release builds have none.
    @MainActor private static var debugProbeRequest: (() -> Void)? {
        #if DEBUG
        if let selection = ReaderPerfProbe.requested { return { ReaderPerfProbe.runAndQuit(selection) } }
        #endif
        return nil
    }
}

/// Empty host when Xcode injects the unit test bundle (`LaerMacTests`), skipping windows and startup side effects.
private struct TestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

struct LaerApp: App {
    @State private var model: AppModel
    @State private var newMenuBar: NewMenuBar
    @State private var updater = Updater()
    private var menuBarInsertion = MenuBarInsertion()

    init() {
        #if DEBUG
        let model = FixtureSession.launchIfRequested() ?? AppModel()
        #else
        let model = AppModel()
        #endif
        _model = State(initialValue: model)
        _newMenuBar = State(initialValue: NewMenuBar(model: model))
        LaerScenePreferences.migrate()
    }

    var body: some Scene {
        Window("Laer", id: "main") {
            LaerWindowContent(model: model, updater: updater)
                .modifier(ConnectNewMenuBar(menuBar: newMenuBar))
                .newUIAccessibility()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            LaerCommands(content: LaerCommandContent(model: model, updater: updater))
        }

        Settings {
            SettingsView()
                .environment(model)
                // Settings follows the display settings itself, so it stays current with the main window closed.
                .newUIAccessibility()
        }

        MenuBarExtra(isInserted: menuBarInsertion.binding) {
            MenuBarView(model: model)
                .newUIAccessibility()
        } label: {
            Image(systemName: Symbol.course)
                .accessibilityLabel("Laer")
        }
        .menuBarExtraStyle(.window)
    }
}

struct LaerWindowContent: View {
    let model: AppModel
    let updater: Updater
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false

    static func minimumWidth(
        usesNewUI: Bool, authState: AppModel.AuthState, selection: AppModel.Selection?,
        showsSignInCompletion: Bool = false
    ) -> CGFloat {
        // The sign-in is the redesigned one in both interfaces, so the window stays narrow through its check.
        switch authState {
        case .choosingSite, .signingIn: return 640
        case .ready where showsSignInCompletion: return 640
        default: break
        }
        if usesNewUI {
            switch authState {
            case .launching, .choosingSite, .signingIn: return 640
            case .ready:
                switch selection {
                case nil, .home, .updates, .messages, .calendar, .upcoming, .course: return 640
                }
            }
        }
        return 860
    }

    var body: some View {
        let minimumWidth = Self.minimumWidth(
            usesNewUI: usesNewUI, authState: model.authState, selection: model.selection,
            showsSignInCompletion: model.showsSignInCompletion
        )
        RootView()
            .environment(model)
            .environment(updater)
            .frame(minWidth: minimumWidth, minHeight: 520)
            .background(UITestWindowSize())
            .modifier(RefreshOnActivation(refresh: model.refreshIfStale))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                model.flushStudyLog()
                model.navigation.flushReplyDrafts()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                model.flushStudyLog()
                model.navigation.flushReplyDrafts()
            }
    }
}

struct RefreshOnActivation: ViewModifier {
    let refresh: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await refresh() }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).receive(on: RunLoop.main)) { _ in
                Task { await refresh() }
            }
    }
}

enum LaerScenePreferences {
    static let showsMenuBarKey = "showsMenuBarExtra"
    static let showsReaderControlsKey = "showsReaderControls"

    /// Migrate the older dotted key once, before building the window.
    @MainActor
    static func migrate(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: PlansView.showsTopicsKey) == nil,
              let legacy = defaults.object(forKey: PlansView.legacyShowsTopicsKey) else { return }
        defaults.set(legacy, forKey: PlansView.showsTopicsKey)
        defaults.removeObject(forKey: PlansView.legacyShowsTopicsKey)
    }
}

@MainActor
struct MenuBarInsertion: DynamicProperty {
    @AppStorage(LaerScenePreferences.showsMenuBarKey) private var isInserted = true
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false

    // AppKit writes back through `isInserted` on scene and focus updates. An unchanged write
    // would post UserDefaults.didChangeNotification and can cause another redraw.
    var binding: Binding<Bool> {
        Binding(
            get: { !usesNewUI && isInserted },
            set: { if !usesNewUI, isInserted != $0 { isInserted = $0 } }
        )
    }
}

/// UI tests only: `-LaerUITestWindowSize 1180x760` (with `-LaerUITestReset`) sets the window's
/// content size once, limited by the space available on the test display.
private struct UITestWindowSize: NSViewRepresentable {
    func makeNSView(context: Context) -> SizerView { SizerView() }
    func updateNSView(_ nsView: SizerView, context: Context) {}

    final class SizerView: NSView {
        private var applied = false

        override func viewDidMoveToWindow() {
            guard !applied, let window, let size = Self.requestedSize else { return }
            applied = true
            DispatchQueue.main.async {
                guard let screen = window.screen ?? NSScreen.main else {
                    window.setContentSize(size)
                    return
                }
                let visibleFrame = screen.visibleFrame
                let contentBounds = window.contentRect(forFrameRect: visibleFrame)
                window.setContentSize(NSSize(
                    width: min(size.width, contentBounds.width),
                    height: min(size.height, contentBounds.height)
                ))
                if !visibleFrame.contains(window.frame) {
                    window.setFrameOrigin(NSPoint(
                        x: visibleFrame.midX - window.frame.width / 2,
                        y: visibleFrame.midY - window.frame.height / 2
                    ))
                }
            }
        }

        private static var requestedSize: NSSize? {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("-LaerUITestReset"),
                  let flag = arguments.firstIndex(of: "-LaerUITestWindowSize"),
                  arguments.indices.contains(flag + 1) else { return nil }
            let parts = arguments[flag + 1].lowercased().split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2, parts[0] >= 400, parts[1] >= 300 else { return nil }
            return NSSize(width: parts[0], height: parts[1])
        }
    }
}
