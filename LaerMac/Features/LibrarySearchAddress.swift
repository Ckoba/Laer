import Foundation

/// The school library's own search, for "Search Library" (docs/backlog.md). Nothing offers it yet.
struct LibrarySearchAddress {
    static let preferenceKey = "LaerLibrarySearchAddress"
    static let placeholder = "{query}"

    enum Issue: Equatable {
        case needsHTTPS
        case needsPlaceholder
        case invalidAddress

        var message: String {
            switch self {
            case .needsHTTPS: String(localized: "Start the address with https://")
            case .needsPlaceholder: String(localized: "Add {query} where the title should go.")
            case .invalidAddress: String(localized: "Enter a valid library search address.")
            }
        }
    }

    private let template: String

    init(_ raw: String) {
        template = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var issue: Issue? {
        guard !template.isEmpty else { return nil }
        guard template.lowercased().hasPrefix("https://") else { return .needsHTTPS }
        guard template.contains(Self.placeholder) else { return .needsPlaceholder }
        let afterScheme = template.dropFirst("https://".count)
        let authority = afterScheme.prefix { !"/?#".contains($0) }
        guard !authority.contains(Self.placeholder), let url = expanded(with: "sample"),
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else {
            return .invalidAddress
        }
        return nil
    }

    func url(for title: String) -> URL? {
        if template.isEmpty { return NewHomeLectureFileQuery.scholarURL(title: title) }
        guard issue == nil,
              let value = title.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else { return nil }
        return expanded(with: value)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private func expanded(with value: String) -> URL? {
        URL(string: template.replacingOccurrences(of: Self.placeholder, with: value), encodingInvalidCharacters: false)
    }
}
