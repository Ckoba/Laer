import Foundation

public enum ActivityRoutes {
    private static let overview = "/CustomActivity/CustomActivityOverview.aspx"
    private static let contentArea = "/ContentArea/ContentArea.aspx"
    private static let toolProxy = "/Editor/LtiDeepLinkingOpenProxy.aspx"

    public static func isActivity(_ resource: Resource) -> Bool {
        resource.elementType.caseInsensitiveCompare("CustomActivity") == .orderedSame
    }

    /// The inner page supplies the activity body. The outer page may contain only a frame.
    public static func overviewRequests(for resource: Resource, site: URL) -> [ReadRequest] {
        guard isActivity(resource), resource.elementId > 0 else { return [] }
        let original = siteViewer(for: resource, site: site)
        let parts = original.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true) }
        let activityURL = parts?.path.caseInsensitiveCompare(contentArea) == .orderedSame
            ? value("TextURL", in: parts).flatMap { CourseMedia.secureURL($0, relativeTo: original) }
            : original
        let linkedID = activityURL.flatMap { url -> Int? in
            guard CourseMedia.sameOrigin(url, site), url.path.caseInsensitiveCompare(overview) == .orderedSame else { return nil }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            return value("CustomActivityId", in: components).flatMap(Int.init)
        }
        let activityID = linkedID.flatMap { $0 > 0 ? $0 : nil } ?? resource.elementId
        let request = ReadRequest(
            path: overview, query: [URLQueryItem(name: "CustomActivityId", value: String(activityID))],
            routeTemplate: "CustomActivity/CustomActivityOverview.aspx?CustomActivityId={id}", accept: .page
        )
        guard let course = resource.courseId ?? value("LocationID", in: parts).flatMap(Int.init), course > 0 else {
            return [request]
        }
        return [request, ReadRequest(
            path: contentArea, query: [
                URLQueryItem(name: "LocationID", value: String(course)),
                URLQueryItem(name: "LocationType", value: "1"),
                URLQueryItem(name: "TextURL", value: request.relativeURLString),
            ], routeTemplate: "ContentArea/ContentArea.aspx?LocationID={id}&LocationType&TextURL", accept: .page
        )]
    }

    /// Only exchange links on the institution's own HTTPS origin for a signed viewer URL.
    public static func siteViewer(for resource: Resource, site: URL) -> URL? {
        [resource.url, resource.contentUrl].compactMap { $0 }.compactMap {
            CourseMedia.secureURL($0, relativeTo: site)
        }.first { permitsViewerNavigation($0, site: site, mainFrame: true) }
    }

    public static func permitsViewerNavigation(_ url: URL, site: URL, mainFrame: Bool) -> Bool {
        guard CourseMedia.secureURL(url.absoluteString) != nil else { return false }
        if CourseMedia.sameOrigin(url, site) {
            let path = url.path.lowercased()
            return !path.isEmpty && path != "/" && !path.hasPrefix("/restapi/")
                && !path.contains("/login") && !path.contains("/logout")
        }
        return !mainFrame && (url.host()?.lowercased() == "resource.itslearning.com" || CourseMedia.providerAllows(url))
    }

    /// itslearning embeds an external tool, such as a Kaltura video, through a launch proxy on the institution's
    /// site. Only the signed-in site view can launch it, so an activity body with one opens there straight away.
    public static func embedsSiteTool(_ html: String, base: URL, site: URL) -> Bool {
        RichText.blocks(fromHTML: html).contains { block in
            guard case .embed(let source) = block, let url = CourseMedia.secureURL(source, relativeTo: base) else {
                return false
            }
            return CourseMedia.sameOrigin(url, site) && url.path.caseInsensitiveCompare(toolProxy) == .orderedSame
        }
    }

    public static func shouldUseViewer(after error: APIError) -> Bool {
        switch error {
        case .forbidden, .notFound, .server, .notJSON, .schema: true
        default: false
        }
    }

    public static func acceptsHTML(_ response: ReadResponse, for request: ReadRequest, site: URL) -> Bool {
        guard (200..<300).contains(response.status),
              response.contentType.lowercased().hasPrefix("text/html"),
              let final = response.finalURL, CourseMedia.sameOrigin(final, site),
              let components = URLComponents(url: final, resolvingAgainstBaseURL: true) else { return false }
        if components.path.caseInsensitiveCompare(request.path) == .orderedSame {
            return request.query.allSatisfy { item in value(item.name, in: components) == item.value }
        }
        guard request.path == contentArea, components.path.caseInsensitiveCompare(overview) == .orderedSame,
              let textURL = request.query.first(where: { $0.name == "TextURL" })?.value,
              let expected = URLComponents(string: textURL) else { return false }
        return value("CustomActivityId", in: components) == value("CustomActivityId", in: expected)
    }

    private static func value(_ key: String, in components: URLComponents?) -> String? {
        components?.queryItems?.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }?.value
    }
}
