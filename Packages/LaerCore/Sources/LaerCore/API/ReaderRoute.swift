import Foundation

/// Where a course item opened in the reader shows: natively, in the Site view (the institution's own
/// page inside Laer, in its website session) or on the website. The one place that choice is made.
public struct ReaderRoute: Sendable, Equatable {
    /// The institution's own page for the Site view, on its HTTPS origin.
    public let siteView: URL?
    /// Where "Open on the website" goes: the Site view's page when there is one, else the item's link.
    public let website: URL?
    /// The body comes from the activity's overview first, and the pages route only without one.
    public let readsActivity: Bool
    private let site: URL?

    public init(resource: Resource, site: URL?) {
        self.site = site
        readsActivity = ActivityRoutes.isActivity(resource)
        guard let site else {
            siteView = nil
            website = nil
            return
        }
        let viewer = ActivityRoutes.siteViewer(for: resource, site: site) ?? ActivityRoutes
            .overviewRequests(for: resource, site: site).last.flatMap {
                URL(string: $0.relativeURLString, relativeTo: site)?.absoluteURL
            }
        siteView = viewer
        website = viewer ?? Self.websiteURL(resource.url, site: site) ?? Self.websiteURL(resource.contentUrl, site: site)
    }

    /// What the reader has so far.
    public struct Progress: Sendable, Equatable {
        /// The person asked for the Site view, or the activity's body needs it.
        public var siteViewRequested: Bool
        public var hasActivity: Bool
        /// The activity read has finished, with or without a body.
        public var triedActivity: Bool
        public var hasPage: Bool
        /// The pages route's last error, when it failed.
        public var pageError: APIError?

        public init(siteViewRequested: Bool = false, hasActivity: Bool = false, triedActivity: Bool = false,
                    hasPage: Bool = false, pageError: APIError? = nil) {
            self.siteViewRequested = siteViewRequested
            self.hasActivity = hasActivity
            self.triedActivity = triedActivity
            self.hasPage = hasPage
            self.pageError = pageError
        }
    }

    public enum Content: Sendable, Equatable {
        case siteView(URL)
        /// The activity's overview, drawn natively.
        case activity
        /// The pages route's blocks, drawn natively.
        case page
        /// The activity read is still running.
        case loading
        /// Nothing in Laer can show it; offer the website.
        case website(URL)
        /// The pages route's own state: loading, empty or failed.
        case status
    }

    public func content(_ progress: Progress) -> Content {
        let fallsBack = needsAnotherView(progress)
        if progress.siteViewRequested || fallsBack, let siteView { return .siteView(siteView) }
        if progress.hasActivity { return .activity }
        if progress.hasPage { return .page }
        if readsActivity, !progress.triedActivity { return .loading }
        if fallsBack, let website { return .website(website) }
        return .status
    }

    /// An activity body that launches an external tool, such as a Kaltura video, plays only in the
    /// signed-in Site view, so it opens there straight away.
    public func opensSiteViewFirst(activityHTML html: String, base: URL) -> Bool {
        guard let site else { return false }
        return ActivityRoutes.embedsSiteTool(html, base: base, site: site)
    }

    /// An item's link as the website opens it: relative links resolve against the institution's site.
    public static func websiteURL(_ link: String?, site: URL) -> URL? {
        guard let link, !link.isEmpty, let url = URL(string: link, relativeTo: site)?.absoluteURL,
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    private func needsAnotherView(_ progress: Progress) -> Bool {
        guard !progress.hasPage else { return false }
        if readsActivity, progress.triedActivity, !progress.hasActivity { return true }
        if let error = progress.pageError { return ActivityRoutes.shouldUseViewer(after: error) }
        return false
    }
}
