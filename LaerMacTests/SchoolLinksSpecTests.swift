import Foundation
import LaerCore
import Testing
@testable import Laer

@MainActor
struct SchoolLinksSpecTests {
    @Test func validatesSchoolLinkAndExamAddresses() throws {
        let id = UUID()
        let link = try #require(SchoolLinkEdits.link(
            id: id, title: "  Field atlas ", address: " example.itslearning.com/atlas ", symbol: Symbol.course
        ))
        #expect(link.id == id)
        #expect(link.title == "Field atlas")
        #expect(link.url?.absoluteString == "https://example.itslearning.com/atlas")
        #expect(link.symbol == Symbol.course)
        #expect(SchoolLinkEdits.link(id: id, title: " ", address: "example.itslearning.com", symbol: nil) == nil)
        #expect(SchoolLinkEdits.validatedAddress(" ftp://example.itslearning.com/file.pdf") == nil)
        #expect(SchoolLinkEdits.validatedAddress("https://name@example.itslearning.com/file.pdf") == nil)
        #expect(SchoolLinkEdits.validatedAddress("https://") == nil)
        #expect(SchoolLinkEdits.validatedAddress(" example.itslearning.com/exam.pdf ") == "example.itslearning.com/exam.pdf")
        #expect(SchoolLinkEdits.validatedAddress(" \n ") == "")
    }

    @Test func removeUndoAndReorderKeepTheSameLocalLinks() async throws {
        let transport = specTransport { _ in nil }
        try await withTestModel(transport: transport) { model in
            let portal = StudyLink(title: "Portal", address: "https://example.itslearning.com/portal")
            let library = StudyLink(title: "Library", address: "https://example.itslearning.com/library", symbol: Symbol.course)
            let atlas = StudyLink(title: "Atlas", address: "https://example.itslearning.com/atlas")
            let school = try #require(model.account?.school)
            school.links = [portal, library, atlas]
            var edits = SchoolLinkEdits()

            SchoolLinkEdits.move(atlas.id, to: library.id, in: &school.links)
            #expect(school.links == [portal, atlas, library])
            SchoolLinkEdits.move(atlas.id, to: library.id, in: &school.links)
            #expect(school.links == [portal, library, atlas])
            edits.remove(library.id, from: &school.links)
            #expect(school.links == [portal, atlas])
            #expect(edits.removed?.link == library)
            SchoolLinkEdits.move(atlas.id, to: portal.id, in: &school.links)
            edits.undoRemoval(in: &school.links)
            #expect(school.links == [atlas, library, portal])
            #expect(edits.removed == nil)
            edits.undoRemoval(in: &school.links)
            #expect(school.links == [atlas, library, portal])
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func aDamagedLinksFileIsKeptBesideTheNewOne() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let damaged = Data("{\"links\":[{\"title\":\"Portal\"".utf8)
        try damaged.write(to: folder.appending(path: SchoolLinks.fileName))
        let added = StudyLink(title: "Library", address: "https://example.itslearning.com/library")
        SchoolLinks(folder: folder).links.append(added)
        #expect(SchoolLinks(folder: folder).links == [added])
        #expect(try Data(contentsOf: folder.appending(path: "school-links.unreadable.json")) == damaged)
    }

    /// The links are whole and only refused for a while, or damaged for a second time: neither they nor the copy set aside
    /// earlier are lost.
    @Test(arguments: [true, false]) func noLinksFileIsLostToALaterOne(isRefused: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: SchoolLinks.fileName)
        let earlier = Data("{\"links\":[{\"title\":\"Atlas\"".utf8)
        try earlier.write(to: folder.appending(path: "school-links.unreadable.json"))
        let kept = StudyLink(title: "Portal", address: "https://example.itslearning.com/portal")
        if isRefused {
            SchoolLinks(folder: folder).links = [kept]
        } else {
            try Data("{\"links\":[{\"title\":\"Portal\"".utf8).write(to: file)
        }
        let saved = try Data(contentsOf: file)
        if isRefused { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path) }

        SchoolLinks(folder: folder).links.append(StudyLink(title: "Library", address: "https://example.itslearning.com/library"))

        if isRefused {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(SchoolLinks(folder: folder).links == [kept])
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) }
        #expect(files.contains(saved) && files.contains(earlier))
    }

    /// Up to 0.1.14 the Mac had one set of links and one exam plan. They follow the account that had them.
    @Test(arguments: [true, false]) func linksFromEarlierVersionsGoToTheAccountThatHadThem(wasSignedIn: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerSchoolLinks-\(UUID().uuidString)")
        let (defaults, suite) = try makeTestDefaults("LaerSchoolLinks")
        defer {
            discardTestDefaults(defaults, suite: suite)
            try? FileManager.default.removeItem(at: root)
        }
        // The last one used is the one signed in, or the one that signed out last.
        let earlier = AccountDirectory.url(root: root, accountKey: "1-1"), had = AccountDirectory.url(root: root, accountKey: "1-2")
        for (folder, age) in [(earlier, 7200.0), (had, 3600)] {
            let file = folder.appending(path: "study.json")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        }
        let link = StudyLink(title: "Portal", address: "https://example.itslearning.com/portal")
        defaults.set(try JSONEncoder().encode([link]), forKey: "studyLinks")
        defaults.set("https://example.itslearning.com/exams.pdf", forKey: "examPlanAddress")
        try Data("%PDF-fixture".utf8).write(to: root.appending(path: "ExamPlan.pdf"))

        if !wasSignedIn {
            // Others who sign in first do not get them, and do not make them theirs by using Laer since.
            let new = AccountDirectory.url(root: root, accountKey: "1-3")
            for folder in [new, earlier, new] {
                SchoolLinks.adopt(for: folder, wasSignedIn: false, root: root, in: defaults)
                #expect(SchoolLinks(folder: folder).links.isEmpty)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: folder.appending(path: "study.json"))
            }
        }
        SchoolLinks.adopt(for: had, wasSignedIn: wasSignedIn, root: root, in: defaults)
        let school = SchoolLinks(folder: had)
        #expect(school.links == [link])
        #expect(school.examPlanAddress == "https://example.itslearning.com/exams.pdf")
        #expect(FileManager.default.fileExists(atPath: school.examPlanFile.path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "ExamPlan.pdf").path))
        for key in ["studyLinks", "examPlanAddress", "studyLinksOwner"] { #expect(defaults.object(forKey: key) == nil) }

        // Once brought over, a later launch leaves what the account has made of them alone.
        school.links = []
        SchoolLinks.adopt(for: had, wasSignedIn: true, root: root, in: defaults)
        #expect(SchoolLinks(folder: had).links.isEmpty)
    }

    /// The first try could not write to the account's folder, and the person kept a link of their own before the next.
    @Test(arguments: [nil, "https://example.itslearning.com/own.pdf"])
    func linksKeptSinceAFailedMoveAreJoinedByTheOldOnes(ownAddress: String?) throws {
        try withOldLinks { root, folder, defaults, old in
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: folder)
            SchoolLinks.adopt(for: folder, wasSignedIn: true, root: root, in: defaults)
            try #require(defaults.data(forKey: "studyLinks") != nil)
            try FileManager.default.removeItem(at: folder)

            let own = StudyLink(title: "Atlas", address: "https://example.itslearning.com/atlas")
            // The person typed one of the old links in again.
            let again = StudyLink(title: "Library", address: old[1].address)
            let kept = SchoolLinks(folder: folder)
            kept.links = [own, again]
            kept.examPlanAddress = ownAddress

            SchoolLinks.adopt(for: folder, wasSignedIn: true, root: root, in: defaults)
            let school = SchoolLinks(folder: folder)
            #expect(school.links == [own, again, old[0]])
            #expect(school.examPlanAddress == ownAddress ?? "https://example.itslearning.com/exams.pdf")
            for key in ["studyLinks", "examPlanAddress", "studyLinksOwner"] { #expect(defaults.object(forKey: key) == nil) }
        }
    }

    /// The links are over, and only the exam plan waits for another try.
    @Test func anExamPlanThatCannotBeMovedDoesNotBringBackRemovedLinks() throws {
        try withOldLinks { root, folder, defaults, old in
            try Data("%PDF-fixture".utf8).write(to: root.appending(path: "ExamPlan.pdf"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
            SchoolLinks.adopt(for: folder, wasSignedIn: true, root: root, in: defaults)
            let school = SchoolLinks(folder: folder)
            try #require(school.links == old && !FileManager.default.fileExists(atPath: school.examPlanFile.path))
            school.links = [old[0]]

            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            SchoolLinks.adopt(for: folder, wasSignedIn: true, root: root, in: defaults)
            #expect(SchoolLinks(folder: folder).links == [old[0]])
            #expect(FileManager.default.fileExists(atPath: school.examPlanFile.path))
            #expect(defaults.object(forKey: "studyLinksOwner") == nil)
        }
    }

    private func withOldLinks(_ body: (URL, URL, UserDefaults, [StudyLink]) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerSchoolLinks-\(UUID().uuidString)")
        let (defaults, suite) = try makeTestDefaults("LaerSchoolLinks")
        defer {
            discardTestDefaults(defaults, suite: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = ["portal", "library"].map { StudyLink(title: $0.capitalized, address: "https://example.itslearning.com/\($0)") }
        defaults.set(try JSONEncoder().encode(old), forKey: "studyLinks")
        defaults.set("https://example.itslearning.com/exams.pdf", forKey: "examPlanAddress")
        try body(root, AccountDirectory.url(root: root, accountKey: "1-1"), defaults, old)
    }
}
