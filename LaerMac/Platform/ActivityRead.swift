import Foundation
import LaerCore

/// An activity's description, read from its overview page and drawn natively.
struct ActivityRead: Sendable, Equatable {
    let html: String
    let url: URL

    @MainActor
    static func load(_ resource: Resource, using model: AppModel) async -> Self? {
        let session = model.webSession
        guard let transport = model.makePageTransport(), let site = session?.site.baseURL ?? model.site?.baseURL else {
            return nil
        }
        let account = CollectionSession(model)
        let isCurrent = { account.isCurrent(model) && session === model.webSession }
        do {
            if let session, !model.usesWebsiteSignIn, !session.hasFileSession {
                try await model.fetch(key: "prepare-activity-session") { client in
                    await session.prepareFileSession(client: client)
                }
            }
            return try await read(resource, site: site, through: transport, isCurrent: isCurrent)
        } catch {
            return nil
        }
    }

    /// The first overview request whose answer is the activity's own page with a description in it.
    @MainActor
    static func read(
        _ resource: Resource, site: URL, through transport: any ReadTransport, isCurrent: () -> Bool
    ) async throws -> Self? {
        for request in ActivityRoutes.overviewRequests(for: resource, site: site) {
            try Task.checkCancellation()
            guard isCurrent() else { return nil }
            guard let response = try? await transport.send(request),
                  ActivityRoutes.acceptsHTML(response, for: request, site: site),
                  let url = response.finalURL else { continue }
            let markup = await Task.detached(priority: .userInitiated) { ActivityContent.body(in: response.body) }.value
            guard isCurrent() else { return nil }
            if let markup { return Self(html: markup, url: url) }
        }
        return nil
    }
}
