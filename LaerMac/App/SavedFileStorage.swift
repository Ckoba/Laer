import Foundation
import LaerCore

struct SavedFileStorage {
    struct Group: Identifiable {
        let id: Int?
        let title: String
        let assets: [LocalAsset]

        var bytes: Int64 { assets.reduce(0) { $0 + $1.byteCount } }
    }

    var groups: [Group] = []
    var assets: [LocalAsset] { groups.flatMap(\.assets) }
    var bytes: Int64 { groups.reduce(0) { $0 + $1.bytes } }

    init() {}

    init(assets: [LocalAsset], courses: [Course], legacyCourses: [String: Int]) {
        let titles = courses.reduce(into: [Int: String]()) { $0[$1.courseId] = $1.displayTitle }
        let byCourse = Dictionary(grouping: assets) { asset -> Int? in
            guard let id = asset.courseId ?? legacyCourses[asset.id], titles[id] != nil else { return nil }
            return id
        }
        groups = byCourse.map { id, assets in
            Group(id: id, title: id.flatMap { titles[$0] } ?? String(localized: "Other files"), assets: assets)
        }.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? (lhs.id ?? 0) < (rhs.id ?? 0) : order == .orderedAscending
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension AppModel {
    func savedFileStorage() async -> SavedFileStorage {
        guard let store = downloads else { return SavedFileStorage() }
        let assets = await store.allAssets()
        let oldKeys = assets.filter { $0.courseId == nil }.map(\.id)
        let legacy = (try? await searchIndex?.courseIDs(forResourceKeys: oldKeys)) ?? [:]
        guard store === downloads else { return SavedFileStorage() }
        return SavedFileStorage(assets: assets, courses: courses, legacyCourses: legacy)
    }
}
