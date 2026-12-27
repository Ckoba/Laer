import AppKit
import Foundation
@testable import Laer
import LaerCore
import LaerFixtures
import Testing

/// A copy filled from a folder hands over the folder's real files, under the names itslearning gives them.
@MainActor struct SemesterCopyTests {
    private func files() throws -> (files: [Int: SemesterFixtures.File], folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LaerSemesterCopyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("slides".utf8).write(to: folder.appending(path: "a.pptx"))
        try Data("%PDF".utf8).write(to: folder.appending(path: "b.pdf"))
        try Data(#"""
        {"courses": [{"id": 71, "title": "Harbour Studies", "resources": [
          {"id": 1, "name": "Slides 3.1_final(2).pptx", "path": "a.pptx"}, {"id": 2, "name": "Mud_2023", "path": "b.pdf"},
          {"id": 3, "name": "Rowing.pdf"}, {"id": 4, "name": "Clip.mp4"}]}]}
        """#.utf8).write(to: folder.appending(path: SemesterFolder.fileName))
        return (try SemesterFixtures(folder: folder).files, folder)
    }

    @Test func realFilesComeWithTheirNamesAndTypes() throws {
        let (files, folder) = try files()
        defer { try? FileManager.default.removeItem(at: folder) }
        let slides = try FixtureFiles.stage(#require(files[1]))
        defer { try? FileManager.default.removeItem(at: slides.file) }
        #expect(try Data(contentsOf: slides.file) == Data("slides".utf8))
        #expect(slides.suggestedName == "Slides 3.1_final(2).pptx")
        #expect(slides.contentType == "application/vnd.openxmlformats-officedocument.presentationml.presentation")
        let untyped = try FixtureFiles.stage(#require(files[2]))
        defer { try? FileManager.default.removeItem(at: untyped.file) }
        #expect(untyped.suggestedName == "Mud_2023.pdf")
        #expect(untyped.contentType == "application/pdf")
    }

    @Test func aPDFTheFolderLacksIsDrawnAndAnythingElseStaysOnTheWebsite() throws {
        let (files, folder) = try files()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drawn = try FixtureFiles.stage(#require(files[3]))
        defer { try? FileManager.default.removeItem(at: drawn.file) }
        #expect(try Data(contentsOf: drawn.file).starts(with: Data("%PDF".utf8)))
        #expect(throws: FileAcquirerError.self) { try FixtureFiles.stage(#require(files[4])) }
    }

    @Test func aStudentsCopyShowsNoInventedAccountInAnyAnswer() throws {
        let student = SemesterCopy.Student(name: "Rowan Harbour", institution: "Harbour College", host: "harbour.example")
        let answer = student.dress(.json(#"{"FullName":"Alex Example","Url":"https:\/\/example.itslearning.com\/x","Mail":"teacher@example.com"}"#))
        #expect(String(decoding: answer.body, as: UTF8.self)
            == #"{"FullName":"Rowan Harbour","Url":"https:\/\/harbour.example\/x","Mail":"teacher@harbour.example"}"#)
        #expect(student.site?.baseURL.host() == "harbour.example")
        #expect(student.site?.title == "Harbour College")
    }

    /// The website of a filled copy does not exist, and its real courses link to the real one, where the browser may be
    /// signed in. Neither may open, whoever asks; the methods it replaces are given back afterwards.
    @Test func aLinkToTheWebsiteSaysItIsDownInsteadOfOpening() async throws {
        let open = #selector(NSWorkspace.open(_:) as (NSWorkspace) -> (URL) -> Bool)
        let system = class_getMethodImplementation(NSWorkspace.self, open)
        let tell = WebsiteDown.tell
        await confirmation { told in
            await withCheckedContinuation { done in
                WebsiteDown.tell = { told(); done.resume() }
                WebsiteDown.begin(host: "harbour.example")
                #expect(NSWorkspace.shared.open(URL(string: "https://harbour.example/main.aspx")!))
            }
        }
        #expect(WebsiteDown.covers(SiteDirectory.lookupHost.appending(path: "main.aspx")))
        #expect(WebsiteDown.covers(URL(string: "https://\(ItslearningHosts.resource)./file?id=1")!))
        #expect(WebsiteDown.covers(URL(string: "http://ITSLEARNING.com:8080")!))
        for other in ["https://boats.example/a", "https://notitslearning.com", "https://itslearning.com.boats.example", "mailto:a@itslearning.com"] {
            #expect(!WebsiteDown.covers(URL(string: other)!), "\(other)")
        }
        WebsiteDown.end()
        WebsiteDown.tell = tell
        #expect(class_getMethodImplementation(NSWorkspace.self, open) == system)
        #expect(!WebsiteDown.covers(URL(string: "https://harbour.example")!))
    }
}

/// A live copy is told to try everything, so nothing in it may reach a real account.
@MainActor struct LiveCopyTests {
    private let real = Site(shortName: "harbour", title: "Harbour College", baseURL: URL(string: "https://harbour.example")!, customerId: 987_654_321)

    @Test func itIsAFixtureCopyWhateverTheSettingsSay() throws {
        let name = "LaerLiveCopyTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        LiveCopy.$inTest.withValue(true) {
            #expect(FixtureSession.isRequested(in: defaults))
            defaults.set(false, forKey: "LaerFixtureMode")
            #expect(FixtureSession.isRequested(in: defaults))
        }
        #expect(!FixtureSession.isRequested(in: defaults))
    }

    @Test func itsKeychainItemsAreItsOwn() {
        let app = [TokenVault.service, SessionVault.service]
        #expect(app == ["app.laer.Laer.oauth", "app.laer.Laer.session"])
        LiveCopy.$inTest.withValue(true) {
            #expect(!app.contains(TokenVault.service))
            #expect(!app.contains(SessionVault.service))
        }
    }

    @Test func anotherInstitutionNeverOpens() async {
        let saved = UserDefaults.standard.data(forKey: AppModel.siteKey)
        defer { UserDefaults.standard.set(saved, forKey: AppModel.siteKey) }
        await LiveCopy.$inTest.withValue(true) {
            let model = await AppModel.forTesting()
            await model.changeInstitution()
            #expect(model.authState == .choosingSite)
            await model.chooseSite(real)
            #expect(model.webSession == nil)
            #expect(model.authState == .signingIn)
            #expect(model.signInStatus == "Couldn’t open sign-in. Try again.")

            model.beginSignIn()
            #expect(!model.isSigningIn && !model.isWaitingForBrowser)
            #expect(model.webSession == nil)
            #expect(model.signInStatus == "Couldn’t open sign-in. Try again.")
        }
    }

    @Test func theSiteLookupAsksNobody() async {
        await LiveCopy.$inTest.withValue(true) {
            let model = await AppModel.forTesting()
            await model.changeInstitution()
            await model.loadSiteList()
            #expect(model.siteDirectoryState == .unavailable)
            #expect(model.siteList.isEmpty)
            await model.chooseSite(shortName: "harbour")
            #expect(model.siteError == "The site lookup failed. Check your connection and try again.")
            #expect(model.authState == .choosingSite)
        }
    }

    /// Changing institution or signing out, even with the local data, lasts until the copy is quit.
    @Test func openedAgainItHasItsAccountBack() async {
        await LiveCopy.$inTest.withValue(true) {
            let model = await AppModel.forTesting()
            await model.changeInstitution()
            await model.signOut(removeLocalData: true)
            let reopened = await AppModel.forTesting()
            #expect(reopened.hasVerifiedIdentity)
            #expect(reopened.site?.baseURL == FixtureTransport.site.baseURL)
        }
    }
}
