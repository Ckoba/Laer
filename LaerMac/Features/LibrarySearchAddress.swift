import Foundation

/// A library's own search page, for Search Library on a reading. `{query}` stands where the words go.
struct LibrarySearchAddress {
    static let placeholder = "{query}"
    /// What Settings asks a student to search their library for: in the address they paste, it shows where the words go.
    static let sampleWord = "gravity"

    /// The address the signed-in student gave. Another student on the same Mac has their own.
    static func preferenceKey(account: String?) -> String { "\(preferencePrefix).\(account ?? "")" }
    static let preferencePrefix = "LaerLibrarySearchAddress"

    /// The library of each school Laer knows one for, by itslearning's own number for the school (decision 0041).
    static let schools: [String: String] = {
        guard let file = Bundle.main.url(forResource: "SchoolLibraries", withExtension: "json"),
              let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()

    /// The student's own address first, then the school's. Nil when neither is there: Search Library is then absent.
    static func address(customerId: Int, own: String, schools: [String: String] = schools) -> Self? {
        (own.nonEmpty ?? schools[String(customerId)]).map(Self.init)
    }

    enum Issue: Equatable {
        case needsHTTPS
        case needsPlaceholder
        case invalidAddress

        var message: String {
            switch self {
            case .needsHTTPS: String(localized: "Start the address with https://")
            case .needsPlaceholder: String(localized: "Search for “\(LibrarySearchAddress.sampleWord)” first: this address doesn’t have the word in it.")
            case .invalidAddress: String(localized: "Enter a valid library search address.")
            }
        }
    }

    private let template: String

    init(_ raw: String) {
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        template = address.contains(Self.placeholder) ? address : address.replacingOccurrences(
            of: Self.sampleWord, with: Self.placeholder, options: .caseInsensitive, range: Self.pathStart(address)..<address.endIndex
        )
    }

    private static func pathStart(_ address: String) -> String.Index {
        address.dropFirst("https://".count).firstIndex { "/?#".contains($0) } ?? address.endIndex
    }

    var issue: Issue? {
        guard !template.isEmpty else { return nil }
        guard template.lowercased().hasPrefix("https://") else { return .needsHTTPS }
        guard template.contains(Self.placeholder) else { return .needsPlaceholder }
        guard !template[..<Self.pathStart(template)].contains(Self.placeholder), let url = expanded(with: "sample"),
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else {
            return .invalidAddress
        }
        return nil
    }

    func url(for words: String) -> URL? {
        guard !words.isEmpty, issue == nil,
              let value = words.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else { return nil }
        return expanded(with: value)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private func expanded(with value: String) -> URL? {
        // Browsers leave signs such as | and [ ] as they are in the address they show, and `URL` refuses them.
        let parts = template.components(separatedBy: Self.placeholder)
            .compactMap { $0.addingPercentEncoding(withAllowedCharacters: Self.unreserved.union(.init(charactersIn: ":/?#@!$&'()*+,;=% "))) }
        return URL(string: parts.joined(separator: value), encodingInvalidCharacters: false)
    }
}
