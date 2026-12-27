import Foundation
import LaerCore

enum NewCourseResourceSort: CaseIterable {
    case courseOrder, name, kind, savedFirst

    var title: String {
        switch self {
        case .courseOrder: String(localized: "Course order")
        case .name: String(localized: "Name")
        case .kind: String(localized: "Kind")
        case .savedFirst: String(localized: "Saved first")
        }
    }

    func ordered(
        _ resources: [Resource],
        descending: Bool,
        saved: Set<String>,
        kind: (Resource) -> NewCourseFileKind = NewCourseResourceFilter.kind(for:)
    ) -> [Resource] {
        guard resources.count > 1 else { return resources }

        let keyed: [(offset: Int, rank: Int)]
        switch self {
        case .courseOrder:
            return descending ? resources.reversed() : resources
        case .name:
            keyed = resources.enumerated().map { (offset: $0.offset, rank: $0.element.isFolder ? 0 : 1) }
        case .kind:
            keyed = resources.enumerated().map {
                let rank = kind($0.element).rank
                return (offset: $0.offset, rank: descending ? -rank : rank)
            }
        case .savedFirst:
            let hasSaved = !saved.isEmpty
            keyed = resources.enumerated().map {
                let isSaved = hasSaved && saved.contains($0.element.id)
                return (offset: $0.offset, rank: (isSaved != descending) ? 0 : 1)
            }
        }

        let reverseTitle = self == .name && descending
        return keyed.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            let name = resources[lhs.offset].title.localizedStandardCompare(resources[rhs.offset].title)
            if name == .orderedSame { return lhs.offset < rhs.offset }
            return reverseTitle ? name == .orderedDescending : name == .orderedAscending
        }.map { resources[$0.offset] }
    }
}

enum NewCourseResourceFilter: CaseIterable {
    case all, pdf, slides, documents, saved, pagesAndLinks

    var title: String {
        switch self {
        case .all: String(localized: "All kinds")
        case .pdf: String(localized: "PDF")
        case .slides: String(localized: "Slides")
        case .documents: String(localized: "Documents")
        case .saved: String(localized: "Saved")
        case .pagesAndLinks: String(localized: "Pages & links")
        }
    }

    func includes(_ resource: Resource, saved: Set<String>) -> Bool {
        switch self {
        case .all: return true
        case .saved: return saved.contains(resource.id)
        case .pdf: return Self.kind(for: resource) == .pdf
        case .slides: return Self.kind(for: resource) == .slides
        case .documents: return [.document, .sheet].contains(Self.kind(for: resource))
        case .pagesAndLinks: return [.page, .link].contains(Self.kind(for: resource))
        }
    }

    static func kind(for resource: Resource) -> NewCourseFileKind {
        if resource.isFolder { return .folder }
        let file = FileOpen.Classification(resource)
        if file.canReadAsPage {
            return resource.elementType.caseInsensitiveCompare("WebLink") == .orderedSame ? .link : .page
        }
        let kind = NewCourseFileKind(fileName: resource.title)
        if !file.opensAsFile || (kind == .page && !file.showsFileActions) { return .link }
        return kind == .page ? .other : kind
    }
}

private extension NewCourseFileKind {
    var rank: Int {
        switch self {
        case .folder: 0
        case .pdf: 1
        case .slides: 2
        case .document: 3
        case .sheet: 4
        case .video: 5
        case .other: 6
        case .page: 7
        case .link: 8
        }
    }
}

