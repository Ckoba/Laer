import Foundation

/// The player may receive a verified itslearning attachment or an isolated provider URL.
public enum CourseMedia: Hashable, Sendable {
    case file(sources: [URL], kind: Kind)
    case provider(URL)
    case unavailable

    public enum Kind: Hashable, Sendable {
        case video, audio
    }

    public static func direct(sources: [String], kind: Kind, base: URL, site: URL) -> Self {
        let files = sources.compactMap { secureURL($0, relativeTo: base) }.filter { url in
            let host = url.host()?.lowercased() ?? ""
            return sameOrigin(url, site) || host.hasSuffix(".itslearning.com")
        }
        return files.isEmpty ? .unavailable : .file(sources: files, kind: kind)
    }

    public static func embedded(_ source: String, base: URL, site: URL) -> Self {
        guard let url = secureURL(source, relativeTo: base) else { return .unavailable }
        if providerAllows(url) { return .provider(url) }
        if let kind = fileKind(extension: url.pathExtension) {
            return direct(sources: [source], kind: kind, base: base, site: site)
        }
        return .unavailable
    }

    public static func fileKind(extension ext: String, mimeType: String? = nil) -> Kind? {
        let mime = mimeType?.lowercased() ?? ""
        if mime.hasPrefix("video/") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        switch ext.lowercased() {
        case "mp4", "m4v", "mov", "webm", "avi", "mpeg", "mpg": return .video
        case "mp3", "m4a", "aac", "wav", "aiff", "caf", "flac", "ogg", "opus": return .audio
        default: return nil
        }
    }

    public static func providerAllows(_ url: URL) -> Bool {
        guard secureURL(url.absoluteString) != nil, let host = url.host()?.lowercased() else { return false }
        let path = url.path.lowercased()
        switch host {
        case "www.youtube.com", "www.youtube-nocookie.com":
            return path.hasPrefix("/embed/") && path.count > "/embed/".count
        case "player.vimeo.com":
            return path.hasPrefix("/video/") && path.count > "/video/".count
        case "web.microsoftstream.com":
            return path.hasPrefix("/embed/video/") && path.count > "/embed/video/".count
        case "cdnapisec.kaltura.com", "player.kaltura.com":
            return path.hasPrefix("/p/") && (path.contains("/embedplaykitjs") || path.contains("/embediframejs"))
        default:
            if host.hasSuffix(".hosted.panopto.com") { return path == "/panopto/pages/embed.aspx" }
            return host.hasSuffix(".sharepoint.com") && path.hasSuffix("/_layouts/15/embed.aspx")
        }
    }

    static func secureURL(_ source: String, relativeTo base: URL? = nil) -> URL? {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", (url.port ?? 443) == 443,
              url.host() != nil, url.user() == nil, url.password() == nil else { return nil }
        return url
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host()?.lowercased() == rhs.host()?.lowercased() && (lhs.port ?? 443) == (rhs.port ?? 443)
    }
}
