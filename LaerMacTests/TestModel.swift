import LaerCore
import LaerFixtures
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

/// The fixture app's routes, with the answers a spec overrides.
func specTransport(_ override: @escaping RecordingTransport.ReadAnswer) -> RecordingTransport {
    RecordingTransport(fallback: FixtureTransport(), override)
}
