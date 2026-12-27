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

    @Test func unchangedGroupsStayReadOnlyAndChangesReachSearch() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let db = try SearchDatabase(url: url)
        let first = SearchHit(id: "one", kind: .plan, title: "Seminar")
        let second = SearchHit(id: "two", kind: .plan, title: "Workshop")
        #expect(try await db.update(group: "plans", hits: [first, second], complete: true))

        // A second WAL writer still permits reads, but a write transaction would fail.
        var locker: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &locker, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(locker) }
        try #require(sqlite3_exec(locker, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        #expect(try await !db.update(group: "plans", hits: [second, first], complete: true))
        #expect(try await !db.update(group: "plans", hits: [first], complete: false))
        try #require(sqlite3_exec(locker, "ROLLBACK", nil, nil, nil) == SQLITE_OK)

        var changed = first
        changed.title = "Lecture"
        #expect(try await db.update(group: "plans", hits: [changed], complete: false))
        #expect(try await db.search("Lecture", scope: .everywhere, activeCourseIds: []).first?.id == changed.id)
        #expect(try await db.count() == 2)
        #expect(try await db.update(group: "plans", hits: [changed], complete: true))
        #expect(try await db.search("Workshop", scope: .everywhere, activeCourseIds: []).isEmpty)
    }

    @Test func completeRefreshRepairsAnUnreadablePayload() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let db = try SearchDatabase(url: url)
        let hit = SearchHit(id: "one", kind: .plan, title: "Seminar")
        try await db.update(group: "plans", hits: [hit], complete: true)
        try executeSQL("UPDATE search_records SET payload = '{}' WHERE hit_id = 'one'", at: url)

        let repaired = try await db.update(group: "plans", hits: [hit], complete: true)
        #expect(repaired)
        #expect(try await db.search("Seminar", scope: .everywhere, activeCourseIds: []).first?.id == hit.id)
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
        #expect(try await !db.update(group: "plans", hits: [first], complete: false))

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

    /// The index reads "æ" as "ae" and "ø" as "o", so the passage has to be found the same way.
    @Test(arguments: [("laering", "Læring"), ("ovelse", "øvelse"), ("LÆRING", "Læring"), ("aeldre", "ældre")])
    func aMatchByFoldedSpellingShowsItsPassage(query: String, matched: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let filler = String(repeating: "Café notes on the first part. ", count: 20)
        let text = filler + "Læring kræver en øvelse for ældre. " + filler
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "a.pdf", displayName: "Notes.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: nil, pages: [DocumentSearchPage(index: 0, text: text)])
        try await db.update(group: "plans", hits: [SearchHit(id: "plan", kind: .plan, title: "Session 1", detail: text)], complete: true)
        let hits = try await db.search(query, scope: .everywhere, activeCourseIds: [])
        #expect(hits.count == 2)
        for hit in hits {
            #expect(hit.matchedText == matched)
            #expect(hit.excerpt?.contains("Læring kræver en øvelse for ældre") == true)
        }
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

    private func executeSQL(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func scalarSQL(_ sql: String, at url: URL) throws -> Int64 {
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        var statement: OpaquePointer?
        try #require(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_step(statement) == SQLITE_ROW)
        return sqlite3_column_int64(statement, 0)
    }

    @Test func enrichingAcrossFolderAndPlanPassesPreservesOptionalFieldsWithoutRewriting() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let index = try SearchDatabase(url: url)
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "saved.pdf", displayName: "Reading.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        var folderResource = Resource(
            elementId: 7, elementType: "LearningToolElement", title: "Reading.pdf",
            courseId: 42, url: "/File/View.aspx?id=7", contentUrl: "/Content/7",
            learningObjectId: 101, learningObjectInstanceId: 202
        )
        folderResource.path = "Course 42 / Week 1"
        folderResource.learningToolId = 12
        folderResource.active = true
        folderResource.isTopicOrPlanFolder = false

        try await index.replaceDocument(asset: asset, resource: folderResource, pages: (0..<6).map { (page: Int) in
            DocumentSearchPage(index: page, text: "Embedded page \(page) statistics chapter")
        })
        try await index.appendOCRBatch(
            DocumentOCRBatch(
                startPage: 0,
                pages: [
                    DocumentSearchPage(index: 6, text: "Scanned page six observations"),
                    DocumentSearchPage(index: 7, text: "Scanned page seven observations"),
                ],
                nextPage: nil
            ),
            asset: asset, resource: folderResource
        )
        try executeSQL("""
            CREATE TABLE test_updates(id INTEGER PRIMARY KEY);
            CREATE TRIGGER test_count_updates AFTER UPDATE ON search_records BEGIN
                INSERT INTO test_updates VALUES (NULL);
            END;
            """, at: url)

        // Plan listings omit path, contentUrl, learning IDs, active and isTopicOrPlanFolder.
        let planResource = Resource(elementId: 7, elementType: "LearningToolElement", title: "Reading.pdf", courseId: 42, url: "/File/View.aspx?id=7")
        #expect(!(try await index.enrichDocument(asset: asset, resource: planResource)))
        #expect(!(try await index.enrichDocument(asset: asset, resource: folderResource)))
        #expect(!(try await index.enrichDocument(asset: asset, resource: planResource)))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 0)

        let preserved = try await index.search("statistics", scope: .course(42), activeCourseIds: [])
        #expect(preserved.first?.resource == folderResource)

        // Explicit changes still update every page row and stay stable across the next plan pass.
        var updatedResource = folderResource
        updatedResource.title = "Renamed.pdf"
        updatedResource.path = "Course 42 / Week 2"
        updatedResource.active = false
        updatedResource.isTopicOrPlanFolder = true
        #expect(try await index.enrichDocument(asset: asset, resource: updatedResource))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 8)

        let renamedPlan = Resource(elementId: 7, elementType: "LearningToolElement", title: "Renamed.pdf", courseId: 42)
        #expect(!(try await index.enrichDocument(asset: asset, resource: renamedPlan)))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 8)

        let embedded = try await index.search("statistics", scope: .course(42), activeCourseIds: [])
        #expect(embedded.first?.title == "Renamed.pdf")
        #expect(embedded.first?.detail == "Course 42 / Week 2")
        #expect(embedded.first?.resource == updatedResource)
        let ocr = try await index.search("scanned page seven", scope: .course(42), activeCourseIds: [])
        #expect(ocr.first?.title == "Renamed.pdf")
        #expect(ocr.first?.resource == updatedResource)
    }

    @Test func unchangedEnrichSkipsWriteLockAndCatchesLaterOCRBatches() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let index = try SearchDatabase(url: url)
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "saved.pdf", displayName: "Reading.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        var folderResource = Resource(elementId: 7, elementType: "LearningToolElement", title: "Reading.pdf", courseId: 42)
        folderResource.path = "Course 42 / Week 1"
        folderResource.active = true
        folderResource.isTopicOrPlanFolder = false

        try await index.replaceDocument(asset: asset, resource: folderResource, pages: (0..<4).map { (page: Int) in
            DocumentSearchPage(index: page, text: "Embedded page \(page) regression")
        })
        try await index.appendOCRBatch(
            DocumentOCRBatch(startPage: 0, pages: [
                DocumentSearchPage(index: 4, text: "Scanned batch zero"),
                DocumentSearchPage(index: 5, text: "Scanned batch zero second"),
            ], nextPage: 6),
            asset: asset, resource: folderResource
        )
        try executeSQL("""
            CREATE TABLE test_updates(id INTEGER PRIMARY KEY);
            CREATE TRIGGER test_count_updates AFTER UPDATE ON search_records BEGIN
                INSERT INTO test_updates VALUES (NULL);
            END;
            """, at: url)

        // Hold a WAL write lock on a second connection: an unchanged enrich must stay read-only.
        var locker: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &locker, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer {
            _ = sqlite3_exec(locker, "ROLLBACK;", nil, nil, nil)
            sqlite3_close(locker)
        }
        try #require(sqlite3_exec(locker, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK)
        let planResource = Resource(elementId: 7, elementType: "LearningToolElement", title: "Reading.pdf", courseId: 42)
        #expect(!(try await index.enrichDocument(asset: asset, resource: planResource)))
        try #require(sqlite3_exec(locker, "ROLLBACK;", nil, nil, nil) == SQLITE_OK)
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 0)

        // A later OCR batch written without resource metadata must still be enriched without touching embedded rows.
        try await index.appendOCRBatch(
            DocumentOCRBatch(startPage: 6, pages: [
                DocumentSearchPage(index: 6, text: "Scanned batch one"),
                DocumentSearchPage(index: 7, text: "Scanned batch one second"),
            ], nextPage: nil),
            asset: asset, resource: nil
        )
        #expect(try await index.enrichDocument(asset: asset, resource: folderResource))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 2)
        let laterOCR = try await index.search("batch one second", scope: .course(42), activeCourseIds: [])
        #expect(laterOCR.first?.resource == folderResource)
        #expect(!(try await index.enrichDocument(asset: asset, resource: planResource)))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 2)

        // A scanned file with no embedded text rows still enriches its OCR rows.
        let scannedAsset = LocalAsset(id: "LearningToolElement-8", relativePath: "scan.pdf", displayName: "Scan.pdf",
                                      byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        var scannedFolder = Resource(elementId: 8, elementType: "LearningToolElement", title: "Scan.pdf", courseId: 42)
        scannedFolder.active = true
        try await index.replaceDocument(asset: scannedAsset, resource: nil, pages: [])
        try await index.appendOCRBatch(
            DocumentOCRBatch(startPage: 0, pages: [DocumentSearchPage(index: 0, text: "Only scanned text")], nextPage: nil),
            asset: scannedAsset, resource: nil
        )
        #expect(try await index.enrichDocument(asset: scannedAsset, resource: scannedFolder))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 3)
        let scannedPlan = Resource(elementId: 8, elementType: "LearningToolElement", title: "Scan.pdf", courseId: 42)
        #expect(!(try await index.enrichDocument(asset: scannedAsset, resource: scannedPlan)))
        #expect(try scalarSQL("SELECT COUNT(*) FROM test_updates", at: url) == 3)
    }

    /// At launch and when scanned text is switched on, only the saved file itself is known.
    @Test func aSavedFilesOwnCourseIsKeptWhenItsResourceIsNotKnown() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        var asset = LocalAsset(id: "LearningToolElement-7", relativePath: "saved.pdf", displayName: "Reading.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        asset.courseId = 42
        try await index.replaceDocument(asset: asset, resource: nil, pages: [
            DocumentSearchPage(index: 0, text: "Embedded statistics chapter")
        ])
        try await index.appendOCRBatch(
            DocumentOCRBatch(startPage: 0, pages: [DocumentSearchPage(index: 1, text: "Scanned field observations")],
                             nextPage: nil),
            asset: asset, resource: nil
        )
        for text in ["statistics", "scanned field"] {
            #expect(try await index.search(text, scope: .course(42), activeCourseIds: []).first?.courseId == 42)
            #expect(try await index.search(text, scope: .activeCourses, activeCourseIds: [42]).count == 1)
        }
        try await index.retainCourses([1])
        #expect(try await index.count() == 0)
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
        #expect(try DocumentSearchText.extract(from: root.appendingPathComponent("notes.doc")) == .unsupported)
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

    /// A saved file found by its name and by its text is one result, so it takes one place under the limit.
    @Test func aFileFoundByNameAndByTextCountsAsOneResult() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let saved = Resource(elementId: 7, elementType: "LearningToolElement", title: "Regression A.pdf")
        let asset = LocalAsset(id: saved.id, relativePath: "a.pdf", displayName: "Regression A.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: saved, pages: [DocumentSearchPage(index: 0, text: "Regression")])
        var file = SearchHit(id: "material-a", kind: .material, title: "Regression A.pdf")
        file.resource = saved
        try await db.update(group: "files", hits: [file, SearchHit(id: "material-b", kind: .material, title: "Regression B.pdf")],
                            complete: true)

        let hits = try await db.search("", scope: .everywhere, activeCourseIds: [], fileExtension: "pdf", limit: 2)
        #expect(hits.contains { $0.id == "material-a" })
        #expect(hits.contains { $0.document?.resourceKey == saved.id })
        #expect(hits.contains { $0.id == "material-b" }, "The file's text took the next file's place")
    }
    /// 70 saved files whose names and text both match a broad word, asked for as the app asks (60 visible and 1 more).
    @Test func aBroadWordKeepsThePagesOfListedFilesAtTheLimit() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try SearchDatabase(url: root.appendingPathComponent("search.sqlite"))
        var hits: [SearchHit] = []
        for n in 0..<70 {
            let resource = Resource(elementId: n, elementType: "LearningToolElement", title: "Lecture \(n).pdf", courseId: 1)
            hits.append(SearchHit(id: "material-1-\(resource.id)", kind: .material, title: resource.title, courseId: 1,
                                  fileExtension: "pdf", resource: resource))
            let asset = LocalAsset(id: resource.id, relativePath: "\(n).pdf", displayName: resource.title,
                                   byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
            try await db.replaceDocument(asset: asset, resource: resource, pages: (0..<3).map { (page: Int) in
                DocumentSearchPage(index: page, text: "This lecture covers part \(page).")
            })
        }
        try await db.update(group: "materials", hits: hits, complete: true)

        for (limit, pages) in [(61, 183), (200, 210)] {
            let found = try await db.search("lecture", scope: .everywhere, activeCourseIds: [], limit: limit)
            #expect(found.filter { $0.document != nil }.count == pages, "limit \(limit)")
        }
    }

    @Test func resultsAndTheirOrderMatchTheBuiltInRank() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let db = try SearchDatabase(url: url)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let words = ["lecture", "budget", "market", "theory", "reading", "method", "analysis", "model", "policy", "session"]
        var seed: UInt64 = 42
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        func text(_ count: Int) -> String {
            (0..<count).map { _ in random(4) == 0 ? words[random(words.count)] : "filler\(random(300))" }.joined(separator: " ")
        }
        for course in 0..<2 {
            var hits = (0..<150).map { n -> SearchHit in
                let kind: SearchKind = [.plan, .announcement, .event, .task][n % 4]
                return SearchHit(id: "\(kind.rawValue)-\(course)-\(n)", kind: kind,
                                 title: "\(words[random(words.count)]) \(n) \(words[random(words.count)])",
                                 detail: text(5 + random(40)), courseId: course,
                                 date: now.addingTimeInterval(Double(random(200) - 100) * 86_400))
            }
            for n in 0..<25 {
                let title = n == 0 ? "Onlytitle \(course).pdf" : "\(words[random(words.count)]) \(n).pdf"
                let resource = Resource(elementId: course * 100 + n, elementType: "LearningToolElement", title: title, courseId: course)
                hits.append(SearchHit(id: "material-\(resource.id)", kind: .material, title: title, courseId: course,
                                      fileExtension: "pdf", resource: resource))
                let asset = LocalAsset(id: resource.id, relativePath: "\(course)-\(n).pdf", displayName: title, byteCount: 1,
                                       contentType: "application/pdf", courseId: course, downloadedAt: .distantPast)
                try await db.replaceDocument(asset: asset, resource: resource, pages: (0..<8).map {
                    DocumentSearchPage(index: $0, text: text(20 + random(60)) + (n == 1 && $0 == 5 ? " onlypage" : ""))
                })
            }
            try await db.update(group: "course-\(course)", hits: hits, complete: true)
        }

        let builtIn = try SearchDatabase(url: url, rank: "bm25(8.0, 1.0)")
        // Common, prefix, rare, title only, page text only, several words, a phrase and no match.
        for query in ["lecture", "l", "le", "lec", "filler7", "filler123", "onlytitle", "onlypage", "lecture budget",
                      "market l filler1", "\"market theory\"", "missing"] {
            for (limit, scope) in [(1, SearchScope.everywhere), (61, .everywhere), (200, .everywhere), (501, .everywhere), (61, .course(1))] {
                let expected = try await builtIn.search(query, scope: scope, activeCourseIds: [], limit: limit, now: now)
                let found = try await db.search(query, scope: scope, activeCourseIds: [], limit: limit, now: now)
                #expect(expected.isEmpty == (query == "missing"))
                #expect(found == expected, "\(query), limit \(limit), \(scope)")
            }
        }
        try await db.close()

        // The scores themselves, so a rank that only keeps the order fails.
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        try SearchRank.register(on: #require(database))
        for match in ["lecture", "l*", "lec*", "onlypage", "lecture budget", "market l* filler1*", "\"market theory\"", "title: budget"] {
            var statement: OpaquePointer?
            try #require(sqlite3_prepare_v2(database, """
                SELECT \(SearchRank.function.dropLast(2))(search_text), bm25(search_text, 8.0, 1.0)
                FROM search_text WHERE search_text MATCH '\(match)'
                """, -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            var rows = 0
            var different = 0
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows += 1
                if sqlite3_column_double(statement, 0) != sqlite3_column_double(statement, 1) { different += 1 }
                status = sqlite3_step(statement)
            }
            #expect(status == SQLITE_DONE)
            #expect(rows > 0, "\(match)")
            #expect(different == 0, "\(different) of \(rows) scores differ for \(match)")
        }
    }

    /// Row lengths come from FTS5's own table. A trap on damaged bytes would close Laer, so they have to fail the search.
    /// macOS lets nobody write to that table, so this checks the bytes without a database.
    @Test func damagedRowLengthsAreRejected() {
        func length(_ bytes: [UInt8]) -> Int? { bytes.withUnsafeBytes { SearchRank.length(in: $0) } }
        #expect(length([2, 1]) == 3)
        #expect(length([0, 0]) == 0)
        #expect(length([0x81, 0x00, 10]) == 138)
        let largest: [UInt8] = [0x87, 0xff, 0xff, 0xff, 0x7f]
        #expect(length(largest + largest) == 2 * Int(Int32.max))

        let damaged: [[UInt8]] = [
            Array(repeating: 0xff, count: 8) + [0x7f, 1], Array(repeating: 0xff, count: 9) + [0x7f, 1],
            Array(repeating: 0x80, count: 9) + [1, 2], [2] + Array(repeating: 0x80, count: 5) + [1],
            [0x88, 0x80, 0x80, 0x80, 0x00, 1], [], [5], [5, 0x81], [5, 5, 5], [5, 5, 0x80],
        ]
        for bytes in damaged { #expect(length(bytes) == nil, "\(bytes)") }
    }

    /// Released versions refuse a higher schema version and only a rebuild in Settings recovers from it.
    /// They also fail on any trigger or table that needs something they lack.
    @Test func releasedVersionsCanStillOpenTheIndex() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let db = try SearchDatabase(url: url)
        try await db.update(group: "plans", hits: [SearchHit(id: "plan-1", kind: .plan, title: "Lecture 1")], complete: true)
        #expect(try await db.search("lec", scope: .everywhere, activeCourseIds: []).map(\.id) == ["plan-1"])
        try await db.close()

        #expect(try scalarSQL("PRAGMA user_version", at: url) == 5)
        #expect(try scalarSQL("""
            SELECT COUNT(*) FROM sqlite_schema WHERE type IN ('table', 'trigger') AND name NOT IN (
                'search_records', 'search_versions', 'search_ocr', 'search_text', 'search_text_data', 'search_text_idx',
                'search_text_docsize', 'search_text_config',
                'search_records_insert', 'search_records_delete', 'search_records_update')
            """, at: url) == 0)
        #expect(try scalarSQL("SELECT COUNT(*) FROM search_text_config WHERE k = 'rank' AND v = 'bm25(8.0, 1.0)'", at: url) == 1)
    }

    @Test func aBroadWordFindsTitlesTextAndPagesOnceWithinTheFilters() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let now = Date(timeIntervalSince1970: 1_790_000_000)

        let savedResource = Resource(elementId: 7, elementType: "LearningToolElement",
                                     title: "Budget Report.pdf", courseId: 10)
        var materialHit = SearchHit(id: "material-7", kind: .material, title: "Budget Report.pdf", courseId: 10)
        materialHit.resource = savedResource

        try await db.update(group: "course-10", hits: [
            SearchHit(id: "plan-a", kind: .plan, title: "Budget Session 1", detail: "Introduction", courseId: 10,
                      date: now.addingTimeInterval(-60 * 86_400)),
            SearchHit(id: "plan-b", kind: .plan, title: "Budget Session 2", detail: "Forecasting", courseId: 10,
                      date: now.addingTimeInterval(-30 * 86_400)),
            SearchHit(id: "plan-c", kind: .plan, title: "Budget Session 3", detail: "Review", courseId: 10,
                      date: now.addingTimeInterval(-10 * 86_400)),
            SearchHit(id: "post-1", kind: .announcement, title: "Weekly update", detail: "Please check the budget spreadsheet", courseId: 10,
                      date: now.addingTimeInterval(-86_400)),
            SearchHit(id: "post-2", kind: .announcement, title: "Reminder", detail: "Submit budget notes by Friday", courseId: 10,
                      date: now.addingTimeInterval(-2 * 86_400)),
            materialHit,
        ], complete: true)
        try await db.update(group: "course-20", hits: [
            SearchHit(id: "task-20", kind: .task, title: "Budget Assignment", courseId: 20),
        ], complete: true)

        let asset = LocalAsset(id: savedResource.id, relativePath: "budget.pdf",
                               displayName: "Budget Report.pdf", byteCount: 256,
                               contentType: "application/pdf", courseId: 10, downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: savedResource, pages: [
            DocumentSearchPage(index: 0, text: "Budget summary table for quarter one."),
            DocumentSearchPage(index: 1, text: "Uniquebodyonly appendix on budget variances."),
        ])

        // Each result once: title hits stay ahead of detail-only hits even if detail-only hits are newer.
        let course10 = try await db.search("budget", scope: .course(10), activeCourseIds: [], limit: 10, now: now)
        let ids = course10.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(Set(ids.prefix(4)) == ["plan-a", "plan-b", "plan-c", "material-7"])
        #expect(ids.contains("post-1"))
        #expect(ids.contains("post-2"))
        #expect(course10.contains { $0.document?.page == 0 })
        #expect(course10.contains { $0.document?.page == 1 })
        #expect(!ids.contains("task-20"))

        // Course scope filter.
        let course20 = try await db.search("budget", scope: .course(20), activeCourseIds: [], limit: 10, now: now)
        #expect(course20.map(\.id) == ["task-20"])

        // Kind filter that leaves only detail matches.
        let postsOnly = try await db.search("budget", scope: .everywhere, activeCourseIds: [], kinds: [.announcement], limit: 10, now: now)
        #expect(Set(postsOnly.map(\.id)) == ["post-1", "post-2"])

        // File extension filter keeps the file and its pages.
        let pdfsOnly = try await db.search("budget", scope: .everywhere, activeCourseIds: [], fileExtension: "pdf", limit: 10, now: now)
        #expect(pdfsOnly.contains { $0.id == "material-7" })
        #expect(pdfsOnly.contains { $0.document?.resourceKey == savedResource.id })

        // A word only in the file's text returns page + excerpt.
        let bodyOnly = try await db.search("uniquebodyonly", scope: .everywhere, activeCourseIds: [], limit: 10, now: now)
        #expect(bodyOnly.count == 1)
        #expect(bodyOnly.first?.document?.page == 1)
        #expect(bodyOnly.first?.excerpt?.contains("Uniquebodyonly") == true)

        // No-match returns empty cleanly.
        #expect(try await db.search("no-such-term-xyz", scope: .everywhere, activeCourseIds: [], limit: 10, now: now).isEmpty)
    }
}
