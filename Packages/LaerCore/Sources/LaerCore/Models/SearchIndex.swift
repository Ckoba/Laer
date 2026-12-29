import Foundation

public enum SearchKind: String, Codable, Sendable, Hashable, CaseIterable {
    case course, plan, material, task, message, event, announcement
}

public enum SearchScope: Sendable, Hashable {
    case everywhere
    case course(Int)
}

public struct SearchHit: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: SearchKind
    public var title: String
    public var detail: String?
    /// Who wrote it, for updates. Searchable and shown on its own.
    public var author: String?
    public var courseId: Int?
    public var fileExtension: String?
    public var resource: Resource?
    /// The site says this entry of a plan is no file, whatever its name.
    public var isNoFile: Bool?
    public var date: Date?
    public var url: String?
    public var contexts: [String]?
    public var destination: SearchDestination?
    public var calendarEvent: CalendarEvent?
    public var document: SearchDocumentPosition?
    public var excerpt: String?
    public var matchedText: String?

    public init(id: String, kind: SearchKind, title: String, detail: String? = nil, courseId: Int? = nil, fileExtension: String? = nil, resource: Resource? = nil, date: Date? = nil, url: String? = nil, contexts: [String]? = nil, destination: SearchDestination? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.courseId = courseId
        self.fileExtension = fileExtension ?? Self.fileExtension(of: title)
        self.resource = resource
        self.date = date
        self.url = url
        self.contexts = contexts
        self.destination = destination
    }

    public init(resource: Resource, courseId: Int, context: String?, destination: SearchDestination? = nil) {
        self.init(
            id: "material-\(courseId)-\(resource.id.lowercased())", kind: .material, title: resource.title,
            detail: context, courseId: courseId, resource: resource, url: resource.url ?? resource.contentUrl,
            contexts: context.map { [$0] }, destination: destination
        )
    }

    /// Updates indexed before `author` existed carried it at the front of `detail`, joined by " · ".
    /// Updates indexed now always set `author`, empty when unknown, so a missing one marks the old form.
    public func upgradingLegacyAuthor() -> SearchHit {
        guard kind == .announcement, author == nil, let detail, let separator = detail.range(of: " · ") else { return self }
        var hit = self
        hit.author = String(detail[..<separator.lowerBound])
        hit.detail = String(detail[separator.upperBound...])
        return hit
    }

    /// Everything besides the title that a search matches: the author, the detail and the contexts.
    public var searchableDetail: String {
        ([author ?? "", detail ?? ""] + (contexts ?? [])).joined(separator: " ")
    }

    /// Keeps the input's rank order and retains the contexts of duplicate objects.
    public static func unique(_ hits: [Self]) -> [Self] {
        var positions: [String: Int] = [:]
        var result: [Self] = []
        for hit in hits {
            guard let position = positions[hit.id] else {
                positions[hit.id] = result.count
                result.append(hit)
                continue
            }
            var first = result[position]
            let contexts = Set((first.contexts ?? []) + (hit.contexts ?? []))
            if !contexts.isEmpty { first.contexts = contexts.sorted() }
            if first.resource?.learningObjectId == nil, first.resource?.contentUrl == nil,
               let resource = hit.resource, resource.learningObjectId != nil || resource.contentUrl != nil {
                first.resource = resource
            }
            first.destination = first.destination ?? hit.destination
            first.url = first.url ?? hit.url
            result[position] = first
        }
        return result
    }

    /// A short trailing extension in a title, such as "Slides week 3.PPTX".
    public static func fileExtension(of title: String) -> String? {
        guard let range = title.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression) else { return nil }
        let value = title[range].dropFirst().lowercased()
        return value.allSatisfy(\.isNumber) ? nil : value
    }
}

public struct SearchDocumentPosition: Codable, Sendable, Hashable {
    public let resourceKey: String
    public let version: String
    public let page: Int?
    public let recognizedText: Bool?

    public init(resourceKey: String, version: String, page: Int?, recognizedText: Bool? = nil) {
        self.resourceKey = resourceKey
        self.version = version
        self.page = page
        self.recognizedText = recognizedText
    }
}

public enum SearchDestination: Codable, Sendable, Hashable {
    case plan(courseId: Int, planId: Int)
    case folder(courseId: Int, folderId: Int, title: String)
    case task(Int)
    case thread(Int)
    case event(Int)
    case announcement(courseId: Int, bulletinId: Int)
}

/// How indexed text and typed words are folded before they are compared.
enum SearchIndex {
    static func normalize(_ text: String) -> String {
        TextFold.spellingOutLetters(in: text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil))
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}
