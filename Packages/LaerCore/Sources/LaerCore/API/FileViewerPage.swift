import Foundation

/// The itslearning HTML and URLs used to find a course file.
public enum FileViewerPage {
    public static func isSignInPage(_ url: URL) -> Bool {
        url.lastPathComponent.caseInsensitiveCompare("Login.aspx") == .orderedSame
    }

    /// The one sign-on frame for this element, as the viewer would load it.
    public static func viewerFrame(in html: String, base: URL, elementId: Int) -> URL? {
        var launches = Set<URL>()
        for source in attributes(src, in: html) {
            guard let url = URL(string: source, relativeTo: base)?.absoluteURL,
                  url.path.lowercased().hasSuffix("/loginsso.aspx") else { continue }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard items.contains(where: { $0.name == "Signature" && !($0.value ?? "").isEmpty }),
                  items.first(where: { $0.name == "ElementId" })?.value == String(elementId) else { continue }
            launches.insert(url)
        }
        return launches.count == 1 ? launches.first : nil
    }

    /// The file page links its download for PDFs. Office pages build the same link in script from
    /// the ids in the page's own address, so it is rebuilt from those.
    public static func downloadLink(in html: String, page: URL) -> URL? {
        for href in attributes(href, in: html) {
            guard let url = URL(string: href, relativeTo: page)?.absoluteURL,
                  url.path.lowercased().hasSuffix("/proxy/downloadredirect.ashx") else { continue }
            return url
        }
        guard page.path.lowercased().hasSuffix("/file/view.aspx") else { return nil }
        let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value.flatMap { Int($0) }.map(String.init)
        }
        guard let object = value("LearningObjectId"), let instance = value("LearningObjectInstanceId") else { return nil }
        var components = URLComponents()
        components.scheme = page.scheme
        components.host = page.host()
        components.port = page.port
        components.path = "/Proxy/DownloadRedirect.ashx"
        components.queryItems = [
            URLQueryItem(name: "LearningObjectId", value: object),
            URLQueryItem(name: "LearningObjectInstanceId", value: instance),
        ]
        return components.url
    }

    private static let src = attributePattern("src")
    private static let href = attributePattern("href")

    private static func attributePattern(_ name: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", options: [.caseInsensitive])
    }

    private static func attributes(_ expression: NSRegularExpression?, in html: String) -> [String] {
        guard let expression else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return expression.matches(in: html, range: range).compactMap { match in
            for group in 1...2 {
                if let found = Range(match.range(at: group), in: html) { return unescape(String(html[found])) }
            }
            return nil
        }
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
