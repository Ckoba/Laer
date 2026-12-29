import LaerCore
import LaerFixtures
import SwiftUI
@testable import Laer

@MainActor
func withTestModel<Result>(
    signedOut: Bool = false, transport: (any ReadTransport)? = nil, fileFetcher: FileOpen.Fetch? = nil,
    _ body: @MainActor (AppModel) async throws -> Result
) async throws -> Result {
    try await cleaningUp(await AppModel.forTesting(signedOut: signedOut, transport: transport, fileFetcher: fileFetcher), body)
}

/// Runs `body` with a model a spec made itself, and removes what the model left however it ends.
@MainActor
func cleaningUp<Result>(_ model: AppModel, _ body: @MainActor (AppModel) async throws -> Result) async throws -> Result {
    do {
        let result = try await body(model)
        await model.cleanupForTesting()
        return result
    } catch {
        await model.cleanupForTesting()
        throw error
    }
}

/// The fixture app's routes, with the answers a spec overrides. Online search answers after 1 ms, not the 900 ms the
/// fixture app takes to show its loading state.
func specTransport(_ override: @escaping RecordingTransport.ReadAnswer) -> RecordingTransport {
    RecordingTransport(fallback: FixtureTransport(searchDelay: .milliseconds(1)), override)
}

/// Lets other work run until `condition` holds, or gives up after `timeout` (then the spec's check fails).
@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while await !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

extension NSWindow {
    /// Shows a spec's window beside the screens, where the pointer can never rest over it. Under a resting pointer views count
    /// as hovered, and AppKit holds on to the closed window and everything in it.
    func showAwayFromPointer() {
        setFrameOrigin(CGPoint(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 200, y: 0))
        orderBack(nil)
    }
}

/// Hosts a screen and keeps the action it gives View > Refresh, so a spec can run the real one.
struct RefreshProbe<Content: View>: View {
    @MainActor final class Box { var action: Laer.RefreshAction? }

    let box: Box
    @ViewBuilder let content: () -> Content
    @FocusedValue(\.refreshCurrent) private var refresh

    var body: some View {
        box.action = refresh
        return content()
    }
}

extension AppModel {
    /// The signed-in account's search. Specs that use it have an account.
    var search: AccountSearch { account!.search }
    var drafts: AccountDrafts { account!.drafts }
    /// The same for its files.
    var files: AccountFiles { account!.files }
    /// Its courses.
    var courses: AccountCourses { account!.courses }
    /// What its courses hold.
    var content: CourseContent { account!.content }
    /// Its study record.
    var study: StudyRecord { account!.study }
    /// Its tasks.
    var tasks: AccountTasks { account!.tasks }
}
