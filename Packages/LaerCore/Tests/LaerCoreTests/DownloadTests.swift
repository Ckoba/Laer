import Foundation
import LaerFixtures
import Testing
@testable import LaerCore

func stageFile(in root: URL, bytes: Data) throws -> URL {
    let staging = root.appendingPathComponent("Staging", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let url = staging.appendingPathComponent(UUID().uuidString)
    try bytes.write(to: url)
    return url
}

@Suite struct DownloadStoreTests {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let pdf = Data("%PDF-1.7 synthetic".utf8)

    @Test func batchMatchesIndividualLookupsAfterFinderChanges() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        var assets: [LocalAsset] = []
        for index in 0..<40 {
            let staged = try stageFile(in: root, bytes: pdf)
            let asset = try await store.commit(stagedFile: staged, resourceKey: "file-\(index)",
                                               suggestedName: "Notes.pdf", contentType: "application/pdf", at: date)
            assets.append(asset)
        }
        let removed = await store.fileURL(for: assets[0])
        try FileManager.default.removeItem(at: removed)
        let renamed = await store.fileURL(for: assets[1])
        try FileManager.default.moveItem(at: renamed, to: renamed.deletingPathExtension().appendingPathExtension("PDF"))
        // The volume decides whether the original spelling still resolves.
        let expected = assets.filter { store.fileURLIfPresent(for: $0) != nil }
        var lookups: [String] = []
        let copies = store.copiesOnDisk(assets) { asset in
            lookups.append(asset.id)
            return store.fileURLIfPresent(for: asset)
        }
        #expect(copies.map(\.id) == expected.map(\.id))
        #expect(lookups == [assets[0].id, assets[1].id])
    }

    @Test func commitStoresFileUnderOpaquePath() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let staged = try stageFile(in: root, bytes: pdf)
        let asset = try await store.commit(stagedFile: staged, resourceKey: "r1", suggestedName: "Week 1 Notes.PDF", contentType: "application/pdf", at: date)

        #expect(asset.displayName == "Week 1 Notes.PDF")
        #expect(asset.relativePath.hasSuffix(".pdf"))
        #expect(!asset.relativePath.contains("Week"))
        #expect(asset.byteCount == Int64(pdf.count))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(try Data(contentsOf: await store.fileURL(for: asset)) == pdf)

        let reopened = DownloadStore(rootDirectory: root, accountKey: "a")
        #expect(await reopened.asset(for: "r1") == asset)
    }

    @Test func aRetiredStoreChangesNothing() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let asset = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "Notes.pdf",
                                           contentType: "application/pdf", at: date, isAutoPrefetched: true)
        await store.retire()

        let late = try stageFile(in: root, bytes: pdf)
        await #expect(throws: CancellationError.self) {
            try await store.commit(stagedFile: late, resourceKey: "r2", suggestedName: "Late.pdf", contentType: "application/pdf", at: date)
        }
        #expect(FileManager.default.fileExists(atPath: late.path))
        #expect(try await store.rekey(asset, to: "r3") == nil)
        try? await store.remove(resourceKey: "r1")
        try? await store.markKept(resourceKey: "r1")
        #expect(try await store.evictAutoPrefetchedIfNeeded(maxBytes: 0) == [])
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").allAssets() == [asset])
    }

    @Test func removingAnAssetAfterRekeyRemovesTheFile() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let staged = try stageFile(in: root, bytes: pdf)
        let old = try await store.commit(stagedFile: staged, resourceKey: "A", suggestedName: "n.pdf", contentType: "application/pdf", at: date)
        let renamed = try #require(try await store.rekey(old, to: "B"))
        #expect(try await store.remove(old))
        #expect(await store.allAssets().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: await store.fileURL(for: renamed).path))
    }

    @Test func removingAnUnknownAssetReportsFailure() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let staged = try stageFile(in: root, bytes: pdf)
        var other = try await store.commit(stagedFile: staged, resourceKey: "A", suggestedName: "n.pdf", contentType: "application/pdf", at: date)
        other.relativePath = "unknown.pdf"
        #expect(try await store.remove(other) == false)
        #expect(await store.allAssets().count == 1)
    }

    @Test func loginHTMLIsRejected() throws {
        let root = try makeTemporaryRoot()
        let login = try stageFile(in: root, bytes: Data("\u{FEFF}\n  <!DOCTYPE html><html><body><form action=\"/login\"></form></body></html>".utf8))
        #expect(throws: DownloadError.notADocument) {
            try DownloadStore.validate(fileAt: login, contentType: "application/octet-stream")
        }
        #expect(throws: DownloadError.notADocument) {
            try DownloadStore.validate(fileAt: login, contentType: nil)
        }
        let pdfFile = try stageFile(in: root, bytes: pdf)
        #expect(throws: DownloadError.notADocument) {
            try DownloadStore.validate(fileAt: pdfFile, contentType: "text/html; charset=utf-8")
        }
        let empty = try stageFile(in: root, bytes: Data())
        #expect(throws: DownloadError.invalidResponse) {
            try DownloadStore.validate(fileAt: empty, contentType: "application/pdf")
        }
        try DownloadStore.validate(fileAt: pdfFile, contentType: "application/pdf")
    }

    @Test func rejectedCommitLeavesStateAndStagedFile() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let staged = try stageFile(in: root, bytes: Data("<html><head><title>Sign in</title></head></html>".utf8))
        await #expect(throws: DownloadError.notADocument) {
            try await store.commit(stagedFile: staged, resourceKey: "r1", suggestedName: "a.pdf", contentType: "application/pdf", at: date)
        }
        #expect(await store.asset(for: "r1") == nil)
        #expect(FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func duplicateNamesGetSeparateFiles() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let first = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "Notes.pdf", contentType: nil, at: date)
        let second = try await store.commit(stagedFile: try stageFile(in: root, bytes: Data("%PDF-2".utf8)), resourceKey: "r2", suggestedName: "Notes.pdf", contentType: nil, at: date)
        #expect(first.displayName == second.displayName)
        #expect(first.relativePath != second.relativePath)
        #expect(try Data(contentsOf: await store.fileURL(for: first)) == pdf)
        #expect(await store.allAssets().count == 2)
    }

    @Test func pathTraversalIsSanitized() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let asset = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "../../etc/passwd", contentType: nil, at: date)
        #expect(!asset.displayName.contains("/"))
        #expect(!asset.displayName.hasPrefix("."))
        let url = await store.fileURL(for: asset).standardizedFileURL
        #expect(url.deletingLastPathComponent().lastPathComponent == "Downloads")
        #expect(url.path.hasPrefix(root.standardizedFileURL.path))

        #expect(DownloadStore.sanitizedDisplayName("..") == "Download")
        #expect(DownloadStore.sanitizedDisplayName("a\\b:c\u{0}d") == "a-b-c-d")
        #expect(DownloadStore.safeExtension(name: "run.command", contentType: nil) == nil)
        #expect(DownloadStore.safeExtension(name: "file", contentType: "application/pdf; q=1") == "pdf")
    }

    /// A dot in a title is not a file extension, but an extension this Mac doesn't know may still be one.
    @Test(arguments: [
        ("Lecture 3.2", "application/pdf", "pdf"),
        ("Notes v1.final", "application/pdf", "pdf"),
        ("Lecture 3.2", "text/plain", "txt"),
        ("Slides.PPTX", "application/octet-stream", "pptx"),
        ("Notes.docx", "application/pdf", "docx"),
        ("model.xyzqa", "application/octet-stream", "xyzqa"),
        ("model.xyzqa", "application/zip", "xyzqa"),
        ("model.xyzqa", "text/plain", "xyzqa"),
        ("model.xyzqa", nil, "xyzqa"),
    ] as [(String, String?, String)])
    func aDotInATitleIsNotAnExtension(name: String, contentType: String?, expected: String) {
        #expect(DownloadStore.safeExtension(name: name, contentType: contentType) == expected)
    }

    /// A reading named without an extension, sent as plain bytes, was saved without a type and could not be shown.
    @Test(arguments: [
        ("Tides and harbours", "application/octet-stream", Data("%PDF-1.7 synthetic".utf8), "pdf"),
        ("Harbours, part 3.2", nil, Data("%PDF-1.7 synthetic".utf8), "pdf"),
        ("Tides and harbours", nil, OfficeFileFixture.docx(["Tides"]), "docx"),
        ("Tides and harbours", nil, OfficeFileFixture.pptx([.init("Tides")]), "pptx"),
        ("Harbour", nil, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]), "png"),
        ("Harbour", nil, Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8), "mp4"),
        // A file's own name still counts, and a ZIP file is not taken for a document.
        ("Tides.xlsx", nil, OfficeFileFixture.docx(["Tides"]), "xlsx"),
        ("model.xyzqa", nil, Data("synthetic".utf8), "xyzqa"),
        ("Harbour", nil, OfficeFileFixture.zip([("notes.txt", Data("Tides".utf8))]), ""),
        ("Harbour", nil, OfficeFileFixture.zip([("word/document.xml", Data("x".utf8)), ("word/vbaProject.bin", Data("x".utf8))]), ""),
    ] as [(String, String?, Data, String)])
    func aFileWithoutATypeGetsTheOneItsBytesTell(name: String, contentType: String?, bytes: Data, expected: String) async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let asset = try await store.commit(stagedFile: try stageFile(in: root, bytes: bytes), resourceKey: "r1", suggestedName: name,
                                           contentType: contentType, at: date)
        let url = await store.fileURL(for: asset)
        #expect(url.pathExtension == expected)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func aFileSavedWithoutItsTypeGetsItAtTheNextLaunch() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        for (key, bytes) in [("typed", pdf), ("untyped", Data("synthetic".utf8))] {
            _ = try await store.commit(stagedFile: try stageFile(in: root, bytes: bytes), resourceKey: key, suggestedName: "Tides",
                                       contentType: "application/pdf", at: date)
        }
        // As an earlier version saved them.
        let downloads = try #require(await store.allAssets().first.map { store.fileURLIfPresent(for: $0)?.deletingLastPathComponent() } ?? nil)
        let manifest = downloads.deletingLastPathComponent().appendingPathComponent("download-manifest.json")
        var list = try String(contentsOf: manifest, encoding: .utf8)
        for asset in await store.allAssets() {
            let old = await store.fileURL(for: asset), bare = old.deletingPathExtension()
            try FileManager.default.moveItem(at: old, to: bare)
            list = list.replacing(asset.relativePath, with: bare.lastPathComponent)
        }
        try Data(list.utf8).write(to: manifest)

        // That version is still open: it would write its list back with the old names, so the files keep them.
        let beside = DownloadStore(rootDirectory: root, accountKey: "a", mayRename: { false })
        #expect(await beside.allAssets().count == 2)
        try Data(list.utf8).write(to: manifest)
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a", mayRename: { false }).allAssets().count == 2)

        for _ in 0..<2 {
            let next = DownloadStore(rootDirectory: root, accountKey: "a")
            let typed = try #require(await next.asset(for: "typed")), untyped = try #require(await next.asset(for: "untyped"))
            #expect(typed.relativePath.hasSuffix(".pdf"))
            #expect(try Data(contentsOf: await next.fileURL(for: typed)) == pdf)
            #expect(!untyped.relativePath.contains("."))
            #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).count == 2)
        }
    }

    @Test func manifestEntryWithUnsafePathIsIgnored() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        _ = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        let manifestURL = AccountDirectory.url(root: root, accountKey: "a").appendingPathComponent("download-manifest.json")
        let text = try String(contentsOf: manifestURL, encoding: .utf8)
        let tampered = text.replacingOccurrences(of: #""relativePath":""#, with: #""relativePath":"..\/"#)
        try Data(tampered.utf8).write(to: manifestURL)
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").asset(for: "r1") == nil)
    }

    @Test func replacementDeletesOldRevisionAfterManifest() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let old = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        let new = try await store.commit(stagedFile: try stageFile(in: root, bytes: Data("%PDF-new".utf8)), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        #expect(!FileManager.default.fileExists(atPath: await store.fileURL(for: old).path))
        #expect(await store.asset(for: "r1") == new)
        #expect(await store.allAssets().count == 1)
    }

    @Test func interruptedReplacementKeepsOldFile() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let old = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)

        // The account directory holds the manifest; making it read-only fails the manifest write
        // while the Downloads directory itself stays writable.
        let accountDirectory = AccountDirectory.url(root: root, accountKey: "a")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accountDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accountDirectory.path) }

        let staged = try stageFile(in: root, bytes: Data("%PDF-new".utf8))
        await #expect(throws: DownloadError.writeFailed) {
            try await store.commit(stagedFile: staged, resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        }
        #expect(await store.asset(for: "r1") == old)
        #expect(try Data(contentsOf: await store.fileURL(for: old)) == pdf)
        let downloads = accountDirectory.appendingPathComponent("Downloads")
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path) == [old.relativePath])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accountDirectory.path)
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").asset(for: "r1") == old)
    }

    @Test func concurrentCommitsLoseNoEntries() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let staged = try (0..<40).map { _ in try stageFile(in: root, bytes: pdf) }
        let date = self.date
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, url) in staged.enumerated() {
                group.addTask {
                    _ = try await store.commit(stagedFile: url, resourceKey: "r\(index)", suggestedName: "f\(index).pdf", contentType: nil, at: date)
                }
            }
            try await group.waitForAll()
        }
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").allAssets().count == 40)
    }

    @Test func missingFileMeansNoAsset() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let asset = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        try FileManager.default.removeItem(at: await store.fileURL(for: asset))
        #expect(await store.asset(for: "r1") == nil)
        #expect(await store.allAssets().isEmpty)
    }

    @Test func unreadableManifestIsPreservedAside() async throws {
        let root = try makeTemporaryRoot()
        let accountDirectory = AccountDirectory.url(root: root, accountKey: "a")
        try FileManager.default.createDirectory(at: accountDirectory, withIntermediateDirectories: true)
        let garbage = Data("{broken".utf8)
        try garbage.write(to: accountDirectory.appendingPathComponent("download-manifest.json"))

        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        #expect(await store.allAssets().isEmpty)
        _ = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)

        let names = try FileManager.default.contentsOfDirectory(atPath: accountDirectory.path)
        let aside = try #require(names.first { $0.hasPrefix("download-manifest.unreadable-") })
        #expect(try Data(contentsOf: accountDirectory.appendingPathComponent(aside)) == garbage)
    }

    /// The list is intact, only refused for a while, as when macOS withholds a file. It stays where it is, nothing is
    /// written over it, and the same store reads it once it can.
    @Test func aManifestThatCannotBeReadIsLeftAloneAndReadLater() async throws {
        let root = try makeTemporaryRoot()
        let asset = try await DownloadStore(rootDirectory: root, accountKey: "a").commit(
            stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        let accountDirectory = AccountDirectory.url(root: root, accountKey: "a")
        let manifest = accountDirectory.appendingPathComponent("download-manifest.json")
        let list = try Data(contentsOf: manifest)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: manifest.path)

        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        #expect(await store.allAssets().isEmpty)
        #expect(await store.listWasUnreadable)
        let staged = try stageFile(in: root, bytes: pdf)
        await #expect(throws: DownloadError.writeFailed) {
            try await store.commit(stagedFile: staged, resourceKey: "r2", suggestedName: "b.pdf", contentType: nil, at: date)
        }
        #expect(FileManager.default.fileExists(atPath: staged.path))
        // Not "already gone": the file may well be in the list.
        await #expect(throws: DownloadError.writeFailed) { try await store.remove(resourceKey: "r1") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: accountDirectory.path).filter { $0.hasPrefix("download-manifest") }
            == ["download-manifest.json"])

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
        #expect(try Data(contentsOf: manifest) == list)
        #expect(await store.asset(for: "r1") == asset)
        #expect(await !store.listWasUnreadable)
        _ = try await store.commit(stagedFile: staged, resourceKey: "r2", suggestedName: "b.pdf", contentType: nil, at: date)
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").allAssets().count == 2)
    }

    @Test func removeDeletesFileAndEntry() async throws {
        let root = try makeTemporaryRoot()
        let store = DownloadStore(rootDirectory: root, accountKey: "a")
        let asset = try await store.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        try await store.remove(resourceKey: "r1")
        #expect(await store.asset(for: "r1") == nil)
        #expect(!FileManager.default.fileExists(atPath: await store.fileURL(for: asset).path))
        #expect(await DownloadStore(rootDirectory: root, accountKey: "a").allAssets().isEmpty)
    }

    @Test func accountsAreIsolated() async throws {
        let root = try makeTemporaryRoot()
        let first = DownloadStore(rootDirectory: root, accountKey: "first")
        _ = try await first.commit(stagedFile: try stageFile(in: root, bytes: pdf), resourceKey: "r1", suggestedName: "a.pdf", contentType: nil, at: date)
        #expect(await DownloadStore(rootDirectory: root, accountKey: "second").asset(for: "r1") == nil)
    }
}
