import Foundation
import SQLite3
import Testing
@testable import LaerCore

@Suite struct SearchDatabaseTests {
    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test func persistsAndIsolatesAccounts() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try await SnapshotStore(rootDirectory: root, accountKey: "north:42").searchDatabase()
        try await a.update(group: "courses", hits: [SearchHit(id: "1", kind: .course, title: "Økonomi")], complete: true)
        let reopened = try await SnapshotStore(rootDirectory: root, accountKey: "north:42").searchDatabase()
        let b = try await SnapshotStore(rootDirectory: root, accountKey: "south:42").searchDatabase()

        #expect(try await reopened.search("okono", scope: .everywhere, activeCourseIds: []).map(\.id) == ["1"])
        #expect(try await b.search("okono", scope: .everywhere, activeCourseIds: []).isEmpty)
    }

    @Test func partialRefreshPreservesOlderHitsAndContexts() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let resource = Resource(elementId: 9, elementType: "LearningToolElement", title: "Notes.pdf")
        let first = SearchHit(resource: resource, courseId: 12, context: "Week 3")
        let second = SearchHit(resource: resource, courseId: 12, context: "Week 4")
        let other = SearchHit(id: "material-second", kind: .material, title: "Notes.pdf", courseId: 12)
        try await db.update(group: "plans", hits: [first, second, other], complete: true)
        try await db.update(group: "folder", hits: [SearchHit(resource: resource, courseId: 12, context: "Archive")], complete: true)
        try await db.update(group: "plans", hits: [first], complete: false)

        let hits = try await db.search("notes", scope: .activeCourses, activeCourseIds: [12])
        #expect(hits.count == 2)
        #expect(hits.first(where: { $0.id == first.id })?.contexts == ["Archive", "Week 3", "Week 4"])
        try await db.update(group: "plans", hits: [], complete: true)
        #expect(try await db.count() == 1)
    }

    /// Laer shows file names without their extension, so a name typed as shown is the exact one.
    @Test func aFilesNameTypedAsShownIsTheExactMatch() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let titles = ["Reading guide.pdf", "Reading guide reading guide.pptx", "Reading guide"]
        try await db.update(group: "folder", hits: titles.enumerated().map { index, title in
            SearchHit(id: "material-\(index)", kind: .material, title: title, detail: index == 0 ? "A long note about many other things than this one" : nil, courseId: 12)
        }, complete: true)
        let hits = try await db.search("reading guide", scope: .everywhere, activeCourseIds: [])
        #expect(Set(hits.prefix(2).map(\.title)) == ["Reading guide", "Reading guide.pdf"])
    }

    @Test func anUpdatesAuthorIsSearchableAndKeptApartFromItsText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        var hit = SearchHit(id: "announcement-12-1", kind: .announcement, title: "Field trip", detail: "Field trip on Friday", courseId: 12)
        hit.author = "Robin Teacher"
        try await db.update(group: "bulletins-12", hits: [hit], complete: true)

        let found = try await db.search("robin", scope: .everywhere, activeCourseIds: [])
        #expect(found.map(\.id) == [hit.id])
        #expect(found.first?.author == "Robin Teacher")
        #expect(found.first?.detail == "Field trip on Friday")
    }

    @Test func anUpdateSavedWithTheJoinedAuthorKeepsItsAuthor() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        // Saved before updates had a typed author: the author led the detail, joined by " · ".
        let legacy = SearchHit(id: "announcement-12-1", kind: .announcement, title: "Field trip",
                               detail: "Robin Teacher · Field trip · bring lunch", courseId: 12)
        var unknown = SearchHit(id: "announcement-12-2", kind: .announcement, title: "Exam",
                                detail: "Room 4 · Exam at nine", courseId: 12)
        unknown.author = ""
        try await db.update(group: "bulletins-12", hits: [legacy, unknown], complete: true)

        let found = try await db.search("field", scope: .everywhere, activeCourseIds: [])
        #expect(found.first?.author == "Robin Teacher")
        #expect(found.first?.detail == "Field trip · bring lunch")
        let current = try await db.search("exam", scope: .everywhere, activeCourseIds: [])
        #expect(current.first?.author == "")
        #expect(current.first?.detail == "Room 4 · Exam at nine")
    }

    @Test func equallyGoodResultsComeNearestInTimeFirst() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func plan(_ number: Int, weeks: Int) -> SearchHit {
            SearchHit(id: "plan-\(number)", kind: .plan, title: "Session \(number) - Topic",
                      detail: "Hale, S. (20\(10 + number)), The Price of Everything", courseId: 12,
                      date: now.addingTimeInterval(Double(weeks) * 7 * 86_400))
        }
        // Another lecture between them in the index, about the author by name.
        let named = SearchHit(id: "plan-99", kind: .plan, title: "Hale", detail: "", courseId: 12,
                              date: now.addingTimeInterval(-90 * 86_400))
        try await db.update(group: "plans", hits: [plan(1, weeks: -9), plan(11, weeks: 3), plan(10, weeks: 1), named, plan(9, weeks: -2)],
                            complete: true)

        let byAuthor = try await db.search("hale", scope: .everywhere, activeCourseIds: [], now: now)
        #expect(byAuthor.map(\.id) == ["plan-99", "plan-10", "plan-9", "plan-11", "plan-1"])
        // A number typed in full wins over a nearer lecture whose number only starts with it.
        let byNumber = try await db.search("session 1", scope: .everywhere, activeCourseIds: [], now: now)
        #expect(byNumber.map(\.id) == ["plan-1", "plan-10", "plan-11"])
    }

    @Test func phrasesMatchWholeWordsAndOperatorInputIsLiteral() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        try await db.update(group: "plans", hits: [
            SearchHit(id: "1", kind: .plan, title: "Lineær regression"),
            SearchHit(id: "2", kind: .plan, title: "Lineær og multipel regression"),
            SearchHit(id: "3", kind: .plan, title: "Lineær regressionsmodel"),
        ], complete: true)
        #expect(try await db.search("\"lineær regression\"", scope: .everywhere, activeCourseIds: []).map(\.id) == ["1"])
        #expect(try await db.search("lineær OR regression*", scope: .everywhere, activeCourseIds: []).isEmpty)
        #expect(try await db.count() == 3)
    }

    @Test func aMatchPastTheVisibleLineShowsItsPassage() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let note = "We look at ageing cities with one simple model, and at who pays for it.\nRead Harbour Textbook 10.1-10.6\nWinther, S. (2020), The Price of Everything"
        var post = SearchHit(id: "post", kind: .announcement, title: "Dear all, the reading is online", detail: "Dear all, the reading is online. Winther replies on Monday.")
        post.author = "Ingrid Example"
        try await db.update(group: "plans", hits: [
            SearchHit(id: "plan", kind: .plan, title: "Session 10", detail: "Economy › Lectures › " + note), post,
        ], complete: true)
        func hit(_ id: String, _ query: String) async throws -> SearchHit? {
            try await db.search(query, scope: .everywhere, activeCourseIds: []).first { $0.id == id }
        }
        let reading = try await hit("plan", "session winther")
        #expect(reading?.matchedText == "Winther")
        #expect(reading?.excerpt?.contains("10.1-10.6 Winther, S. (2020)") == true)
        #expect(try await hit("post", "winther")?.excerpt?.contains("Winther replies") == true)
        // Already on the row: the title, or the start of the detail.
        #expect(try await hit("plan", "session")?.excerpt == nil)
        #expect(try await hit("plan", "economy")?.excerpt == nil)
        #expect(try await hit("post", "reading")?.excerpt == nil)
    }

    @Test func savedDocumentVersionsReplaceTheirTextAndRetainPagePositions() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        var asset = LocalAsset(id: "LearningToolElement-7", relativePath: "original.pdf", displayName: "Notes.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: nil, pages: [
            DocumentSearchPage(index: 3, text: "Læs om lineær regression i dette afsnit.")
        ])
        let hits = try await db.search("lineær regression", scope: .everywhere, activeCourseIds: [])
        #expect(hits.first?.document == SearchDocumentPosition(resourceKey: asset.id, version: "original.pdf", page: 3))
        #expect(hits.first?.excerpt?.contains("Læs om lineær regression") == true)
        #expect(try await db.hasDocument(resourceKey: asset.id, version: "original.pdf"))

        asset.relativePath = "updated.pdf"
        try await db.replaceDocument(asset: asset, resource: nil, pages: [DocumentSearchPage(index: 0, text: "Korrelation")])
        #expect(try await db.search("regression", scope: .everywhere, activeCourseIds: []).isEmpty)
        #expect(try await db.search("korrelation", scope: .everywhere, activeCourseIds: []).first?.document?.page == 0)
        try await db.removeDocument(resourceKey: asset.id)
        #expect(try await db.count() == 0)
        #expect(!(try await db.hasDocument(resourceKey: asset.id, version: "updated.pdf")))
    }

    @Test func enrichesCachedDocumentMetadataWithoutDiscardingEmbeddedOrOCRText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "saved.pdf", displayName: "Reading.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await index.replaceDocument(asset: asset, resource: nil, pages: [
            DocumentSearchPage(index: 0, text: "Embedded statistics chapter")
        ])
        try await index.appendOCRBatch(
            DocumentOCRBatch(startPage: 0, pages: [DocumentSearchPage(index: 1, text: "Scanned field observations")],
                             nextPage: nil),
            asset: asset, resource: nil
        )
        #expect(try await index.search("statistics", scope: .course(42), activeCourseIds: []).isEmpty)
        var resource = Resource(elementId: 7, elementType: "LearningToolElement",
                                title: "Updated Reading.pdf", courseId: 42)
        resource.path = "Course 42 / Week 1"
        #expect(try await index.enrichDocument(asset: asset, resource: resource))
        #expect(!(try await index.enrichDocument(asset: asset, resource: resource)))
        let embedded = try await index.search("statistics", scope: .course(42), activeCourseIds: [])
        #expect(embedded.first?.title == "Updated Reading.pdf")
        #expect(embedded.first?.resource == resource)
        #expect(embedded.first?.document?.page == 0)
        #expect(embedded.first?.excerpt?.contains("Embedded statistics") == true)
        let ocr = try await index.search("scanned field", scope: .course(42), activeCourseIds: [])
        #expect(ocr.first?.document?.recognizedText == true)
        #expect(ocr.first?.document?.page == 1)
        #expect(try await index.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == nil)
        #expect(try await index.count() == 2)
    }

    @Test func readsPlainTextAndReportsUnsupportedFiles() throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appendingPathComponent("notes.txt")
        try Data("Æble, øvelse og årstal 2026".utf8).write(to: text)
        #expect(try DocumentSearchText.extract(from: text) == .readable([
            DocumentSearchPage(index: nil, text: "Æble, øvelse og årstal 2026")
        ], partial: false))
        #expect(try DocumentSearchText.extract(from: root.appendingPathComponent("notes.docx")) == .unsupported)
    }

    @Test func completeCourseListRemovesOnlyEntriesWithRevokedCourseAccess() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        try await db.update(group: "mixed", hits: [
            SearchHit(id: "revoked", kind: .plan, title: "Notes", courseId: 1),
            SearchHit(id: "allowed", kind: .plan, title: "Notes", courseId: 2),
            SearchHit(id: "personal", kind: .message, title: "Notes"),
        ], complete: true)
        try await db.retainCourses([2])
        let results = try await db.search("notes", scope: .everywhere, activeCourseIds: [])
        #expect(Set(results.map(\.id)) == ["allowed", "personal"])
    }

    @Test func rebuildingClosesTheOldIndexAndKeepsSourceSnapshots() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshots = SnapshotStore(rootDirectory: root, accountKey: "a")
        let index = try await snapshots.searchDatabase()
        let records = [SearchHit(id: "saved", kind: .course, title: "Cached course")]
        try await snapshots.save(records, collection: "course-source", coverage: .complete, checkpoint: nil, at: .now)
        try await index.update(group: "courses", hits: records, complete: true)
        try await snapshots.removeSearchIndex(courseIds: [])

        await #expect(throws: SearchDatabaseError.unavailable) { try await index.count() }
        let reopened = try await snapshots.searchDatabase()
        #expect(try await reopened.count() == 0)
        #expect(await snapshots.load(SearchHit.self, collection: "course-source")?.records == records)
    }

    @Test func ocrCheckpointSurvivesReopeningAndOldRevisionsCannotOverwriteIt() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        var asset = LocalAsset(id: "file-1", relativePath: "v1.pdf", displayName: "Scan.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await index.replaceDocument(asset: asset, resource: nil, pages: [DocumentSearchPage(index: 0, text: "Embedded textbook")])
        let first = DocumentOCRBatch(startPage: 0, pages: [DocumentSearchPage(index: 1, text: "Field observations")], nextPage: 2)
        try await index.appendOCRBatch(first, asset: asset, resource: nil)

        let reopened = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == 2)
        try await reopened.appendOCRBatch(DocumentOCRBatch(startPage: 2, pages: [], nextPage: nil), asset: asset, resource: nil)
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == nil)
        try await reopened.appendOCRBatch(first, asset: asset, resource: nil)
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == nil)
        let hits = try await reopened.search("field observations", scope: .everywhere, activeCourseIds: [])
        #expect(hits.first?.document?.page == 1)
        #expect(hits.first?.document?.recognizedText == true)
        #expect(try await reopened.search("embedded textbook", scope: .everywhere, activeCourseIds: []).first?.document?.page == 0)

        try await reopened.removeRecognizedText()
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == 0)
        #expect(try await reopened.search("field observations", scope: .everywhere, activeCourseIds: []).isEmpty)
        #expect(try await reopened.search("embedded textbook", scope: .everywhere, activeCourseIds: []).first?.document?.page == 0)
        try await reopened.appendOCRBatch(first, asset: asset, resource: nil)

        let original = asset
        asset.relativePath = "v2.pdf"
        try await reopened.replaceDocument(asset: asset, resource: nil, pages: [])
        try await reopened.appendOCRBatch(first, asset: original, resource: nil)
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == 0)
        #expect(try await reopened.search("field observations", scope: .everywhere, activeCourseIds: []).isEmpty)
    }

    @Test func launchCheckListsOnlySavedFilesWhoseTextOrScanIsMissingOrOld() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        func asset(_ id: String, _ path: String) -> LocalAsset {
            LocalAsset(id: id, relativePath: path, displayName: path, byteCount: 1, contentType: nil, downloadedAt: .distantPast)
        }
        let done = asset("done", "v1.pdf"), scanning = asset("scanning", "v1.pdf"), unscanned = asset("unscanned", "v1.pdf")
        let notes = asset("notes", "v1.txt"), missing = asset("missing", "v1.pdf")
        let older = asset("older", "v1.pdf"), scannedOlder = asset("scanned-older", "v1.pdf")
        for saved in [done, scanning, unscanned, notes, older, scannedOlder] {
            try await index.replaceDocument(asset: saved, resource: nil, pages: [])
        }
        try await index.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [], nextPage: nil), asset: done, resource: nil)
        try await index.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [], nextPage: 3), asset: scanning, resource: nil)
        try await index.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [], nextPage: nil), asset: scannedOlder, resource: nil)
        var redownloaded = older
        redownloaded.relativePath = "v2.pdf"
        var rescanned = scannedOlder
        rescanned.relativePath = "v2.pdf"
        try await index.replaceDocument(asset: rescanned, resource: nil, pages: [])

        let saved = [done, scanning, unscanned, notes, missing, redownloaded, rescanned]
        #expect(try await index.documentKeysNeedingIndex(saved, includeOCR: true)
            == ["scanning", "unscanned", "missing", "older", "scanned-older"])
        #expect(try await index.documentKeysNeedingIndex(saved, includeOCR: false) == ["missing", "older"])
    }

    @Test func addingOCRToTheExistingSchemaPreservesIndexedText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let current = try SearchDatabase(url: url)
        try await current.update(group: "courses", hits: [SearchHit(id: "old", kind: .course, title: "Archived reading")], complete: true)
        try await current.close()

        // Version 3 had the same search tables and ranking index, without the OCR table.
        do {
            var database: OpaquePointer?
            let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
            defer { sqlite3_close(database) }
            try #require(opened == SQLITE_OK)
            let restoredV3 = sqlite3_exec(database, "DROP TABLE search_ocr; PRAGMA user_version = 3;", nil, nil, nil)
            try #require(restoredV3 == SQLITE_OK)
        }

        let migrated = try SearchDatabase(url: url)
        #expect(try await migrated.search("archived reading", scope: .everywhere, activeCourseIds: []).map(\.id) == ["old"])
        #expect(try await migrated.nextOCRPage(resourceKey: "file", version: "original.pdf") == 0)
    }

    @Test func upgradingFromVersion4StopsMatchingInternalIDs() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let current = try SearchDatabase(url: url)
        try await current.update(group: "plans-12", hits: [
            SearchHit(id: "plan-12-34", kind: .plan, title: "Statistik"),
            SearchHit(id: "task-3077", kind: .task, title: "Opgave 3"),
        ], complete: true)
        try await current.close()

        // Version 4 also indexed each record's ID, so "plan" or "30" matched records by their ID alone.
        do {
            var database: OpaquePointer?
            let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
            defer { sqlite3_close(database) }
            try #require(opened == SQLITE_OK)
            let restoredV4 = sqlite3_exec(database, """
                DROP TABLE search_text;
                CREATE VIRTUAL TABLE search_text USING fts5(title, detail, hit_id, content='search_records',
                    content_rowid='rowid', tokenize='unicode61', prefix='2 3');
                INSERT INTO search_text(search_text) VALUES ('rebuild');
                PRAGMA user_version = 4;
                """, nil, nil, nil)
            try #require(restoredV4 == SQLITE_OK)
        }

        let migrated = try SearchDatabase(url: url)
        #expect(try await migrated.search("plan", scope: .everywhere, activeCourseIds: []).isEmpty)
        #expect(try await migrated.search("30", scope: .everywhere, activeCourseIds: []).isEmpty)
        #expect(try await migrated.search("statistik", scope: .everywhere, activeCourseIds: []).map(\.id) == ["plan-12-34"])
        #expect(try await migrated.search("opgave 3", scope: .everywhere, activeCourseIds: []).map(\.id) == ["task-3077"])
    }

    @Test func everyPageOfOneDocumentCountsAsOneResult() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "revision.pdf", displayName: "Kompendium.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: nil, pages: (0..<40).map { (page: Int) in
            DocumentSearchPage(index: page, text: "Side \(page) om regression og residualer.")
        })
        try await db.update(group: "plans", hits: [
            SearchHit(id: "plan-a", kind: .plan, title: "Regression, uge 5"),
            SearchHit(id: "plan-b", kind: .plan, title: "Regression, uge 6"),
        ], complete: true)

        let hits = try await db.search("regression", scope: .everywhere, activeCourseIds: [], limit: 3)
        #expect(Set(hits.map { $0.document?.resourceKey ?? $0.id }) == ["plan-a", "plan-b", asset.id])
        #expect(hits.filter { $0.document != nil }.count == SearchDatabase.pagesPerDocument)
    }
}
