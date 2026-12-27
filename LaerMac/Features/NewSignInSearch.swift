import Foundation
import LaerCore

struct NewSignInSearch {
    enum Directory {
        case loading, available, unavailable
    }

    enum Feedback: Equatable {
        case directoryUnavailable, noMatch, lookupUnavailable
    }

    enum LookupError: Error {
        case noMatch, unavailable
    }

    struct Request: Equatable {
        let shortName: String
        let addressHost: String?
        /// The suggestion that opens when no site has exactly this short name.
        let fallback: Site?
        fileprivate let id = UUID()
    }

    /// What Return does with the text as it stands.
    enum Submission: Equatable {
        case choose(Site)
        case lookUp(fallback: Site?)
        case nothing
    }

    /// The school's badge: a leading acronym of two to four capitals as it is written, otherwise its initials.
    static func badge(for title: String, locale: Locale) -> String {
        let first = title.split { !$0.isLetter && !$0.isNumber }.first.map(String.init) ?? ""
        if (2...4).contains(first.count), first.allSatisfy(\.isUppercase) { return first }
        return NewHomeNames.initials(title, locale: locale)
    }

    private(set) var query = ""
    private(set) var chosenSite: Site?
    private(set) var request: Request?
    private var highlighted = 0
    /// True once the arrow keys pick a row, so Return opens that row rather than looking the text up.
    private var movedHighlight = false
    private var lookupError: LookupError?

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var addressHost: String? {
        let input = trimmed
        let address = input.contains("://") ? input : "https://" + input
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), host.hasSuffix(".itslearning.com")
        else { return nil }
        return host
    }

    var shortName: String? { lookupInput?.shortName }

    private var lookupInput: (shortName: String, host: String?)? {
        let host = addressHost
        let candidate = host?.split(separator: ".").first.map(String.init) ?? trimmed
        guard !candidate.isEmpty, candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return nil }
        return (candidate, host)
    }

    var canLookUp: Bool { shortName != nil && lookupError != .noMatch }

    mutating func edit(_ text: String) {
        query = text
        chosenSite = nil
        request = nil
        lookupError = nil
        highlighted = 0
        movedHighlight = false
    }

    mutating func choose(_ site: Site) {
        request = nil
        lookupError = nil
        chosenSite = site
    }

    func matches(in sites: [Site]) -> [Site] {
        let nameMatches = SiteDirectory.search(trimmed, in: sites)
        // A pasted address offers every institution on that host first, so a host shared by several
        // institutions shows each of them rather than silently picking one.
        guard let addressHost else { return nameMatches }
        let addressMatches = sites.filter { $0.baseURL.host()?.lowercased() == addressHost }
        return addressMatches + nameMatches.filter { !addressMatches.contains($0) }
    }

    func selectedSite(in matches: [Site]) -> Site? {
        guard !matches.isEmpty else { return nil }
        return matches[min(highlighted, matches.count - 1)]
    }

    mutating func move(_ offset: Int, in matches: [Site]) -> Bool {
        guard !matches.isEmpty else { return false }
        highlighted = min(max(highlighted + offset, 0), matches.count - 1)
        movedHighlight = true
        return true
    }

    /// Return opens a row picked with the arrow keys, or the suggestion whose short name is exactly the text. Text
    /// with spaces is a name, so its top suggestion opens. Otherwise the text is looked up as a short name, so a
    /// site missing from the list still opens, and the top suggestion opens only when no site has that short name.
    func submission(in matches: [Site]) -> Submission {
        let canLookUp = request == nil && lookupError != .noMatch && lookupInput != nil
        guard let top = matches.first else { return canLookUp ? .lookUp(fallback: nil) : .nothing }
        if movedHighlight { return .choose(matches[min(highlighted, matches.count - 1)]) }
        let typed = lookupInput?.shortName ?? trimmed
        if let exact = matches.first(where: { $0.shortName.caseInsensitiveCompare(typed) == .orderedSame }) {
            return .choose(exact)
        }
        if trimmed.contains(where: \.isWhitespace) || !canLookUp { return .choose(top) }
        return .lookUp(fallback: top)
    }

    @discardableResult
    mutating func startLookup(fallback: Site? = nil) -> Request? {
        guard request == nil, lookupError != .noMatch, let input = lookupInput else { return nil }
        lookupError = nil
        let started = Request(shortName: input.shortName, addressHost: input.host, fallback: fallback)
        request = started
        return started
    }

    mutating func finishLookup(_ completed: Request, result: Result<Site, LookupError>) -> Site? {
        guard completed == request else { return nil }
        request = nil
        switch result {
        case .success(let site):
            if let host = completed.addressHost, site.baseURL.host()?.lowercased() != host {
                lookupError = .noMatch
                return nil
            }
            return site
        case .failure(.noMatch):
            if let fallback = completed.fallback { return fallback }
            lookupError = .noMatch
            return nil
        case .failure(let error):
            lookupError = error
            return nil
        }
    }

    func feedback(matches: [Site], directory: Directory) -> Feedback? {
        guard request == nil else { return nil }
        // Return was pressed and nothing opened: the suggestions alone do not say why.
        if lookupError == .unavailable { return .lookupUnavailable }
        guard matches.isEmpty else { return nil }
        if lookupError == .noMatch { return .noMatch }
        if directory == .unavailable { return .directoryUnavailable }
        if directory == .available, !trimmed.isEmpty { return .noMatch }
        return nil
    }
}
