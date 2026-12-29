import AppKit
import SwiftUI

@main
enum LaerEntryPoint {
    @MainActor
    static func main() {
        if NSClassFromString("XCTestCase") != nil {
            TestHostApp.main()
        } else {
            LaerApp.main()
        }
    }
}

/// Empty host when Xcode injects the unit test bundle (`LaerMacTests`), skipping windows and startup side effects.
private struct TestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Closing the window leaves Laer running, and a click in the Dock opens it where it was (owner, 29 Dec 2026).
/// What is saved on the way out is saved here, since there may be no window by then.
@MainActor
final class LaerAppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    /// Opens the main window. Set once it has been open.
    var showWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click in the Dock. macOS opens the closed window only when no other window is open, and Settings may be.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let isOpen = sender.windows.contains {
            $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized)
        }
        guard hasVisibleWindows, !isOpen, let showWindow else { return true }
        showWindow()
        return false
    }

    func applicationWillResignActive(_ notification: Notification) {
        model?.account?.study.flush()
        model?.account?.tabs.flush()
        model?.account?.drafts.flush()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.account?.study.flush()
        model?.account?.tabs.settle()
        model?.account?.drafts.flush()
    }
}

struct LaerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: LaerAppDelegate
    @State private var model: AppModel
    @State private var newMenuBar: NewMenuBar
    @State private var updater = Updater()

    init() {
        #if DEBUG
        let model = FixtureSession.launchIfRequested() ?? AppModel()
        #else
        let model = AppModel()
        #endif
        _model = State(initialValue: model)
        _newMenuBar = State(initialValue: NewMenuBar(model: model))
        delegate.model = model
    }

    var body: some Scene {
        Window("Laer", id: "main") {
            MainWindow(model: model) {
                LaerWindowContent(model: model, updater: updater)
                    .modifier(ConnectNewMenuBar(menuBar: newMenuBar, delegate: delegate))
                    // Opened again from the Dock, after Laer became active without it.
                    .onAppear { Task { await model.refreshIfStale() } }
                    .newUIAccessibility()
            }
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

    }
}

/// SwiftUI keeps a closed window's views and shows the same ones when it opens again, but they have cleaned up after
/// themselves by then: Plans came back empty. So each opening makes them anew. The model keeps the place.
struct MadeForEachOpening<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var openings = 0

    var body: some View {
        // Counted as it opens: a closed window takes no change. The first opening has the views it was made with.
        ZStack { content.id(max(openings, 1)) }.onAppear { openings += 1 }
    }
}

/// The main window: its content is made anew at each opening, and the app menu's questions stay outside that.
struct MainWindow<Content: View>: View {
    let model: AppModel
    @ViewBuilder let content: Content

    var body: some View {
        MadeForEachOpening { content }
            .asksAccountQuestions(of: model)
            .tint(Color.accent)
    }
}

struct LaerWindowContent: View {
    let model: AppModel
    let updater: Updater

    var body: some View {
        RootView()
            .environment(model)
            .environment(updater)
            .frame(minWidth: 640, minHeight: 520)
            .background(UITestWindowSize())
            .modifier(RefreshOnActivation(refresh: model.refreshIfStale))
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
