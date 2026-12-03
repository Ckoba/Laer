import Foundation
import LaerCore

/// Finds a course file's download link with plain HTTP, off the main thread, inside the website
/// session WebKit already holds. Same chain as the viewer: element page, its signed sign-on frame,
/// then the file page on the resource host. Nil when any step looks different; WebKit then takes over.
enum NativeFileLink {
    struct Found: Sendable {
        var link: URL
        /// Cookies the chain set for the link's host. They stay in memory with the link.
        var cookies: [HTTPCookie]
    }

    /// One per website session, so lookups reuse open connections. Its cookies stay in memory.
    final class Client: @unchecked Sendable {
        let origin: URL
        fileprivate let session: URLSession
        fileprivate let storage: HTTPCookieStorage?

        init(origin: URL) {
            self.origin = origin
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 4
            storage = configuration.httpCookieStorage
            // Each host's cookies in the store go to that host along the chain, which signs in on the resource host.
            let redirects = HostedRedirects(scope: .hostedFile(site: origin), cookies: .store(acrossOrigins: true))
            session = URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
        }

        func invalidate() {
            session.invalidateAndCancel()
        }
    }

    static func resolve(element: URL, elementId: Int, siteCookies: [HTTPCookie], using client: Client) async -> Found? {
        let origin = client.origin
        guard let originHost = origin.host()?.lowercased() else { return nil }
        // The website's current cookies, so a renewed session is the one used.
        let storage = client.storage
        CookieScope.filter(siteCookies, forHosts: [originHost]).forEach { storage?.setCookie($0) }
        // The element page names its signed viewer frame. A redirect here means the session ended.
        guard let page = await html(URLRequest(url: element), using: client, followRedirects: false),
              let launch = FileViewerPage.viewerFrame(in: page.text, base: element, elementId: elementId),
              ItslearningHosts.isHostedFile(launch, site: origin) else { return nil }
        Perf.mark("file signed viewer frame found")

        // The frame signs in on the resource host and lands on the file page.
        guard let filePage = await html(URLRequest(url: launch), using: client, followRedirects: true),
              let link = FileViewerPage.downloadLink(in: filePage.text, page: filePage.url),
              ItslearningHosts.isHostedFile(link, site: origin) else { return nil }
        return Found(link: link, cookies: ResourceFileCookies.restrict(storage?.cookies(for: link) ?? [], for: link))
    }

    private static func html(
        _ request: URLRequest, using client: Client, followRedirects: Bool
    ) async -> (text: String, url: URL)? {
        var request = ResourceFileCookies.prepare(request, storage: client.storage)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let delegate = followRedirects ? nil : HostedRedirects(scope: .never, cookies: .store(acrossOrigins: false))
        guard let (data, response) = try? await client.session.data(for: request, delegate: delegate),
              let http = response as? HTTPURLResponse else { return nil }
        ResourceFileCookies.remember(http, in: client.storage)
        guard http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/html") == true,
              let url = http.url, url.scheme == "https",
              !FileViewerPage.isSignInPage(url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return (text, url)
    }
}
