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

    func ordered(_ resources: [Resource], descending: Bool, saved: Set<String>) -> [Resource] {
        if self == .courseOrder { return descending ? Array(resources.reversed()) : resources }
        return resources.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            switch self {
            case .courseOrder, .name:
                if left.isFolder != right.isFolder { return left.isFolder }
            case .kind:
                let leftRank = NewCourseResourceFilter.kind(for: left).rank
                let rightRank = NewCourseResourceFilter.kind(for: right).rank
                if leftRank != rightRank { return descending ? leftRank > rightRank : leftRank < rightRank }
            case .savedFirst:
                let lhsSaved = saved.contains(left.id)
                let rhsSaved = saved.contains(right.id)
                if lhsSaved != rhsSaved { return descending ? rhsSaved : lhsSaved }
            }
            let name = left.title.localizedStandardCompare(right.title)
            if name == .orderedSame { return lhs.offset < rhs.offset }
            return self == .name && descending ? name == .orderedDescending : name == .orderedAscending
        }.map(\.element)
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

