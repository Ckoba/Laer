import LaerCore
import LaerFixtures
import SwiftUI
@testable import Laer

@MainActor
func withTestModel(
    signedOut: Bool = false, transport: (any ReadTransport)? = nil, fileFetcher: FileOpen.Fetch? = nil,
    _ body: @MainActor (AppModel) async throws -> Void
) async throws {
    let model = await AppModel.forTesting(signedOut: signedOut, transport: transport, fileFetcher: fileFetcher)
    do {
        try await body(model)
    } catch {
        await model.cleanupForTesting()
        throw error
    }
    await model.cleanupForTesting()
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
