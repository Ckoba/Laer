import Foundation
import SQLite3

public enum SearchDatabaseError: Error, Equatable, Sendable {
    case sqlite(Int32)
    case incompatibleSchema(Int64)
    case unavailable

    /// The write found no room, or not in time. What the index already holds can still be read.
    public var leavesIndexReadable: Bool {
        guard case .sqlite(let code) = self else { return false }
        return [SQLITE_FULL, SQLITE_IOERR, SQLITE_BUSY].contains(code)
    }
}

/// One account's metadata index. Source collections refresh in independent transactions.
public actor SearchDatabase {
    private let db: SearchConnection
    private let decoder = JSONDecoder()

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try SearchConnection(url: url)
        try db.migrate()
        // Without it, on a full disk for one, the index still finds everything else. The next launch tries again.
        try? db.spellOutLetters()
        try? db.readSkippedFilesAgain()
        self.db = db
    }

    /// Returns whether the group changed. Compare before taking the write lock or preparing FTS text.
    @discardableResult
    public func update(group: String, hits: [SearchHit], complete: Bool) throws -> Bool {
        try Task.checkCancellation()
        var hits = SearchHit.unique(hits)
        guard complete || !hits.isEmpty else { return false }

        // Partial reads only own the incoming IDs. Keep saved contexts and destinations for those IDs.
        var query = "SELECT payload FROM search_records WHERE collection = ?"
        var bindings: [SearchBinding] = [.text(group)]
        if !complete {
            query += " AND hit_id IN (SELECT value FROM json_each(?))"
            bindings.append(.text(String(decoding: try JSONEncoder().encode(hits.map(\.id)), as: UTF8.self)))
        }
        var saved: [String: SearchHit] = [:]
        do {
            try db.rows(query, bindings) { row in
                try Task.checkCancellation()
                let hit = try decodeHit(from: row, column: 0)
                saved[hit.id] = hit
            }
            if !complete { hits = SearchHit.unique(hits + saved.values) }
            if saved.count == hits.count, hits.allSatisfy({ saved[$0.id] == $0 }) { return false }
        } catch is DecodingError where complete {
            // A complete refresh can replace unreadable rows. A partial one still needs their contexts.
        }
        try write(group: group, hits: hits, complete: complete)
        return true
    }

    /// Launch check in two queries: the keys of saved files whose embedded text is missing or from an
    /// older download, or, when OCR runs, whose scan of the current download has not finished.
    public func documentKeysNeedingIndex(_ assets: [LocalAsset], includeOCR: Bool) throws -> Set<String> {
        guard !assets.isEmpty else { return [] }
        let indexed = try revisions("SELECT collection, revision FROM search_versions WHERE collection >= 'document-' AND collection < 'document.'")
        let scanned = includeOCR
            ? try revisions("SELECT collection, revision FROM search_ocr WHERE next_page IS NULL") : [:]
        var pending: Set<String> = []
        for asset in assets {
            let needsOCR = includeOCR
                && DocumentOCR.formats.contains((asset.relativePath as NSString).pathExtension.lowercased())
                && scanned["ocr-" + asset.id] != asset.relativePath
            if indexed["document-" + asset.id] != asset.relativePath || needsOCR { pending.insert(asset.id) }
        }
        return pending
    }

    private func revisions(_ query: String) throws -> [String: String] {
        var revisions: [String: String] = [:]
        try db.rows(query) { revisions[db.text($0, column: 0)] = db.text($0, column: 1) }
        return revisions
    }

    public func hasDocument(resourceKey: String, version: String) throws -> Bool {
        try db.firstRow("SELECT revision FROM search_versions WHERE collection = ?", [.text("document-" + resourceKey)]) {
            db.text($0, column: 0)
        } == version
    }

    public func replaceDocument(asset: LocalAsset, resource: Resource?, pages: [DocumentSearchPage]) throws {
        try writeDocument(asset: asset, resource: resource, pages: pages, ocr: nil)
    }

    /// Zero starts a new scan, and nil means this download revision has finished.
    public func nextOCRPage(resourceKey: String, version: String) throws -> Int? {
        let query = "SELECT next_page FROM search_ocr WHERE collection = ? AND revision = ?"
        let saved: Int?? = try db.firstRow(query, [.text("ocr-" + resourceKey), .text(version)]) { row -> Int?? in
            .some(sqlite3_column_type(row, 0) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, 0)))
        }
        guard let saved else { return 0 }
        return saved
    }

    /// A retried or stale scan cannot move the existing checkpoint backwards.
    public func appendOCRBatch(_ batch: DocumentOCRBatch, asset: LocalAsset, resource: Resource?) throws {
        guard try hasDocument(resourceKey: asset.id, version: asset.relativePath),
              try nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == batch.startPage else { return }
        try writeDocument(asset: asset, resource: resource, pages: batch.pages, ocr: batch)
    }

    private struct DocumentWrite {
        let asset: LocalAsset
        let ocr: DocumentOCRBatch?
    }

    private func writeDocument(asset: LocalAsset, resource: Resource?, pages: [DocumentSearchPage], ocr: DocumentOCRBatch?) throws {
        let group = (ocr == nil ? "document-" : "ocr-") + asset.id
        var bodies: [String: String] = [:]
        let hits = pages.map { page -> SearchHit in
            let id = "document-\(asset.id)-\(page.index ?? 0)"
            bodies[id] = page.text
            var hit = SearchHit(id: id, kind: .material, title: resource?.title ?? asset.displayName,
                                detail: resource?.path, courseId: resource?.courseId ?? asset.courseId,
                                fileExtension: SearchHit.fileExtension(of: asset.displayName), resource: resource)
            hit.document = SearchDocumentPosition(resourceKey: asset.id, version: asset.relativePath,
                                                  page: page.index, recognizedText: ocr == nil ? nil : true)
            return hit
        }
        try write(group: group, hits: SearchHit.unique(hits), complete: ocr == nil || ocr?.startPage == 0,
                  bodies: bodies, document: DocumentWrite(asset: asset, ocr: ocr))
    }

    /// Add course context to indexed copies without re-reading the file or losing OCR progress.
    public func enrichDocument(asset: LocalAsset, resource: Resource) throws -> Bool {
        // `document-` is written atomically as one uniform replacement, so checking its first row suffices;
        // `ocr-` appends batches over time and may mix enriched and unenriched rows.
        let targets: [(collection: String, uniform: Bool)] = [
            ("document-\(asset.id)", true),
            ("ocr-\(asset.id)", false),
        ]
        var staleCollections: [String] = []
        for target in targets {
            if try collectionNeedsEnrichment(target.collection, uniform: target.uniform, asset: asset, resource: resource) {
                staleCollections.append(target.collection)
            }
        }
        guard !staleCollections.isEmpty else { return false }

        struct Update {
            let rowid: Int64
            let hit: SearchHit
            let body: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var changed = false
        try db.transaction {
            for collection in staleCollections {
                var updates: [Update] = []
                try db.rows("SELECT rowid, payload, body FROM search_records WHERE collection = ?", [.text(collection)]) { row in
                    try Task.checkCancellation()
                    let hit = try decodeHit(from: row, column: 1)
                    guard let enriched = Self.enrichedHit(hit, asset: asset, resource: resource) else { return }
                    updates.append(Update(rowid: sqlite3_column_int64(row, 0), hit: enriched, body: db.text(row, column: 2)))
                }
                guard !updates.isEmpty else { continue }
                try db.withStatement("""
                    UPDATE search_records SET course = ?, format = ?, title = ?, detail = ?, payload = ?
                    WHERE rowid = ?
                    """) { statement in
                    for update in updates {
                        try Task.checkCancellation()
                        let columns = try Self.columns(for: update.hit, body: update.body, encoder: encoder)
                        try db.bind(columns + [.integer(update.rowid)], to: statement)
                        try db.check(sqlite3_step(statement), expected: SQLITE_DONE)
                        try db.check(sqlite3_reset(statement))
                        changed = true
                    }
                }
            }
        }
        return changed
    }

    private func collectionNeedsEnrichment(
        _ collection: String, uniform: Bool, asset: LocalAsset, resource: Resource
    ) throws -> Bool {
        let query = uniform
            ? "SELECT payload FROM search_records WHERE collection = ? LIMIT 1"
            : "SELECT payload FROM search_records WHERE collection = ?"
        return try db.firstRow(query, [.text(collection)]) { row in
            try Task.checkCancellation()
            return Self.enrichedHit(try decodeHit(from: row, column: 0), asset: asset, resource: resource)
        } != nil
    }

    private static func enrichedHit(_ hit: SearchHit, asset: LocalAsset, resource: Resource) -> SearchHit? {
        guard hit.document?.version == asset.relativePath else { return nil }
        var enriched = resource
        if let previous = hit.resource {
            enriched.courseId = enriched.courseId ?? previous.courseId
            enriched.url = enriched.url ?? previous.url
            enriched.contentUrl = enriched.contentUrl ?? previous.contentUrl
            enriched.path = enriched.path ?? previous.path
            enriched.learningToolId = enriched.learningToolId ?? previous.learningToolId
            enriched.learningObjectId = enriched.learningObjectId ?? previous.learningObjectId
            enriched.learningObjectInstanceId = enriched.learningObjectInstanceId ?? previous.learningObjectInstanceId
            enriched.active = enriched.active ?? previous.active
            enriched.isTopicOrPlanFolder = enriched.isTopicOrPlanFolder ?? previous.isTopicOrPlanFolder
        }
        let title = enriched.title.isEmpty ? asset.displayName : enriched.title
        let detail = enriched.path ?? hit.detail
        let courseId = enriched.courseId ?? hit.courseId
        let fileExtension = SearchHit.fileExtension(of: asset.displayName) ?? hit.fileExtension
        guard hit.title != title || hit.detail != detail || hit.courseId != courseId
                || hit.resource != enriched || hit.fileExtension != fileExtension else { return nil }
        var updated = hit
        updated.title = title
        updated.detail = detail
        updated.courseId = courseId
        updated.resource = enriched
        updated.fileExtension = fileExtension
        return updated
    }

    /// Course ownership for manifests written before they stored a course ID.
    public func courseIDs(forResourceKeys keys: [String]) throws -> [String: Int] {
        let canonical = Dictionary(keys.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        guard !canonical.isEmpty else { return [:] }
        var matches: [String: Set<Int>] = [:]
        try db.rows("SELECT DISTINCT course, hit_id FROM search_records WHERE course > 0 AND kind = 'material'") { row in
            let course = Int(sqlite3_column_int64(row, 0))
            let hit = db.text(row, column: 1)
            let prefix = "material-\(course)-"
            guard hit.hasPrefix(prefix), let key = canonical[String(hit.dropFirst(prefix.count))] else { return }
            matches[key, default: []].insert(course)
        }
        return matches.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    /// The listed files whose names end in one of `formats`, by course. A file listed in several places comes once for each.
    public func listedFiles(formats: Set<String>) throws -> [Int: [Resource]] {
        struct Listed: Decodable { var resource: Resource?; var isNoFile: Bool? }
        guard !formats.isEmpty else { return [:] }
        var files: [Int: [Resource]] = [:]
        try db.rows("""
            SELECT course, payload FROM search_records
            WHERE kind = 'material' AND course > 0 AND format IN (\(Self.parameters(formats.count)))
            AND substr(collection, 1, 9) != 'document-' AND substr(collection, 1, 4) != 'ocr-'
            """, formats.map { .text($0) }) { row in
            try Task.checkCancellation()
            guard let listed = try? decoder.decode(Listed.self, from: db.data(row, column: 1)),
                  listed.isNoFile != true, let resource = listed.resource, !resource.isFolder, resource.elementId > 0 else { return }
            files[Int(sqlite3_column_int64(row, 0)), default: []].append(resource)
        }
        return files
    }

    public func removeDocument(resourceKey: String) throws {
        let key = "document-" + resourceKey
        try db.transaction {
            try db.run("DELETE FROM search_records WHERE collection = ?", [.text(key)])
            try db.run("DELETE FROM search_versions WHERE collection = ?", [.text(key)])
            try db.run("DELETE FROM search_records WHERE collection = ?", [.text("ocr-" + resourceKey)])
            try db.run("DELETE FROM search_ocr WHERE collection = ?", [.text("ocr-" + resourceKey)])
        }
    }

    /// Drops every collection whose name starts with `prefix`, such as records imported from an older index.
    public func removeGroups(prefix: String) throws {
        try db.run("DELETE FROM search_records WHERE substr(collection, 1, length(?)) = ?", [.text(prefix), .text(prefix)])
    }

    /// Drops the listings of a course's folders that are gone: not among `visited`, which a walk of the whole course
    /// read, and in no listing that stays, as one added during the walk would be. Returns whether any were.
    public func removeFolders(ofCourse courseId: Int, exceptVisited visited: Set<Int>) throws -> Bool {
        func key(_ folder: Int?) -> String { SnapshotCollection.folder(courseId: courseId, folderId: folder).key }
        // "." comes right after "-".
        let first = SnapshotCollection.folderKeyPrefix(courseId: courseId), end = first.dropLast() + "."
        var folders: [String: [String]] = [:]
        try db.rows("""
            SELECT DISTINCT collection, json_extract(payload, '$.destination.folder.folderId') FROM search_records
            WHERE collection >= ? AND collection < ?
            """, [.text(first), .text(String(end))]) { row in
            let isFolder = sqlite3_column_type(row, 1) == SQLITE_INTEGER
            folders[db.text(row, column: 0), default: []] += isFolder ? [key(Int(sqlite3_column_int64(row, 1)))] : []
        }
        var kept: Set<String> = []
        var next = [key(nil)] + visited.map { key($0) }
        while let folder = next.popLast() {
            if kept.insert(folder).inserted { next += folders[folder] ?? [] }
        }
        let gone = folders.keys.filter { !kept.contains($0) }
        guard !gone.isEmpty else { return false }
        try db.transaction {
            for folder in gone { try db.run("DELETE FROM search_records WHERE collection = ?", [.text(folder)]) }
        }
        return true
    }

    public func removeRecognizedText() throws {
        try db.transaction {
            try db.run("DELETE FROM search_records WHERE collection IN (SELECT collection FROM search_ocr)", [])
            try db.run("DELETE FROM search_ocr", [])
        }
    }

    /// A complete, authenticated course listing can invalidate entries for a formerly visible course.
    public func retainCourses(_ courseIds: Set<Int>) throws {
        let encoded = String(decoding: try JSONEncoder().encode(courseIds), as: UTF8.self)
        let removed = "course IS NOT NULL AND course NOT IN (SELECT value FROM json_each(?))"
        try db.transaction {
            try db.run("DELETE FROM search_versions WHERE collection IN (SELECT collection FROM search_records WHERE \(removed))", [.text(encoded)])
            try db.run("DELETE FROM search_ocr WHERE collection IN (SELECT collection FROM search_records WHERE \(removed))", [.text(encoded)])
            try db.run("DELETE FROM search_records WHERE \(removed)", [.text(encoded)])
        }
    }

    private func write(group: String, hits: [SearchHit], complete: Bool, bodies: [String: String] = [:], document: DocumentWrite? = nil) throws {
        try db.transaction {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if complete {
                let ids = String(decoding: try encoder.encode(hits.map(\.id)), as: UTF8.self)
                try db.run("""
                    DELETE FROM search_records WHERE collection = ?
                    AND hit_id NOT IN (SELECT value FROM json_each(?))
                    """, [.text(group), .text(ids)])
            }
            try db.withStatement("""
                INSERT INTO search_records(collection, hit_id, kind, course, format, title, detail, payload, body)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(collection, hit_id) DO UPDATE SET
                    kind = excluded.kind, course = excluded.course, format = excluded.format,
                    title = excluded.title, detail = excluded.detail, payload = excluded.payload, body = excluded.body
                WHERE payload != excluded.payload OR body IS NOT excluded.body
                """) { statement in
                for hit in hits {
                    try Task.checkCancellation()
                    let body = bodies[hit.id]
                    let key: [SearchBinding] = [.text(group), .text(hit.id), .text(hit.kind.rawValue)]
                    let columns = try Self.columns(for: hit, body: body ?? "", encoder: encoder)
                    try db.bind(key + columns + [body.map { .text($0.replacingOccurrences(of: "\0", with: " ")) } ?? .null], to: statement)
                    try db.check(sqlite3_step(statement), expected: SQLITE_DONE)
                    try db.check(sqlite3_reset(statement))
                }
            }
            if let document {
                let version = document.asset.relativePath
                if let ocr = document.ocr {
                    try Task.checkCancellation()
                    try db.run("INSERT OR REPLACE INTO search_ocr VALUES (?, ?, ?)",
                               [.text(group), .text(version), ocr.nextPage.map { .integer(Int64($0)) } ?? .null])
                } else {
                    try db.run("INSERT OR REPLACE INTO search_versions VALUES (?, ?)", [.text(group), .text(version)])
                    let obsolete = [.text("ocr-" + document.asset.id), .text(version)] as [SearchBinding]
                    try db.run("DELETE FROM search_records WHERE collection IN (SELECT collection FROM search_ocr WHERE collection = ? AND revision != ?)", obsolete)
                    try db.run("DELETE FROM search_ocr WHERE collection = ? AND revision != ?", obsolete)
                }
            }
        }
    }

    /// Course, format, title, detail and payload, in the order both writes name them.
    private static func columns(for hit: SearchHit, body: String, encoder: JSONEncoder) throws -> [SearchBinding] {
        [
            hit.courseId.map { .integer(Int64($0)) } ?? .null,
            hit.fileExtension.map { .text($0.lowercased()) } ?? .null,
            .text(SearchIndex.normalize(hit.title)),
            .text(SearchIndex.normalize([hit.searchableDetail, body].joined(separator: " "))),
            .text(String(decoding: try encoder.encode(hit), as: UTF8.self)),
        ]
    }

    public func search(
        _ text: String, scope: SearchScope,
        kinds: Set<SearchKind> = [], fileExtension: String? = nil, limit: Int = 60, now: Date = Date(),
        isCurrent: @Sendable (SearchDocumentPosition) -> Bool = { _ in true }
    ) throws -> [SearchHit] {
        let input = String(text.prefix(512))
        let match = Self.ftsQuery(input)
        guard match != nil || fileExtension != nil else { return [] }
        let limit = min(max(0, limit), 501)
        guard limit > 0 else { return [] }

        var clauses: [String] = ["1"]
        var bindings: [SearchBinding] = []
        if !kinds.isEmpty {
            clauses.append("r.kind IN (\(Self.parameters(kinds.count)))")
            bindings += kinds.map { .text($0.rawValue) }
        }
        if let fileExtension {
            clauses.append("r.format = ?")
            bindings.append(.text(fileExtension.lowercased()))
        }
        switch scope {
        case .everywhere: break
        case .course(let id):
            clauses.append("r.course = ?")
            bindings.append(.integer(Int64(id)))
        }
        let filters = clauses.joined(separator: " AND ")
        let exact = SearchBinding.text(SearchIndex.normalize(input))
        var seen = Set<String>()
        var ranked: [SearchHit] = []
        var scores: [Double] = []
        // The limit counts results a person sees: a file and every matching page of its text are one result.
        var results = Set<String>()
        var pages: [String: Int] = [:]

        func append(_ row: OpaquePointer) throws {
            var hit = try decodeHit(from: row, column: 0)
            guard !seen.contains(hit.id), hit.document.map(isCurrent) ?? true else { return }
            let key = hit.document?.resourceKey ?? hit.resource?.id ?? hit.id
            guard results.count < limit || (hit.document != nil && results.contains(key)) else { return }
            if hit.document != nil {
                guard pages[key, default: 0] < Self.pagesPerDocument else { return }
                pages[key, default: 0] += 1
                Self.addExcerpt(to: &hit, from: db.text(row, column: 1), query: input)
            } else {
                Self.addDetailExcerpt(to: &hit, query: input)
            }
            results.insert(key)
            seen.insert(hit.id)
            ranked.append(hit)
            scores.append(sqlite3_column_double(row, 2))
        }
        func appendRows(_ select: String, _ arguments: [SearchBinding]) throws {
            // Once the limit is reached, a bounded number of further rows can still add pages of documents
            // already in the list.
            var overflow = 0
            _ = try db.firstRow(select, arguments) { row -> Void? in
                try Task.checkCancellation()
                if results.count >= limit { overflow += 1 }
                try append(row)
                return results.count < limit || overflow < Self.overflowRows ? nil : ()
            }
        }

        if let match {
            // Files show without their extension, so "Reading guide" is also the whole name of "Reading guide.pdf".
            try appendRows("""
                SELECT r.payload, r.body, 0 FROM search_records r
                WHERE \(filters) AND r.title IN (
                    SELECT ? UNION ALL SELECT ? || ' ' || format FROM (SELECT DISTINCT format FROM search_records WHERE format IS NOT NULL)
                )
                ORDER BY length(r.title), r.hit_id, r.collection
                """, bindings + [exact, exact])
            if results.count < limit {
                // Ordering by the FTS rank alone allows SQLite to rank before joining payloads.
                try appendRows("""
                    SELECT r.payload, r.body, search_text.rank FROM search_text JOIN search_records r ON r.rowid = search_text.rowid
                    WHERE search_text MATCH ? AND search_text.rank MATCH 'bm25(8.0, 1.0)' AND \(filters) ORDER BY search_text.rank
                    """, [.text(match)] + bindings)
            }
            // The full-text index takes a run of Chinese or Japanese for one word, and finds only how it begins.
            if results.count < limit, let terms = Self.unspacedTerms(input) {
                let text = "(' ' || r.title || ' ' || r.detail || ' ')"
                try appendRows("""
                    SELECT r.payload, r.body, 0 FROM search_records r
                    WHERE \(filters)\(terms.map { _ in " AND instr(\(text), ?)" }.joined())
                    ORDER BY instr(r.title, ?) = 0, length(r.title), r.hit_id, r.collection
                    """, bindings + terms.map { .text($0) } + [exact])
            }
        } else {
            try appendRows("""
                SELECT r.payload, r.body, 0 FROM search_records r
                WHERE \(filters) ORDER BY r.title, r.hit_id, r.collection
                """, bindings)
        }
        guard !ranked.isEmpty else { return [] }
        if match != nil { ranked = Self.nearestFirst(ranked, scores: scores, query: input, now: now) }
        var variants: [SearchHit] = []
        try db.rows("""
            SELECT payload FROM search_records WHERE hit_id IN (\(Self.parameters(ranked.count)))
            ORDER BY hit_id, collection
            """, ranked.map { .text($0.id) }) { row in
            try Task.checkCancellation()
            variants.append(try decodeHit(from: row, column: 0))
        }
        return SearchHit.unique(ranked + variants)
    }

    /// Scores this close say nothing about which result is better: thirteen lectures citing one author differ only
    /// by the length of their notes.
    private static let scoreTie = 0.1

    /// Within each run of equally good results, dated ones of a kind come nearest to `now` first, those with every
    /// query word whole in the title ("Session 1", not "Session 10") ahead of the rest. Undated ones keep their place,
    /// but those named alike up to a number come in its order: "Chapter 2" before "Chapter 10".
    private static func nearestFirst(_ hits: [SearchHit], scores: [Double], query: String, now: Date) -> [SearchHit] {
        let words = Set(SearchIndex.normalize(query).split(separator: " "))
        func order(_ hit: SearchHit) -> (Int, TimeInterval) {
            let named = words.isSubset(of: SearchIndex.normalize(hit.title).split(separator: " "))
            return (named ? 0 : 1, abs(hit.date?.timeIntervalSince(now) ?? 0))
        }
        var result = hits
        var start = 0
        while start < hits.count {
            // FTS5 scores are negative, best first; exact titles score 0 and form their own run.
            let end = (start..<hits.count).first { abs(scores[$0] - scores[start]) > abs(scores[start]) * scoreTie } ?? hits.count
            let dated = Dictionary(grouping: (start..<end).filter { hits[$0].date != nil }) { hits[$0].kind }
            for places in dated.values {
                let sorted = places.map { (place: $0, order: order(hits[$0])) }
                    .sorted { ($0.order.0, $0.order.1, $0.place) < ($1.order.0, $1.order.1, $1.place) }
                for (place, hit) in zip(places, sorted) { result[place] = hits[hit.place] }
            }
            let numbered = Dictionary(grouping: (start..<end).filter { hits[$0].date == nil && hits[$0].title.contains(where: \.isNumber) }) {
                [hits[$0].kind.rawValue, SearchIndex.normalize(String(hits[$0].title.prefix { !$0.isNumber }))]
            }
            for places in numbered.values where places.count > 1 {
                let sorted = places.map { (place: $0, named: order(hits[$0]).0) }.sorted {
                    if $0.named != $1.named { return $0.named < $1.named }
                    let titles = hits[$0.place].title.localizedStandardCompare(hits[$1.place].title)
                    return titles == .orderedSame ? $0.place < $1.place : titles == .orderedAscending
                }
                for (place, hit) in zip(places, sorted) { result[place] = hits[hit.place] }
            }
            start = end
        }
        return result
    }

    private func decodeHit(from statement: OpaquePointer, column: Int32) throws -> SearchHit {
        try decoder.decode(SearchHit.self, from: db.data(statement, column: column)).upgradingLegacyAuthor()
    }

    public func count() throws -> Int {
        Int(try db.scalar("SELECT COUNT(DISTINCT hit_id) FROM search_records"))
    }

    func close() throws { try db.close() }

    static func ftsQuery(_ text: String) -> String? {
        let terms = text.split(separator: "\"", omittingEmptySubsequences: false).enumerated().flatMap { index, part in
            let folded = SearchIndex.normalize(String(part))
            if index.isMultiple(of: 2) {
                return folded.split(separator: " ").map { "\"\($0)\"*" }
            }
            return folded.isEmpty ? [] : ["\"\(folded)\""]
        }
        return terms.isEmpty ? nil : terms.prefix(24).joined(separator: " AND ")
    }

    /// What to look for letter by letter when the query has Chinese or Japanese in it, which has no spaces between words.
    /// Other words keep the rule of `ftsQuery`: they begin a word, and a phrase is whole words. Nil for any other query.
    private static func unspacedTerms(_ text: String) -> [String]? {
        func isUnspaced(_ term: String) -> Bool {
            term.unicodeScalars.contains { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) }
        }
        let terms = text.split(separator: "\"", omittingEmptySubsequences: false).enumerated().flatMap { index, part in
            let folded = SearchIndex.normalize(String(part))
            if index.isMultiple(of: 2) {
                return folded.split(separator: " ").map { isUnspaced(String($0)) ? String($0) : " \($0)" }
            }
            return folded.isEmpty ? [] : [isUnspaced(folded) ? folded : " \(folded) "]
        }
        return terms.contains(where: isUnspaced) ? Array(terms.prefix(24)) : nil
    }

    /// `text.range(of: word)` without case and accents. On a Swift string with accents that search is about 20 times
    /// slower than on plain UTF-16, so UTF-16 says from where to look, and the string search answers.
    static func plainPassage(of word: String, in text: String) -> Range<String.Index>? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        // The two disagree about letters that stand for several, such as "ß" and "ﬁ".
        let letters = word.unicodeScalars.count
        guard word.uppercased().unicodeScalars.count == letters, word.lowercased().unicodeScalars.count == letters,
              word.decomposedStringWithCompatibilityMapping == word.decomposedStringWithCanonicalMapping
        else { return text.range(of: word, options: options) }
        var units = Array(text.utf16)
        let first = units.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return NSNotFound }
            return NSString(charactersNoCopy: base, length: buffer.count, freeWhenDone: false).range(of: word, options: options).location
        }
        guard first != NSNotFound else { return nil }
        let start = String.Index(text.utf16.index(text.startIndex, offsetBy: first), within: text) ?? text.startIndex
        return text.range(of: word, options: options, range: start..<text.endIndex)
    }

    /// Where `word` stands in `text`, read the way the index reads both, so "laering" finds "læring".
    private static func passage(of word: String, in text: String) -> Range<String.Index>? {
        if let range = plainPassage(of: word, in: text) { return range }
        let needle = SearchIndex.normalize(word)
        guard !needle.isEmpty else { return nil }
        var folded: [UInt8] = []
        /// The character of `text` behind each byte of `folded`.
        var origins: [String.Index] = []
        // `normalize` costs far more than the rest of the walk, so only characters outside ASCII use it, once each.
        var pieces: [Character: [UInt8]] = [:]
        let space = UInt8(ascii: " ")
        for index in text.indices {
            let character = text[index]
            if let byte = character.asciiValue {
                switch byte {
                case UInt8(ascii: "A")...UInt8(ascii: "Z"): folded.append(byte | 0x20)
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): folded.append(byte)
                default:
                    if folded.last == space { continue }
                    folded.append(space)
                }
                origins.append(index)
            } else {
                let piece = pieces[character] ?? Array(SearchIndex.normalize(String(character)).utf8)
                pieces[character] = piece
                if piece.isEmpty, folded.last == space { continue }
                folded += piece.isEmpty ? [space] : piece
                origins += repeatElement(index, count: max(1, piece.count))
            }
        }
        guard let range = Data(folded).range(of: Data(needle.utf8)) else { return nil }
        return origins[range.lowerBound]..<text.index(after: origins[range.upperBound - 1])
    }

    static func addExcerpt(to hit: inout SearchHit, from body: String, query: String) {
        let phrases = query.split(separator: "\"", omittingEmptySubsequences: false).enumerated().compactMap { index, part in
            index.isMultiple(of: 2) || part.isEmpty ? nil : String(part)
        }
        let words = query.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var found: Range<String.Index>?
        // The whole query first: its first word alone may stand anywhere on the page.
        for word in ([query] + phrases + words).prefix(24) where found == nil { found = passage(of: word, in: body) }
        let start = found.map { body.index($0.lowerBound, offsetBy: -48, limitedBy: body.startIndex) ?? body.startIndex } ?? body.startIndex
        let end = body.index(start, offsetBy: 160, limitedBy: body.endIndex) ?? body.endIndex
        hit.excerpt = (start == body.startIndex ? "" : "…") + String(body[start..<end]) + (end == body.endIndex ? "" : "…")
        if let found { hit.matchedText = String(body[found]) }
    }

    /// A row shows its title and the start of its detail. A plan or post that matched further in, such as on a
    /// reading's author, shows that passage too, or a list of lectures gives no reason for any of them.
    static func addDetailExcerpt(to hit: inout SearchHit, query: String) {
        guard [.plan, .announcement, .event, .message].contains(hit.kind), let detail = hit.detail else { return }
        let text = detail.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A post's row shows its author and course instead of its text.
        let visible = hit.title + " " + (hit.kind == .announcement ? hit.author ?? "" : String(text.prefix(visibleDetail)))
        let hidden = query.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { passage(of: $0, in: visible) == nil }
        guard let word = hidden.first(where: { passage(of: $0, in: text) != nil }) else { return }
        addExcerpt(to: &hit, from: text, query: word)
    }

    /// About what one line of a result holds before it is cut.
    private static let visibleDetail = 80

    /// Matching pages kept per document; the rest of a long document stays one click away in the viewer.
    static let pagesPerDocument = 30
    private static let overflowRows = 200

    private static func parameters(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }
}

private enum SearchBinding {
    case text(String)
    case integer(Int64)
    case null
}

/// Owned exclusively by the index actor once initialized.
private final class SearchConnection {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard result == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw SearchDatabaseError.sqlite(result)
        }
        handle = database
        // The index is a derived cache rebuilt from saved snapshots, so WAL with NORMAL sync is safe enough.
        // The busy timeout goes first, so switching to WAL waits out a brief lock instead of failing.
        try exec("PRAGMA busy_timeout = 5000; PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
    }

    deinit { sqlite3_close(handle) }

    func close() throws {
        guard let handle else { return }
        try check(sqlite3_close(handle))
        self.handle = nil
    }

    func migrate() throws {
        let version = try scalar("PRAGMA user_version")
        guard version <= 5 else { throw SearchDatabaseError.incompatibleSchema(version) }
        guard version < 5 else { return }
        try transaction {
            if version == 0 {
                try exec("""
                CREATE TABLE search_records (
                    collection TEXT NOT NULL, hit_id TEXT NOT NULL, kind TEXT NOT NULL,
                    course INTEGER, format TEXT, title TEXT NOT NULL, detail TEXT NOT NULL, payload TEXT NOT NULL,
                    UNIQUE(collection, hit_id)
                );
                CREATE INDEX search_records_id ON search_records(hit_id);
                CREATE INDEX search_records_format ON search_records(format);
                """)
            }
            if version < 2 {
                try exec("""
                    ALTER TABLE search_records ADD COLUMN body TEXT;
                    CREATE TABLE search_versions(collection TEXT PRIMARY KEY, revision TEXT NOT NULL);
                    """)
            }
            if version < 3 { try exec("CREATE INDEX search_records_title ON search_records(title);") }
            if version < 4 {
                try exec("CREATE TABLE search_ocr(collection TEXT PRIMARY KEY, revision TEXT NOT NULL, next_page INTEGER);")
            }
            // Version 5 stops indexing internal record IDs, which matched words like "plan" and bare numbers.
            try exec("""
                DROP TRIGGER IF EXISTS search_records_insert;
                DROP TRIGGER IF EXISTS search_records_delete;
                DROP TRIGGER IF EXISTS search_records_update;
                DROP TABLE IF EXISTS search_text;
                CREATE VIRTUAL TABLE search_text USING fts5(
                    title, detail, content='search_records', content_rowid='rowid',
                    tokenize='unicode61', prefix='2 3'
                );
                INSERT INTO search_text(search_text, rank) VALUES ('rank', 'bm25(8.0, 1.0)');
                CREATE TRIGGER search_records_insert AFTER INSERT ON search_records BEGIN
                    INSERT INTO search_text(rowid, title, detail) VALUES (new.rowid, new.title, new.detail);
                END;
                CREATE TRIGGER search_records_delete AFTER DELETE ON search_records BEGIN
                    INSERT INTO search_text(search_text, rowid, title, detail) VALUES ('delete', old.rowid, old.title, old.detail);
                END;
                CREATE TRIGGER search_records_update AFTER UPDATE ON search_records BEGIN
                    INSERT INTO search_text(search_text, rowid, title, detail) VALUES ('delete', old.rowid, old.title, old.detail);
                    INSERT INTO search_text(rowid, title, detail) VALUES (new.rowid, new.title, new.detail);
                END;
                INSERT INTO search_text(search_text) VALUES ('rebuild');
                PRAGMA user_version = 5;
                """)
        }
    }

    /// Text indexed before the index spelled out every letter `TextFold` does. The schema keeps its version, which
    /// released versions check, so a row beside the file versions says that this is done.
    func spellOutLetters() throws {
        // Raise it when `TextFold` gets another letter.
        let version = "1"
        let done = "SELECT 1 FROM search_versions WHERE collection = 'text-fold' AND revision = ?"
        guard try firstRow(done, [.text(version)], { _ in true }) == nil else { return }
        func spelledOut(_ column: String) -> String {
            TextFold.letters.reduce(column) { "replace(\($0), '\($1.key)', '\($1.value)')" }
        }
        let letters = "'*[" + String(TextFold.letters.keys) + "]*'"
        try transaction {
            try exec("""
                UPDATE search_records SET title = \(spelledOut("title")), detail = \(spelledOut("detail"))
                WHERE title GLOB \(letters) OR detail GLOB \(letters);
                """)
            try run("INSERT OR REPLACE INTO search_versions VALUES ('text-fold', ?)", [.text(version)])
        }
    }

    /// Earlier releases skipped PDFs, scans and pictures over 24 MiB and marked them as read. Only files without any text,
    /// their own or recognized, lose that mark, once, so the next launch check reads them; what is indexed stays.
    func readSkippedFilesAgain() throws {
        let done = "SELECT 1 FROM search_versions WHERE collection = 'file-size'"
        guard try firstRow(done, [], { _ in true }) == nil else { return }
        try transaction {
            try exec("""
                DELETE FROM search_versions WHERE collection >= 'document-' AND collection < 'document.'
                AND collection NOT IN (SELECT collection FROM search_records)
                AND 'ocr-' || substr(collection, 10) NOT IN (SELECT collection FROM search_records);
                DELETE FROM search_ocr WHERE next_page IS NULL AND collection NOT IN (SELECT collection FROM search_records)
                AND 'document-' || substr(collection, 5) NOT IN (SELECT collection FROM search_records);
                INSERT INTO search_versions VALUES ('file-size', '1');
                """)
        }
    }

    func withStatement<T>(_ query: String, _ work: (OpaquePointer) throws -> T) throws -> T {
        guard let handle else { throw SearchDatabaseError.unavailable }
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, query, -1, &statement, nil))
        guard let statement else { throw SearchDatabaseError.sqlite(SQLITE_ERROR) }
        defer { sqlite3_finalize(statement) }
        return try work(statement)
    }

    func bind(_ values: [SearchBinding], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let slot = Int32(index + 1)
            switch value {
            case .text(let text):
                try check(sqlite3_bind_text(statement, slot, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
            case .integer(let number): try check(sqlite3_bind_int64(statement, slot, number))
            case .null: try check(sqlite3_bind_null(statement, slot))
            }
        }
    }

    /// Reads rows until `find` answers, and returns that answer, or nil when no row gave one.
    func firstRow<T>(_ query: String, _ bindings: [SearchBinding] = [], _ find: (OpaquePointer) throws -> T?) throws -> T? {
        try withStatement(query) { statement in
            try bind(bindings, to: statement)
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return nil }
                try check(status, expected: SQLITE_ROW)
                if let found = try find(statement) { return found }
            }
        }
    }

    func rows(_ query: String, _ bindings: [SearchBinding] = [], _ read: (OpaquePointer) throws -> Void) throws {
        _ = try firstRow(query, bindings) { row -> Never? in
            try read(row)
            return nil
        }
    }

    func scalar(_ query: String) throws -> Int64 {
        try withStatement(query) { statement in
            try check(sqlite3_step(statement), expected: SQLITE_ROW)
            return sqlite3_column_int64(statement, 0)
        }
    }

    func run(_ query: String, _ bindings: [SearchBinding]) throws {
        try withStatement(query) { statement in
            try bind(bindings, to: statement)
            try check(sqlite3_step(statement), expected: SQLITE_DONE)
        }
    }

    func data(_ statement: OpaquePointer, column: Int32) -> Data {
        guard let bytes = sqlite3_column_text(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }

    func text(_ statement: OpaquePointer, column: Int32) -> String {
        String(decoding: data(statement, column: column), as: UTF8.self)
    }

    func transaction(_ work: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try work()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func check(_ result: Int32, expected: Int32 = SQLITE_OK) throws {
        guard result == expected else { throw SearchDatabaseError.sqlite(result) }
    }

    private func exec(_ query: String) throws {
        guard let handle else { throw SearchDatabaseError.unavailable }
        try check(sqlite3_exec(handle, query, nil, nil, nil))
    }
}
