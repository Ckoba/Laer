import Foundation
import LaerCore

/// One line of the Resources outline.
struct NewCourseOutlineRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case folder(isOpen: Bool)
        case file
        /// A line under an open folder with nothing in it.
        case empty
        /// A line under an open folder whose listing has not arrived yet.
        case loading
    }

    var id: String
    var resource: Resource?
    var depth: Int
    var kind: Kind
    /// A top-level item the person hid, drawn only while hidden items are shown again.
    var isHiddenByPerson = false

    var isFolder: Bool { if case .folder = kind { true } else { false } }
}

/// The Resources tab as a Finder-style outline: folders open in place, with the files they hold.
enum NewCourseOutline {
    /// How many of the person's hidden ids still name a top-level item the site lists.
    static func hiddenCount(root: [Resource], hidden: Set<String>) -> Int {
        Set(root.map(\.id)).intersection(hidden).count
    }

    /// The rows to draw. `children` holds each loaded folder's listing by folder id; a folder absent from
    /// it has not been read yet. While searching, a folder holding a match opens by itself and one whose
    /// own name matches stays closed; `searchOverrides` records the person's own clicks on those.
    /// `hidden` holds the ids of top-level items the person hid: they are left out, unless `revealHidden`
    /// brings them back (marked) — never while searching.
    static func rows(
        root: [Resource], children: [String: [Resource]], open: Set<String>, query: String,
        searchOverrides: [String: Bool] = [:], hidden: Set<String> = [], revealHidden: Bool = false,
        sort: NewCourseResourceSort = .courseOrder, descending: Bool = false,
        filter: NewCourseResourceFilter = .all, saved: Set<String> = []
    ) -> [NewCourseOutlineRow] {
        let words = NewCourseText.words(query)
        let searching = !words.isEmpty
        let filtering = searching || filter != .all
        let showsHidden = revealHidden && !filtering
        var rows: [NewCourseOutlineRow] = []

        /// The files and folders of `items` that survive the search, with whether each folder holds a match.
        func match(_ item: Resource, seen: Set<String>) -> (shows: Bool, opens: Bool) {
            guard filtering else { return (true, false) }
            let matchesName = !searching || NewCourseText.matches(item.title, words: words)
            if !item.isFolder {
                return (matchesName && filter.includes(item, saved: saved), false)
            }
            guard !seen.contains(item.id) else { return (false, false) }
            let path = seen.union([item.id])
            if children[item.id]?.contains(where: { match($0, seen: path).shows }) == true {
                return (true, true)
            }
            return (filter == .all && matchesName, false)
        }

        /// `all` lists everything: inside a folder the search found by its own name alone, once it is opened.
        func append(_ items: [Resource], depth: Int, atRoot: Bool, seen: Set<String>, path: String, all: Bool = false) {
            var used: [String: Int] = [:]
            let kept = atRoot && !showsHidden ? items.filter { !hidden.contains($0.id) } : items
            for item in sort.ordered(kept, descending: descending, saved: saved) {
                let (shows, force) = all ? (true, false) : match(item, seen: seen)
                guard shows else { continue }
                let isHidden = atRoot && hidden.contains(item.id)
                // A stable identity: where the row sits, and which of two identical rows it is.
                let base = "\(path)/\(item.id)"
                let count = used[base, default: 0]
                used[base] = count + 1
                let rowID = count == 0 ? base : "\(base)#\(count)"
                if item.isFolder {
                    // A folder inside itself would never end.
                    guard !seen.contains(item.id) else { continue }
                    let isOpen = filtering ? (searchOverrides[item.id] ?? force) : open.contains(item.id)
                    rows.append(.init(id: rowID, resource: item, depth: depth, kind: .folder(isOpen: isOpen), isHiddenByPerson: isHidden))
                    guard isOpen else { continue }
                    guard let kids = children[item.id] else {
                        // Carries the folder, so the line can say when its listing failed.
                        rows.append(.init(id: "\(rowID)#loading", resource: item, depth: depth + 1, kind: .loading))
                        continue
                    }
                    if kids.isEmpty {
                        rows.append(.init(id: "\(rowID)#empty", resource: nil, depth: depth + 1, kind: .empty))
                    } else {
                        append(kids, depth: depth + 1, atRoot: false, seen: seen.union([item.id]), path: rowID,
                               all: filtering && !force)
                    }
                } else {
                    rows.append(.init(id: rowID, resource: item, depth: depth, kind: .file, isHiddenByPerson: isHidden))
                }
            }
        }
        append(root, depth: 0, atRoot: true, seen: [], path: "")
        return rows
    }
}
