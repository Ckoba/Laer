import CoreGraphics
import CoreText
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

        #expect(try await reopened.search("okono", scope: .everywhere).map(\.id) == ["1"])
        #expect(try await b.search("okono", scope: .everywhere).isEmpty)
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
        #expect(try await db.search("Lecture", scope: .everywhere).first?.id == changed.id)
        #expect(try await db.count() == 2)
        #expect(try await db.update(group: "plans", hits: [changed], complete: true))
        #expect(try await db.search("Workshop", scope: .everywhere).isEmpty)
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
        #expect(try await db.search("Seminar", scope: .everywhere).first?.id == hit.id)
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

        let hits = try await db.search("notes", scope: .course(12))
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
        let hits = try await db.search("reading guide", scope: .everywhere)
        #expect(Set(hits.prefix(2).map(\.title)) == ["Reading guide", "Reading guide.pdf"])
    }

    @Test func anUpdatesAuthorIsSearchableAndKeptApartFromItsText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        var hit = SearchHit(id: "announcement-12-1", kind: .announcement, title: "Field trip", detail: "Field trip on Friday", courseId: 12)
        hit.author = "Robin Teacher"
        try await db.update(group: "bulletins-12", hits: [hit], complete: true)

        let found = try await db.search("robin", scope: .everywhere)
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

        let found = try await db.search("field", scope: .everywhere)
        #expect(found.first?.author == "Robin Teacher")
        #expect(found.first?.detail == "Field trip · bring lunch")
        let current = try await db.search("exam", scope: .everywhere)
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

        let byAuthor = try await db.search("hale", scope: .everywhere, now: now)
        #expect(byAuthor.map(\.id) == ["plan-99", "plan-10", "plan-9", "plan-11", "plan-1"])
        // A number typed in full wins over a nearer lecture whose number only starts with it.
        let byNumber = try await db.search("session 1", scope: .everywhere, now: now)
        #expect(byNumber.map(\.id) == ["plan-1", "plan-10", "plan-11"])
    }

    @Test func equallyGoodUndatedResultsComeInTheOrderOfTheirNumbers() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let titles = ["Chapter 10 Tides.pdf", "Chapter 4 Coast.pdf", "Dunes chapter.pdf", "Chapter 2 Winds.pdf", "Chapter 12 Rains.pdf"]
        try await db.update(group: "files", hits: titles.map { SearchHit(id: $0, kind: .material, title: $0, courseId: 12) }, complete: true)
        #expect(try await db.search("chapter", scope: .everywhere).map(\.title).filter { $0.hasPrefix("Chapter") }
            == ["Chapter 2 Winds.pdf", "Chapter 4 Coast.pdf", "Chapter 10 Tides.pdf", "Chapter 12 Rains.pdf"])
        // The number typed in full still comes first.
        #expect(try await db.search("chapter 1", scope: .everywhere).map(\.title) == ["Chapter 10 Tides.pdf", "Chapter 12 Rains.pdf"])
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
        #expect(try await db.search("\"lineær regression\"", scope: .everywhere).map(\.id) == ["1"])
        #expect(try await db.search("lineær OR regression*", scope: .everywhere).isEmpty)
        #expect(try await db.count() == 3)
    }

    /// Neither language puts spaces between words.
    @Test func chineseAndJapaneseAreFoundInsideARunOfText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        try await db.update(group: "plans", hits: [
            SearchHit(id: "inside", kind: .plan, title: "我们学习机器学习 Lecture 3", courseId: 1),
            SearchHit(id: "start", kind: .plan, title: "机器学习", courseId: 2),
            SearchHit(id: "detail", kind: .plan, title: "Session", detail: "今日は日本語を勉強する", courseId: 1),
            SearchHit(id: "other", kind: .plan, title: "学习机器 Prelecture 3", courseId: 1),
        ], complete: true)
        func ids(_ query: String, _ scope: SearchScope = .everywhere) async throws -> [String] {
            try await db.search(query, scope: scope).map(\.id)
        }
        #expect(try await ids("机器学习") == ["start", "inside"])
        #expect(try await ids("机器学习", .course(1)) == ["inside"])
        #expect(try await ids("日本語") == ["detail"])
        #expect(try await ids("\"学习机器\"") == ["other", "inside"])
        // Words in other scripts are still found by how they begin.
        #expect(try await ids("机器 lect") == ["inside"])
        #expect(try await ids("ecture").isEmpty)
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
            try await db.search(query, scope: .everywhere).first { $0.id == id }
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

    /// The quick search must answer as the plain one does, also where the two count letters differently.
    @Test(arguments: ["læring", "LÆRING", "resume", "e\u{301}", "ss", "ß", "fi", "ﬁ", "i", "İ", "ø", "👩‍👩‍👧", "zzz"])
    func theQuickSearchFindsWhatThePlainOneFinds(word: String) {
        let text = "👩‍👩‍👧 Om Læring og læring: re\u{301}sumé, Straße, ﬁlter, İstanbul,\r\nen øvelse"
        for text in [text, text.uppercased(), text.decomposedStringWithCanonicalMapping, ""] {
            #expect(SearchDatabase.plainPassage(of: word, in: text)
                == text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]), "\(text)")
        }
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
        let hits = try await db.search(query, scope: .everywhere)
        #expect(hits.count == 2)
        for hit in hits {
            #expect(hit.matchedText == matched)
            #expect(hit.excerpt?.contains("Læring kræver en øvelse for ældre") == true)
        }
    }

    /// QA, 29 Dec 2026: "marginal rate of transformation" opened the page at "marginal cost", its first word alone.
    @Test(arguments: [("marginal rate of transformation", "marginal rate\nof transformation"), ("transformation marginal", "transformation")])
    func aPhraseIsFoundWholeBeforeItsWords(query: String, matched: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        let text = "The marginal cost of a firm.\nThe marginal rate\nof transformation of a firm."
        let asset = LocalAsset(id: "LearningToolElement-7", relativePath: "a.pdf", displayName: "Notes.pdf",
                               byteCount: 1, contentType: "application/pdf", downloadedAt: .distantPast)
        try await db.replaceDocument(asset: asset, resource: nil, pages: [DocumentSearchPage(index: 0, text: text)])
        #expect(try await db.search(query, scope: .everywhere).first?.matchedText == matched)
    }

    /// The index folds the same letters as every other search in Laer.
    @Test(arguments: [("lukasz", "Łukasz"), ("strasse", "Straße"), ("oeuvre", "Œuvre"), ("thor", "Þor"), ("dakovic", "Đaković")])
    func lettersAKeyboardLacksAreFoundTypedPlain(plain: String, written: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await SnapshotStore(rootDirectory: root, accountKey: "a").searchDatabase()
        try await db.update(group: "plans", hits: [SearchHit(id: "plan", kind: .plan, title: "Notes by " + written)], complete: true)
        #expect(try await db.search(plain, scope: .everywhere).map(\.id) == ["plan"])
        #expect(try await db.search(written, scope: .everywhere).map(\.id) == ["plan"])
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
        let hits = try await db.search("lineær regression", scope: .everywhere)
        #expect(hits.first?.document == SearchDocumentPosition(resourceKey: asset.id, version: "original.pdf", page: 3))
        #expect(hits.first?.excerpt?.contains("Læs om lineær regression") == true)
        #expect(try await db.hasDocument(resourceKey: asset.id, version: "original.pdf"))

        asset.relativePath = "updated.pdf"
        try await db.replaceDocument(asset: asset, resource: nil, pages: [DocumentSearchPage(index: 0, text: "Korrelation")])
        #expect(try await db.search("regression", scope: .everywhere).isEmpty)
        #expect(try await db.search("korrelation", scope: .everywhere).first?.document?.page == 0)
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
        #expect(try await index.search("statistics", scope: .course(42)).isEmpty)
        var resource = Resource(elementId: 7, elementType: "LearningToolElement",
                                title: "Updated Reading.pdf", courseId: 42)
        resource.path = "Course 42 / Week 1"
        #expect(try await index.enrichDocument(asset: asset, resource: resource))
        #expect(!(try await index.enrichDocument(asset: asset, resource: resource)))
        let embedded = try await index.search("statistics", scope: .course(42))
        #expect(embedded.first?.title == "Updated Reading.pdf")
        #expect(embedded.first?.resource == resource)
        #expect(embedded.first?.document?.page == 0)
        #expect(embedded.first?.excerpt?.contains("Embedded statistics") == true)
        let ocr = try await index.search("scanned field", scope: .course(42))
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

        let preserved = try await index.search("statistics", scope: .course(42))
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

        let embedded = try await index.search("statistics", scope: .course(42))
        #expect(embedded.first?.title == "Renamed.pdf")
        #expect(embedded.first?.detail == "Course 42 / Week 2")
        #expect(embedded.first?.resource == updatedResource)
        let ocr = try await index.search("scanned page seven", scope: .course(42))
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
        let laterOCR = try await index.search("batch one second", scope: .course(42))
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
            #expect(try await index.search(text, scope: .course(42)).map(\.courseId) == [42])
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

        // A damaged file has been read and is done with. One macOS refuses, or that is gone, has not.
        for format in ["pdf", "docx", "txt"] {
            let file = root.appendingPathComponent("damaged.\(format)")
            try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: file)
            #expect(try DocumentSearchText.extract(from: file) == .unreadable)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            #expect(try DocumentSearchText.extract(from: file) == .notRead)
            try FileManager.default.removeItem(at: file)
            #expect(try DocumentSearchText.extract(from: file) == .notRead)
        }
    }

    /// Lecture slides full of pictures often are.
    @Test func aPDFLargerThan24MiBIsReadForItsText() throws {
        let file = temporaryRoot().appendingPathExtension("pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        // Noise does not compress, so the page is as large as its picture.
        let side = 3_000
        var noise = Data(count: side * side * 3)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        let provider = try #require(CGDataProvider(data: noise as CFData))
        let picture = try #require(CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: side * 3,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        var sheet = CGRect(x: 0, y: 0, width: 600, height: 600)
        let pdf = try #require(CGContext(file as CFURL, mediaBox: &sheet, nil))
        pdf.beginPDFPage(nil)
        pdf.draw(picture, in: sheet)
        let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        let line = NSAttributedString(string: "Synthetic zebra", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        pdf.textPosition = CGPoint(x: 40, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(line), pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try #require(size > 24 * 1024 * 1024)

        guard case .readable(let pages, _) = try DocumentSearchText.extract(from: file) else {
            Issue.record("The file was not read")
            return
        }
        #expect(pages.first?.text.contains("Synthetic zebra") == true)
    }

    /// They were marked as read, so nothing would read them now that they are not too large.
    @Test func filesAnEarlierReleaseSkippedAreReadAgainOnce() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        func asset(_ id: String) -> LocalAsset {
            LocalAsset(id: id, relativePath: "v1.pdf", displayName: "\(id).pdf", byteCount: 1, contentType: nil, downloadedAt: .distantPast)
        }
        let skipped = asset("skipped"), read = asset("read"), scan = asset("scan"), ordinary = asset("ordinary")
        let page = DocumentSearchPage(index: 0, text: "Synthetic zebra")
        let earlier = try SearchDatabase(url: url)
        try await earlier.replaceDocument(asset: skipped, resource: nil, pages: [])
        try await earlier.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [], nextPage: nil), asset: skipped, resource: nil)
        try await earlier.replaceDocument(asset: read, resource: nil, pages: [page])
        try await earlier.replaceDocument(asset: scan, resource: nil, pages: [])
        try await earlier.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [page], nextPage: nil), asset: scan, resource: nil)
        // An ordinary PDF: its pages have text, so there was nothing to recognize.
        try await earlier.replaceDocument(asset: ordinary, resource: nil, pages: [page])
        try await earlier.appendOCRBatch(DocumentOCRBatch(startPage: 0, pages: [], nextPage: nil), asset: ordinary, resource: nil)
        try await earlier.close()
        try executeSQL("DELETE FROM search_versions WHERE collection = 'file-size'", at: url)

        let updated = try SearchDatabase(url: url)
        #expect(try await updated.documentKeysNeedingIndex([skipped, read], includeOCR: false) == ["skipped"])
        #expect(try await updated.nextOCRPage(resourceKey: "skipped", version: "v1.pdf") == 0)
        #expect(try await updated.nextOCRPage(resourceKey: "scan", version: "v1.pdf") == nil, "A scan with text is not recognized again")
        #expect(try await updated.documentKeysNeedingIndex([skipped, scan, ordinary], includeOCR: true) == ["skipped"],
                "A file with text is read again")
        #expect(try await updated.search("zebra", scope: .everywhere).count == 3)
        // One that has no text at all is not read at every launch.
        try await updated.replaceDocument(asset: skipped, resource: nil, pages: [])
        try await updated.close()
        let next = try SearchDatabase(url: url)
        #expect(try await next.documentKeysNeedingIndex([skipped], includeOCR: false).isEmpty)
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
        let results = try await db.search("notes", scope: .everywhere)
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
        let hits = try await reopened.search("field observations", scope: .everywhere)
        #expect(hits.first?.document?.page == 1)
        #expect(hits.first?.document?.recognizedText == true)
        #expect(try await reopened.search("embedded textbook", scope: .everywhere).first?.document?.page == 0)

        try await reopened.removeRecognizedText()
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == 0)
        #expect(try await reopened.search("field observations", scope: .everywhere).isEmpty)
        #expect(try await reopened.search("embedded textbook", scope: .everywhere).first?.document?.page == 0)
        try await reopened.appendOCRBatch(first, asset: asset, resource: nil)

        let original = asset
        asset.relativePath = "v2.pdf"
        try await reopened.replaceDocument(asset: asset, resource: nil, pages: [])
        try await reopened.appendOCRBatch(first, asset: original, resource: nil)
        #expect(try await reopened.nextOCRPage(resourceKey: asset.id, version: asset.relativePath) == 0)
        #expect(try await reopened.search("field observations", scope: .everywhere).isEmpty)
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
        #expect(try await migrated.search("archived reading", scope: .everywhere).map(\.id) == ["old"])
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
        #expect(try await migrated.search("plan", scope: .everywhere).isEmpty)
        #expect(try await migrated.search("30", scope: .everywhere).isEmpty)
        #expect(try await migrated.search("statistik", scope: .everywhere).map(\.id) == ["plan-12-34"])
        #expect(try await migrated.search("opgave 3", scope: .everywhere).map(\.id) == ["task-3077"])
    }

    @Test func lettersIndexedByAnEarlierReleaseAreSpelledOutOnce() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let current = try SearchDatabase(url: url)
        try await current.update(group: "plans-12", hits: [
            SearchHit(id: "plan", kind: .plan, title: "Notes by Łukasz", detail: "Große Straße"),
            SearchHit(id: "other", kind: .plan, title: "Statistik"),
        ], complete: true)
        try await current.close()

        func change(_ statements: String) throws {
            var database: OpaquePointer?
            let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
            defer { sqlite3_close(database) }
            try #require(opened == SQLITE_OK)
            try #require(sqlite3_exec(database, statements, nil, nil, nil) == SQLITE_OK)
        }
        // Earlier releases kept every letter but "ø" and "æ" as it was written.
        try change("""
            UPDATE search_records SET title = 'notes by łukasz', detail = 'große straße' WHERE hit_id = 'plan';
            DELETE FROM search_versions WHERE collection = 'text-fold';
            CREATE TRIGGER refused BEFORE UPDATE ON search_records BEGIN SELECT RAISE(FAIL, 'full'); END;
            """)

        // A respelling that fails, as on a full disk, leaves a search that works, and is tried again.
        let unchanged = try SearchDatabase(url: url)
        #expect(try await unchanged.search("statistik", scope: .everywhere).map(\.id) == ["other"])
        try await unchanged.close()
        try change("DROP TRIGGER refused;")

        let migrated = try SearchDatabase(url: url)
        for query in ["lukasz", "Łukasz", "strasse", "Straße"] {
            #expect(try await migrated.search(query, scope: .everywhere).map(\.id) == ["plan"], "\(query)")
        }
        #expect(try await migrated.search("statistik", scope: .everywhere).map(\.id) == ["other"])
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

        let hits = try await db.search("regression", scope: .everywhere, limit: 3)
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

        let hits = try await db.search("", scope: .everywhere, fileExtension: "pdf", limit: 2)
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
            let found = try await db.search("lecture", scope: .everywhere, limit: limit)
            #expect(found.filter { $0.document != nil }.count == pages, "limit \(limit)")
        }
    }

    /// Released versions refuse a higher schema version and only a rebuild in Settings recovers from it.
    /// They also fail on any trigger or table that needs something they lack.
    @Test func releasedVersionsCanStillOpenTheIndex() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("search.sqlite")
        let db = try SearchDatabase(url: url)
        try await db.update(group: "plans", hits: [SearchHit(id: "plan-1", kind: .plan, title: "Lecture 1")], complete: true)
        #expect(try await db.search("lec", scope: .everywhere).map(\.id) == ["plan-1"])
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
        let course10 = try await db.search("budget", scope: .course(10), limit: 10, now: now)
        let ids = course10.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(Set(ids.prefix(4)) == ["plan-a", "plan-b", "plan-c", "material-7"])
        #expect(ids.contains("post-1"))
        #expect(ids.contains("post-2"))
        #expect(course10.contains { $0.document?.page == 0 })
        #expect(course10.contains { $0.document?.page == 1 })
        #expect(!ids.contains("task-20"))

        // Course scope filter.
        let course20 = try await db.search("budget", scope: .course(20), limit: 10, now: now)
        #expect(course20.map(\.id) == ["task-20"])

        // Kind filter that leaves only detail matches.
        let postsOnly = try await db.search("budget", scope: .everywhere, kinds: [.announcement], limit: 10, now: now)
        #expect(Set(postsOnly.map(\.id)) == ["post-1", "post-2"])

        // File extension filter keeps the file and its pages.
        let pdfsOnly = try await db.search("budget", scope: .everywhere, fileExtension: "pdf", limit: 10, now: now)
        #expect(pdfsOnly.contains { $0.id == "material-7" })
        #expect(pdfsOnly.contains { $0.document?.resourceKey == savedResource.id })

        // A word only in the file's text returns page + excerpt.
        let bodyOnly = try await db.search("uniquebodyonly", scope: .everywhere, limit: 10, now: now)
        #expect(bodyOnly.count == 1)
        #expect(bodyOnly.first?.document?.page == 1)
        #expect(bodyOnly.first?.excerpt?.contains("Uniquebodyonly") == true)

        // No-match returns empty cleanly.
        #expect(try await db.search("no-such-term-xyz", scope: .everywhere, limit: 10, now: now).isEmpty)
    }
}
