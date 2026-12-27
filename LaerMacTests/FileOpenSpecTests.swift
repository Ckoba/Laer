import AppKit
import Foundation
import LaerCore
import Quartz
import SwiftUI
import Testing
@testable import Laer

@Suite(.serialized)
@MainActor
struct FileOpenSpecTests {
    @Test func plainFileSavesTheBytesAndOpensTheViewer() async throws {
        let bytes = Data("Synthetic reading".utf8)
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(bytes, named: resource.title, type: "text/plain", in: staging)
        }) { model, staging in
            let resource = file("Reading.txt")
            guard case let .opened(url) = await model.open(resource) else {
                Issue.record("Expected a saved file in the viewer")
                return
            }
            let savedBytes = try Data(contentsOf: url)
            #expect(savedBytes == bytes)
            #expect(model.viewerItem?.fileURL == url)
            #expect(model.savedAssets[resource.id]?.byteCount == Int64(bytes.count))
            #expect(model.downloadStates[resource.id] == .idle)
            let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: staging.path)
            #expect(stagedFiles.isEmpty)
        }
    }

    @Test func webKitFallbackSuppliesTheBytesAfterANativeMiss() async throws {
        var attempts: [String] = []
        try await withFileOpen(fetch: { resource, _, staging in
            let staged = try await FileAcquirer.acquireInExistingSession {
                attempts.append("native")
                return nil
            } webKit: {
                attempts.append("WebKit")
                return try stage(Data("WebKit reading".utf8), named: resource.title, type: "text/plain", in: staging)
            }
            return try #require(staged)
        }) { model, _ in
            let resource = file("Reading.txt")
            guard case let .opened(url) = await model.open(resource) else {
                Issue.record("Expected the file from the WebKit fallback")
                return
            }
            #expect(attempts == ["native", "WebKit"])
            let savedBytes = try Data(contentsOf: url)
            #expect(savedBytes == Data("WebKit reading".utf8))
        }
    }

    @Test(arguments: ["text/html", "application/pdf"])
    func loginPageReturnedWithSuccessIsNeverSaved(contentType: String) async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(Data("<!doctype html><html><title>Sign in</title></html>".utf8),
                      named: resource.title, type: contentType, in: staging)
        }) { model, staging in
            let resource = file("Reading.pdf")
            #expect(await model.open(resource) == .websiteOnly)
            #expect(model.downloadStates[resource.id] == .websiteOnly)
            try await expectNothingSaved(resource, model: model, staging: staging)
        }
    }

    @Test func webLinkRoutesToTheWebsiteOrPageReaderWithoutFetching() async throws {
        try await withFileOpen(fetch: { _, _, _ in
            Issue.record("A web link should not fetch file bytes")
            throw FileAcquirerError.websiteOnly
        }) { model, _ in
            let url = try #require(URL(string: "https://example.itslearning.com/resource"))
            let resource = Resource(elementId: 901, elementType: "WebLink", title: "Course link", url: url.absoluteString)
            #expect(model.navigation.materialDestination(for: resource, courseId: nil) == .website(url))
            let hit = SearchHit(id: resource.id, kind: .material, title: resource.title, resource: resource)
            #expect(CommandPalette.isLink(hit))
            let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"""
                {"id":901,"title":"Course link","type":"WebLink","url":"/resource"}
                """#.utf8))
            await model.navigation.openPlanElement(element, courseId: 11)?.value
            #expect(model.navigation.folder(for: 11).reading?.id == resource.id)
        }
    }

    @Test func unsupportedFileReportsWebsiteFallbackAndClosesItsPendingTab() async throws {
        try await withFileOpen(fetch: { _, _, _ in throw FileAcquirerError.websiteOnly }) { model, staging in
            let resource = file("Unsupported resource")
            #expect(await model.open(resource) == .websiteOnly)
            #expect(model.downloadStates[resource.id] == .websiteOnly)
            try await expectNothingSaved(resource, model: model, staging: staging)

            let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"""
                {"id":903,"title":"Unsupported material","isResource":true,"url":"/resource"}
                """#.utf8))
            let click = try #require(model.navigation.openPlanElement(element, courseId: 11))
            await click.value
            #expect(model.navigation.folder(for: 11).reading?.elementId == element.id)
        }
    }

    @Test func redesignedUnsupportedFileKeepsItsTabAndDoesNotFetchAgain() async throws {
        var requests = 0
        try await withFileOpen(fetch: { _, _, _ in
            requests += 1
            throw FileAcquirerError.websiteOnly
        }) { model, _ in
            let resource = Resource(elementId: 903, elementType: "LearningToolElement", title: "Field guide.pdf",
                                    courseId: 11, url: "/resource", learningObjectId: 20)
            let website = try #require(URL(string: "https://example.itslearning.com/resource"))
            #expect(await model.open(resource, interface: .redesigned) == .openedWebsite)
            #expect(model.viewerItem?.websiteURL == website)
            #expect(model.viewerItem?.fileURL == nil)
            #expect(model.savedAssets[resource.id] == nil)
            #expect(model.downloadStates[resource.id] == .websiteOnly)

            model.closeViewer()
            #expect(await model.open(resource, interface: .redesigned) == .openedWebsite)
            #expect(model.viewerTabs.map(\.id) == [resource.id])
            #expect(requests == 1)
        }
    }

    @Test(arguments: [false, true])
    func websiteFallbackDoesNotSelectABackgroundTabOrReopenAClosedOne(closesTab: Bool) async throws {
        let response = AsyncStream<Void>.makeStream()
        try await withFileOpen(fetch: { _, _, _ in
            for await _ in response.stream {}
            throw FileAcquirerError.websiteOnly
        }) { model, _ in
            let resource = Resource(elementId: 903, elementType: "LearningToolElement", title: "Field guide.pdf",
                                    courseId: 11, url: "/resource", learningObjectId: 20)
            let open = Task { await model.open(resource, interface: .redesigned) }
            defer { response.continuation.finish() }
            try await waitUntil { model.downloadStates[resource.id] == .downloading }
            let pending = try #require(model.viewerItem)
            #expect(pending.websiteURL == nil)
            model.openNewTab()
            let selectedID = model.viewerItem?.id
            if closesTab { model.closeTab(pending) }

            response.continuation.finish()
            let result = await open.value

            #expect(result == (closesTab ? .unavailable : .openedWebsite))
            #expect(model.viewerItem?.id == selectedID)
            let updated = model.viewerTabs.first { $0.id == resource.id }
            if closesTab {
                #expect(updated == nil)
            } else {
                #expect(updated?.websiteURL?.path == "/resource")
                #expect(updated?.openingID == nil)
            }
        }
    }

    @Test func commandKWebsiteFallbackRunsWhenAHiddenViewerTabExists() async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            if resource.elementId == 903 { throw FileAcquirerError.websiteOnly }
            return try stage(Data("Saved reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let saved = file("Saved.txt")
            guard case .opened = await model.open(saved) else {
                Issue.record("Expected the saved file to open")
                return
            }
            model.navigation.viewerDidChange()
            model.navigation.goBack()
            try #require(model.viewerItem == nil)
            try #require(model.viewerTabs.map(\.id) == [saved.id])

            let websiteOnly = Resource(
                elementId: 903, elementType: "LearningToolElement", title: "Website-only item",
                courseId: 11, url: "/resource", learningObjectId: 20
            )
            let hit = SearchHit(resource: websiteOnly, courseId: 11, context: nil)
            let state = SearchReturnState(
                text: "Website", scope: .everywhere, kind: nil, fileType: nil, selectedID: hit.id,
                visibleCount: SearchSession.pageSize, localHits: [hit], onlineHits: [],
                onlineSummary: nil, expandedDocuments: []
            )
            let task = try #require(model.navigation.openSearchResult(hit, from: state))
            await task.value

            #expect(model.viewerItem == nil)
            #expect(model.viewerTabs.map(\.id) == [saved.id])
            #expect(model.navigation.folder(for: 11).reading?.elementId == websiteOnly.elementId)
        }
    }

    @Test func officeFileOpensTheSavedOriginalForPDFConversion() async throws {
        try await withFileOpen(fetch: { resource, preview, staging in
            #expect(preview == nil)
            return try stage(Data("Synthetic Office file".utf8), named: resource.title,
                             type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", in: staging)
        }) { model, _ in
            let resource = file("Reading.docx")
            guard case let .opened(url) = await model.open(resource) else {
                Issue.record("Expected the saved Office file")
                return
            }
            let item = try #require(model.viewerItem)
            #expect(item.fileURL == url)
            let savedBytes = try Data(contentsOf: url)
            #expect(savedBytes == Data("Synthetic Office file".utf8))
            #expect(item.supportsPDFConversion)
        }
    }

    @Test func failedDownloadCleansUpStagedBytesAndDoesNotReportASavedFile() async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(Data(), named: resource.title, type: "application/pdf", in: staging)
        }) { model, staging in
            let resource = file("Reading.pdf")
            #expect(await model.open(resource) == .unavailable)
            #expect(model.downloadStates[resource.id] == .failed("The download failed."))
            try await expectNothingSaved(resource, model: model, staging: staging)
        }
    }

    @Test(arguments: [false, true])
    func simultaneousOpensShareTheFile(cancelFirst: Bool) async throws {
        let release = AsyncStream<Void>.makeStream()
        var fetchCount = 0
        try await withFileOpen(fetch: { resource, _, staging in
            fetchCount += 1
            for await _ in release.stream {}
            try Task.checkCancellation()
            return try stage(Data("Shared reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            let first = Task { await model.open(resource) }
            defer { release.continuation.finish() }
            try await waitUntil { model.downloadStates[resource.id] == .downloading }
            model.viewerItem = ViewerItem(id: "other", title: "Other", fileURL: nil)
            let second = Task { await model.open(resource) }
            try await waitUntil { model.viewerItem?.id == resource.id }
            if cancelFirst { first.cancel() }
            release.continuation.finish()
            let firstOutcome = await first.value
            let secondOutcome = await second.value
            let saved = try #require(await model.savedFileURL(for: resource))
            #expect(firstOutcome == (cancelFirst ? .unavailable : .opened(saved)))
            #expect(secondOutcome == .opened(saved))
            #expect(model.viewerItem?.fileURL == saved)
            #expect(fetchCount == 1)
        }
    }

    @Test(arguments: [false, true])
    func cancellingAnOpenClosesThePendingTabIfNoOtherOpenerRemains(shared: Bool) async throws {
        let release = AsyncStream<Void>.makeStream()
        try await withFileOpen(fetch: { resource, _, staging in
            for await _ in release.stream {}
            try Task.checkCancellation()
            return try stage(Data("Reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"""
                {"id":900,"title":"Reading.txt","isResource":true,"url":"/resource"}
                """#.utf8))
            let first = try #require(model.navigation.openPlanElement(element, courseId: 11))
            defer { release.continuation.finish() }
            try await waitUntil { model.downloadStates[resource.id] == .downloading }
            let second: Task<Void, Never>?
            if shared {
                model.openNewTab()
                let opened = try #require(model.navigation.openPlanElement(element, courseId: 11))
                second = opened
                try await waitUntil { model.viewerItem?.id == resource.id }
            } else {
                second = nil
            }
            first.cancel()
            await first.value
            if let second {
                #expect(model.viewerItem?.id == resource.id)
                #expect(model.viewerItem?.fileURL == nil)
                release.continuation.finish()
                await second.value
                #expect(model.viewerItem?.fileURL != nil)
            } else {
                #expect(model.viewerItem == nil)
                #expect(model.viewerTabs.isEmpty)
            }
        }
    }

    @Test func finishedDownloadFillsItsTabWithoutStealingTheSelection() async throws {
        let release = AsyncStream<Void>.makeStream()
        try await withFileOpen(fetch: { resource, _, staging in
            if resource.title == "Slow.txt" { for await _ in release.stream {} }
            return try stage(Data("Reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let slow = file("Slow.txt")
            let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"""
                {"id":900,"title":"Slow.txt","isResource":true,"url":"/resource"}
                """#.utf8))
            let opening = try #require(model.navigation.openPlanElement(element, courseId: 11))
            defer { release.continuation.finish() }
            try await waitUntil { model.downloadStates[slow.id] == .downloading }
            let other = Resource(elementId: 901, elementType: "LearningToolElement", title: "Other.txt", learningObjectId: 20)
            guard case .opened = await model.open(other) else {
                Issue.record("Expected the second file to open")
                return
            }
            #expect(model.viewerItem?.id == other.id)
            release.continuation.finish()
            await opening.value
            let tab = try #require(model.viewerTabs.first { $0.id == slow.id })
            #expect(tab.fileURL != nil)
            #expect(model.viewerItem?.id == other.id, "The finished download took the reader's selection")
        }
    }

    /// The tab was closed while its file was still downloading, and Back is pressed later.
    @Test(arguments: [false, true])
    func backNeverShowsADownloadThatIsNotRunning(stillRunning: Bool) async throws {
        let release = AsyncStream<Void>.makeStream()
        try await withFileOpen(fetch: { _, _, _ in
            for await _ in release.stream {}
            throw APIError.offline
        }) { model, _ in
            let navigation = model.navigation
            navigation.show(.course(11))
            let resource = file("Reading.txt")
            let opening = Task { await model.open(resource) }
            defer { release.continuation.finish() }
            try await waitUntil { model.downloadStates[resource.id] == .downloading }
            navigation.viewerDidChange()
            let tab = try #require(model.viewerItem)
            model.closeTab(tab)
            navigation.viewerDidChange()
            if !stillRunning {
                release.continuation.finish()
                _ = await opening.value
            }
            navigation.goBack()
            #expect((model.viewerItem?.id == resource.id) == stillRunning)
            #expect(model.viewerTabs.contains { $0.id == resource.id } == stillRunning)
            release.continuation.finish()
            _ = await opening.value
            #expect(model.viewerItem == nil)
        }
    }

    @Test func alreadySavedFileReopensWithoutFetching() async throws {
        var fetchCount = 0
        try await withFileOpen(fetch: { resource, _, staging in
            fetchCount += 1
            return try stage(Data("Already saved".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            await model.download(resource)
            let saved = try #require(await model.savedFileURL(for: resource))
            #expect(await model.open(resource) == .opened(saved))
            #expect(model.viewerItem?.fileURL == saved)
            let savedBytes = try Data(contentsOf: saved)
            #expect(savedBytes == Data("Already saved".utf8))
            #expect(fetchCount == 1)
        }
    }

    @Test func aFileOpensWhereReadingStoppedAndAnOpenTabStaysPut() async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(readerFindFixture(pages: 5), named: resource.title, type: "application/pdf", in: staging)
        }) { model, _ in
            let reading = file("Reading.pdf"), other = file("Other.pdf", id: 902)
            await model.open(reading)
            #expect(model.viewerItem?.startPage == nil)
            model.noteReaderPage(reading.id, page: 3, of: 5)
            let shown = model.viewerItem
            await model.open(other)
            await model.open(reading)
            #expect(model.viewerItem?.startPage == shown?.startPage, "The open tab is shown again, not moved")

            model.closeViewer()
            await model.open(reading)
            #expect(model.viewerItem?.startPage == 3)
        }
    }

    @Test func closedTabsComeBackInTheirPlaceAndTogether() async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(Data(resource.title.utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let files = [file("One.txt", id: 901), file("Two.txt", id: 902), file("Three.txt", id: 903)]
            for item in files { await model.open(item) }
            #expect(!model.canReopenClosedTab)

            model.closeTab(model.viewerTabs[1])
            model.reopenClosedTab()
            #expect(model.viewerTabs.map(\.id) == files.map(\.id))
            #expect(model.viewerItem?.id == files[1].id)

            model.closeViewer()
            model.reopenClosedTab()
            #expect(model.viewerTabs.map(\.id) == files.map(\.id))
            #expect(model.viewerItem?.id == files[1].id)
            #expect(!model.canReopenClosedTab)

            // Removing the saved copy closes the tab for good.
            await model.removeSavedFile(files[0])
            model.reopenClosedTab()
            #expect(model.viewerTabs.map(\.id) == [files[1].id, files[2].id])
        }
    }

    // MARK: Tabs after quitting

    private func signedInPerson(_ model: AppModel) throws -> Person {
        guard case .ready(let person) = model.authState else { throw APIError.signedOut }
        return person
    }

    /// Laer as it starts next time on this Mac, with the tabs left behind by `model`.
    private func withRelaunch(of model: AppModel, settlesAfter: Duration = .seconds(60),
                                _ body: (AppModel, NSMutableArray) async throws -> Void) async throws {
        let person = try signedInPerson(model)
        let asked = NSMutableArray()
        let next = AppModel(
            site: FixtureTransport.site, transport: FixtureTransport(searchDelay: .milliseconds(1)),
            storageRoot: model.localDataRoot, hostedNetwork: FixtureNetwork.session,
            courseFileFetch: { resource, _ in
                asked.add(resource.id)
                throw APIError.signedOut
            }, restoreInjectedSession: {}, retryDelay: .milliseconds(1)
        )
        next.shortcuts = ShortcutStore(defaults: nil)
        next.openTabsSettleDelay = settlesAfter
        await next.startIsolatedSession(person: person)
        do { try await body(next, asked) } catch {
            await next.cleanupForTesting()
            throw error
        }
        await next.cleanupForTesting()
    }

    private func withThreeOpenFiles(_ body: (AppModel, [Resource]) async throws -> Void) async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(Data(resource.title.utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let files = [file("One.txt", id: 901), file("Two.txt", id: 902), file("Three.txt", id: 903)]
            for item in files { await model.open(item) }
            try await body(model, files)
        }
    }

    private func savedTabs(of model: AppModel) -> OpenTabs? {
        model.accountFile(AppModel.openTabsFile).flatMap { try? Data(contentsOf: $0) }.flatMap(OpenTabs.init(data:))
    }

    @Test func openTabsComeBackAfterLaerIsGoneWithoutQuitting() async throws {
        try await withThreeOpenFiles { model, files in
            let ids = files.map(\.id)
            model.studyLog.read(ids[1], page: 6, of: 9, at: Date())
            model.saveStudyLog()
            model.flushStudyLog()
            model.openNewTab()
            model.viewerItem = model.viewerTabs[1]
            // Nothing tells Laer it is about to end.
            try await waitUntil { savedTabs(of: model)?.front == 1 }
            try await withRelaunch(of: model) { next, asked in
                #expect(next.viewerTabs.map(\.id) == ids)
                #expect(next.viewerTabs.map(\.title) == files.map(\.title))
                #expect(next.viewerItem?.id == ids[1])
                #expect(next.viewerItem?.startPage == 6)
                #expect(!next.navigation.canGoBack)

                // Only the file in front is read; another is once it is chosen.
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {}).environment(next).environment(next.navigation))
                window.contentView = host
                defer { window.contentView = nil }
                @MainActor func previews(_ view: NSView) -> Int {
                    (view is QLPreviewView ? 1 : 0) + view.subviews.reduce(0) { $0 + previews($1) }
                }
                try await waitUntil { host.layoutSubtreeIfNeeded(); return previews(host) > 0 }
                #expect(previews(host) == 1)
                next.viewerItem = next.viewerTabs[0]
                try await waitUntil { host.layoutSubtreeIfNeeded(); return previews(host) == 2 }
                #expect(previews(host) == 2)
                await next.waitForSearchReadyForTesting()
                #expect(asked.count == 0, "reopening asked for \(asked)")
            }
        }
    }

    @Test func aTabWithoutItsSavedFileIsLeftOutAndTheNextOneIsInFront() async throws {
        try await withThreeOpenFiles { model, files in
            model.viewerItem = model.viewerTabs[1]
            model.viewerItem = ViewerItem(id: "website", title: "Quiz", fileURL: nil,
                                          websiteURL: URL(string: "https://example.itslearning.com/quiz?ticket=synthetic"))
            model.viewerItem = model.viewerTabs[1]
            model.flushOpenTabs()
            let url = try #require(model.accountFile(AppModel.openTabsFile))
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("http") && !text.contains("ticket") && !text.contains("website"))
            try FileManager.default.removeItem(at: try #require(model.viewerTabs[1].fileURL))
            try await withRelaunch(of: model) { next, asked in
                #expect(next.viewerTabs.map(\.id) == [files[0].id, files[2].id])
                #expect(next.viewerItem?.id == files[2].id)
                #expect(asked.count == 0)
            }
        }
    }

    /// A file that ends or hangs Laer while it is shown did so again at every launch.
    @Test func aFileLaerDidNotSurviveShowingIsNotShownAgainUntilChosen() async throws {
        try await withThreeOpenFiles { model, files in
            let ids = files.map(\.id)
            model.flushOpenTabs()
            try await withRelaunch(of: model) { crashed, _ in
                try #require(crashed.viewerItem?.id == ids[2])
                // Leaving Laer for another app is no proof that the file is safe.
                crashed.flushOpenTabs()
                try await withRelaunch(of: crashed) { next, _ in
                    #expect(next.viewerTabs.map(\.id) == ids)
                    #expect(next.viewerItem == nil)
                    #expect(next.unreadTabs == Set(ids))
                    next.viewerItem = next.viewerTabs[0]
                    next.flushOpenTabs()
                    // Chosen by hand, it is in front again at the next launch.
                    try await withRelaunch(of: next) { later, _ in #expect(later.viewerItem?.id == ids[0]) }
                }
            }
        }
    }

    @Test(arguments: [true, false]) func aLaunchThatWentWellShowsTheFileAgain(quits: Bool) async throws {
        try await withThreeOpenFiles { model, files in
            model.flushOpenTabs()
            try await withRelaunch(of: model, settlesAfter: quits ? .seconds(60) : .milliseconds(1)) { next, _ in
                if quits { next.settleOpenTabs() } else { try await waitUntil { savedTabs(of: next)?.isOpening == nil } }
                try await withRelaunch(of: next) { later, _ in #expect(later.viewerItem?.id == files[2].id) }
            }
        }
    }

    @Test func aSavedFilesListThatCannotBeReadLeavesTheOpenTabsAlone() async throws {
        try await withThreeOpenFiles { model, files in
            model.flushOpenTabs()
            let url = try #require(model.accountFile(AppModel.openTabsFile))
            let manifest = url.deletingLastPathComponent().appending(path: "download-manifest.json")
            let list = try Data(contentsOf: manifest), tabs = try Data(contentsOf: url)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: manifest.path)
            try await withRelaunch(of: model) { next, _ in
                #expect(next.viewerTabs.isEmpty)
                next.settleOpenTabs()
                let left = try Data(contentsOf: url)
                #expect(left == tabs)
                // Laer moved the list it could not read aside.
                try? FileManager.default.removeItem(at: manifest)
                try list.write(to: manifest)
                try await withRelaunch(of: next) { later, _ in #expect(later.viewerTabs.map(\.id) == files.map(\.id)) }
            }
        }
    }

    /// The saved sign-in could not be read for a moment at launch, so the account was put away without signing out.
    @Test(arguments: [true, false]) func signingInAfterTheKeychainRefusedKeepsOnlyTheSamePersonsTabs(samePerson: Bool) async throws {
        try await withThreeOpenFiles { model, files in
            let person = try signedInPerson(model)
            let url = try #require(model.accountFile(AppModel.openTabsFile))
            model.putAccountAwayForTesting()
            #expect(model.viewerTabs.isEmpty)
            var next = person
            if !samePerson { next.personId += 1 }
            await model.startIsolatedSession(person: next)
            #expect(model.viewerTabs.map(\.id) == (samePerson ? files.map(\.id) : []))
            #expect(FileManager.default.fileExists(atPath: url.path) == samePerson)
        }
    }

    enum Leaving: CaseIterable { case signOut, removeLocalData, anotherAccount }

    @Test(arguments: Leaving.allCases) func leavingAnAccountForgetsItsOpenTabs(how: Leaving) async throws {
        try await withThreeOpenFiles { model, _ in
            let person = try signedInPerson(model)
            model.flushOpenTabs()
            let url = try #require(model.accountFile(AppModel.openTabsFile))
            try #require(FileManager.default.fileExists(atPath: url.path))
            switch how {
            case .signOut: await model.signOut()
            case .removeLocalData: await model.signOut(removeLocalData: true)
            case .anotherAccount:
                var other = person
                other.personId += 1
                await model.startIsolatedSession(person: other)
                #expect(model.viewerTabs.isEmpty)
            }
            #expect(!FileManager.default.fileExists(atPath: url.path))
            await model.startIsolatedSession(person: person)
            #expect(model.viewerTabs.isEmpty)
            #expect(model.viewerItem == nil)
        }
    }

    @Test func signingInAgainAsTheSamePersonKeepsTheOpenTabs() async throws {
        try await withThreeOpenFiles { model, files in
            let person = try signedInPerson(model)
            await model.startIsolatedSession(person: person)
            #expect(model.viewerTabs.map(\.id) == files.map(\.id))
            #expect(model.viewerItem?.id == files[2].id)
        }
    }

    @Test(arguments: [
        "not JSON", #"{"tabs":[]}"#,
        #"{"version":0,"tabs":[{"id":"TAB","title":"One.txt"}],"front":0}"#,
        #"{"version":1,"tabs":[{"id":"TAB","title":"One.txt"}],"front":4}"#,
        #"{"version":1,"tabs":[{"id":"TAB","title":"One.txt"},{"id":"TAB","title":"One.txt"}],"front":0}"#,
    ])
    func openTabsThatCannotBeReadAreIgnored(saved: String) async throws {
        try await withThreeOpenFiles { model, files in
            model.flushOpenTabs()
            let url = try #require(model.accountFile(AppModel.openTabsFile))
            try Data(saved.replacingOccurrences(of: "TAB", with: files[0].id).utf8).write(to: url)
            try await withRelaunch(of: model) { next, _ in
                #expect(next.viewerTabs.isEmpty)
                await next.open(files[0])
                next.flushOpenTabs()
                #expect(savedTabs(of: next)?.tabs.map(\.id) == [files[0].id])
            }
        }
    }

    @Test func savingAgainPreservesAFolderAtTheSavedPath() async throws {
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(Data("Reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            await model.download(resource)
            let saved = try #require(await model.savedFileURL(for: resource))
            try FileManager.default.removeItem(at: saved)
            try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
            let note = saved.appendingPathComponent("Note.txt")
            let bytes = Data("Keep this note".utf8)
            try bytes.write(to: note)
            await model.download(resource)
            #expect(try Data(contentsOf: note) == bytes)
        }
    }

    enum MissingFileAction: CaseIterable {
        case lookup, open, save, replace
    }

    @Test(arguments: MissingFileAction.allCases)
    func missingBytesClearTheSavedMark(action: MissingFileAction) async throws {
        var failDownload = false
        try await withFileOpen(fetch: { resource, _, staging in
            if failDownload { throw DownloadError.invalidResponse }
            return try stage(Data("Saved reading".utf8), named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            await model.download(resource)
            let saved = try #require(await model.savedFileURL(for: resource))
            try #require(model.savedAssets[resource.id] != nil)
            try FileManager.default.removeItem(at: saved)
            failDownload = true

            switch action {
            case .lookup:
                #expect(await model.savedFileURL(for: resource) == nil)
            case .open:
                #expect(await model.open(resource) == .unavailable)
            case .save, .replace:
                await model.download(resource, replaceExisting: action == .replace)
            }

            if action != .lookup {
                #expect(model.downloadStates[resource.id] == .failed("The download failed."))
            }
            #expect(model.savedAssets[resource.id] == nil)
        }
    }

    @Test(arguments: [false, true])
    func openTabFollowsTheNewerSavedCopy(backgroundTab: Bool) async throws {
        var bytes = Data("Original reading".utf8)
        try await withFileOpen(fetch: { resource, _, staging in
            try stage(bytes, named: resource.title, type: "text/plain", in: staging)
        }) { model, _ in
            let resource = file("Reading.txt")
            guard case let .opened(original) = await model.open(resource) else {
                Issue.record("Expected to open the original file")
                return
            }
            if backgroundTab { model.openNewTab() }
            let selectedID = model.viewerItem?.id

            bytes = Data("Revised reading".utf8)
            await model.download(resource, replaceExisting: true)

            let replacement = try #require(await model.savedFileURL(for: resource))
            let replacementBytes = try Data(contentsOf: replacement)
            #expect(replacementBytes == bytes)
            #expect(!FileManager.default.fileExists(atPath: original.path))
            let tab = try #require(model.viewerTabs.first { $0.id == resource.id })
            #expect(tab.fileURL == replacement)
            #expect(tab.openingID == nil)
            #expect(model.viewerItem?.id == selectedID)
            if !backgroundTab { #expect(model.viewerItem?.fileURL == replacement) }
        }
    }

    @Test func explicitSaveStopsWithoutKeepingIncompleteBytes() async throws {
        var started = false
        var cancelled = false
        try await withFileOpen(fetch: { _, _, _ in
            started = true
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelled = true
                throw error
            }
            throw DownloadError.invalidResponse
        }) { model, staging in
            let resource = file("Handout.pdf")
            model.startFileSave(resource)
            model.startFileSave(resource)
            try await waitUntil { started && model.downloadStates[resource.id] == .downloading }
            let save = try #require(model.fileSaves[resource.id])
            model.stopFileSave(resource)
            await save.value
            try await waitUntil { cancelled && model.downloadStates[resource.id] == .idle }
            #expect(model.fileSaves[resource.id] == nil)
            try await expectNothingSaved(resource, model: model, staging: staging)
        }
    }

    @Test func explicitSaveReportsOnlyCommittedBytesAndRemovesTheCopy() async throws {
        try await withFileOpen(fetch: { _, _, directory in
            try stage(Data("%PDF-1.4\n%%EOF".utf8), named: "Handout.pdf", type: "application/pdf", in: directory)
        }) { model, _ in
            let resource = file("Handout.pdf")
            model.startFileSave(resource)
            let save = try #require(model.fileSaves[resource.id])
            await save.value
            let url = try #require(model.localFileURL(for: resource.id))
            #expect(try Data(contentsOf: url) == Data("%PDF-1.4\n%%EOF".utf8))
            await model.removeSavedFile(resource)
            #expect(model.localFileURL(for: resource.id) == nil)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func savedStorageCountsOnDiskBytesByCourseAndRemovesOnlyTheConfirmedCopies() async throws {
        try await withFileOpen(fetch: { resource, _, directory in
            let length = resource.courseId == 12 ? 90 : 160
            return try stage(Data(repeating: 65, count: length), named: resource.title, type: "text/plain", in: directory)
        }) { model, _ in
            await model.refreshCourses()
            var first = file("Handout.txt")
            first.courseId = 12
            var second = file("Worksheet.txt")
            second.elementId += 1
            second.courseId = 11
            var missing = file("Missing.txt")
            missing.elementId += 2
            missing.courseId = 12
            for resource in [first, second, missing] { await model.download(resource) }
            try FileManager.default.removeItem(at: try #require(model.localFileURL(for: missing.id)))

            let storage = await model.savedFileStorage()
            #expect(storage.bytes == 250)
            #expect(storage.groups.map(\.id) == [11, 12])
            #expect(storage.groups.map(\.bytes) == [160, 90])
            let remove = try #require(storage.groups.first?.assets)
            let store = try #require(model.downloads)
            #expect(await model.removeSavedFiles(remove, in: store))
            #expect(model.localFileURL(for: second.id) == nil)
            #expect(model.localFileURL(for: first.id) != nil)
            #expect(await model.savedFileStorage().bytes == 90)
            #expect(await model.removeSavedFiles(storage.assets.filter { $0.id == first.id }, in: store))
            #expect(await model.savedFileStorage().assets.isEmpty)
        }
    }

    @Test func preparingAFolderReadsTheListingWithoutDownloadingAnyFiles() async throws {
        var transfers = 0
        try await withTestModel(fileFetcher: { _, _ in
            transfers += 1
            throw DownloadError.invalidResponse
        }) { model in
            let scope = OfflineFileScope(courseId: 12, folderId: 701)
            let plan = try await model.prepareOfflineFiles(scope)
            #expect(plan.files.map(\.elementId) == [704])
            #expect(plan.files.first?.courseId == scope.courseId)
            #expect(plan.downloadCount == 1)
            #expect(plan.unknownSizes == 1)
            #expect(transfers == 0)
        }
    }

    @Test func offlinePlanDeduplicatesFilesSkipsWebsiteItemsAndTracksUnknownSizes() async throws {
        try await withTestModel { model in
            var page = file("Web page.pdf")
            page.elementType = "WebLink"
            var noID = file("Untitled.pdf")
            noID.elementId = 0
            let handout = file("Handout.pdf")
            var slides = file("Slides.pptx")
            slides.elementId += 1
            var plan = OfflineFilePlan(
                scope: OfflineFileScope(courseId: 12, folderId: 42),
                session: CollectionSession(model),
                candidates: [handout, page, handout, slides, noID],
                canSave: model.canSaveOffline
            )
            #expect(plan.files == [handout, slides])
            #expect(plan.skipped == 2)
            plan.addDownload(size: 4000)
            plan.addDownload(size: nil)
            #expect(plan.knownBytes == 4000)
            #expect(plan.unknownSizes == 1)
            #expect(plan.downloadCount == 2)
        }
    }

    @Test func offlinePlanLeavesOutSizesNothingIsKnownAbout() async throws {
        try await withTestModel { model in
            var slides = file("Slides.pdf")
            slides.elementId += 1
            var plan = OfflineFilePlan(
                scope: OfflineFileScope(courseId: 12), session: CollectionSession(model),
                candidates: [file("Handout.pdf"), slides], canSave: model.canSaveOffline
            )
            plan.existingBytes = 28_000
            plan.addDownload(size: nil)
            #expect(plan.downloadLine == "1 to download")
            #expect(plan.filesLine.hasPrefix("2 files · 28"))
            #expect(plan.filesLine.hasSuffix("plus 1 of unknown size"))
            plan.existingBytes = 0
            #expect(plan.filesLine == "2 files")
        }
    }

    @Test func offlineSaveIsSequentialAndNeverRetriesOrReportsFailedFilesReady() async throws {
        var requests: [String] = []
        let first = file("Worksheet.txt")
        var second = file("Handout.txt")
        second.elementId += 1
        let scope = OfflineFileScope(courseId: 12, folderId: 42)
        try await withFileOpen(fetch: { resource, _, directory in
            requests.append(resource.id)
            if resource.id == first.id { throw DownloadError.invalidResponse }
            return try stage(Data("Test material".utf8), named: resource.title, type: "text/plain", in: directory)
        }) { model, _ in
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: [first, second], canSave: model.canSaveOffline)
            #expect(requests.isEmpty)
            let task = try #require(model.offlineFileSaves.start(plan, using: model))
            await task.value
            #expect(requests == [first.id, second.id])
            #expect(model.offlineFileSaves.incomplete.contains(scope))
            #expect(model.offlineFileSaves.savedCopies(for: scope, using: model).map(\.id) == [second.id])
            let saved = try #require(model.localFileURL(for: second.id))
            let store = try #require(model.downloads)
            #expect(await model.removeSavedFiles(model.offlineFileSaves.savedCopies(for: scope, using: model), in: store))
            #expect(!FileManager.default.fileExists(atPath: saved.path))
        }
    }

    @Test func stoppingAnOfflineSaveLeavesCompletedCopiesAndDoesNotStartLaterFiles() async throws {
        var first = file("First.txt")
        var second = file("Second.txt")
        var third = file("Third.txt")
        first.courseId = 12
        second.elementId += 1
        third.elementId += 2
        let scope = OfflineFileScope(courseId: 12, folderId: nil)
        var requests: [String] = []
        try await withFileOpen(fetch: { resource, _, directory in
            requests.append(resource.id)
            if resource.id == second.id { try await Task.sleep(for: .seconds(30)) }
            return try stage(Data("Test material".utf8), named: resource.title, type: "text/plain", in: directory)
        }) { model, _ in
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: [first, second, third], canSave: model.canSaveOffline)
            let task = try #require(model.offlineFileSaves.start(plan, using: model))
            try await waitUntil { requests.count == 2 }
            #expect(model.offlineFileSaves.savedCopies(for: scope, using: model).count == 1)
            model.offlineFileSaves.stop(scope)
            await task.value
            #expect(requests == [first.id, second.id])
            #expect(model.offlineFileSaves.progress == nil)
            #expect(model.offlineFileSaves.savedCopies(for: scope, using: model).map(\.id) == [first.id])
        }
    }

    @Test func offlineReadySurvivesRestoringThePlanAndRequiresEveryCopyOnDisk() async throws {
        let resource = file("Handout.txt")
        let scope = OfflineFileScope(courseId: 12, folderId: 42)
        try await withFileOpen(fetch: { resource, _, directory in
            try stage(Data("Test material".utf8), named: resource.title, type: "text/plain", in: directory)
        }) { model, _ in
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: [resource],
                                       canSave: model.canSaveOffline)
            let task = try #require(model.offlineFileSaves.start(plan, using: model))
            await task.value

            let restored = OfflineFileSaves()
            await restored.restore(courseId: scope.courseId, using: model)
            let record = try #require(restored.record(for: scope))
            #expect(record.isReady(with: restored.savedCopies(for: scope, using: model)))
            let saved = try #require(model.localFileURL(for: resource.id))
            try FileManager.default.removeItem(at: saved)
            #expect(!record.isReady(with: restored.savedCopies(for: scope, using: model)))
        }
    }

    @Test func zeroLearningObjectIDsDoNotMakeALinkLookLikeAFile() async throws {
        let resources = try await ItslearningClient(transport: FixtureTransport()).rootResources(courseId: 12).items
        let link = try #require(resources.first { $0.elementId == 703 })
        let pdf = try #require(resources.first { $0.elementId == 702 })
        #expect(link.learningObjectId == 0)
        #expect(link.learningObjectInstanceId == 0)
        #expect(FileAcquirer.canAttempt(link))
        #expect(!FileOpen.Classification(link).showsFileActions)
        #expect(CommandPalette.isLink(SearchHit(resource: link, courseId: 12, context: nil)))
        #expect(FileOpen.Classification(pdf).showsFileActions)
        #expect(!CommandPalette.isLink(SearchHit(resource: pdf, courseId: 12, context: nil)))
    }

    @Test func courseLinkContextMenuDoesNotOfferSave() async throws {
        try await withTestModel { model in
            let resources = try await ItslearningClient(transport: FixtureTransport()).rootResources(courseId: 12).items
            let link = try #require(resources.first { $0.elementId == 703 })
            let pdf = try #require(resources.first { $0.elementId == 702 })

            let linkItems = try contextMenuTitles(for: ResourceRow(resource: link, open: {}).environment(model))
            let pdfItems = try contextMenuTitles(for: ResourceRow(resource: pdf, open: {}).environment(model))
            #expect(!linkItems.contains("Save"))
            #expect(linkItems.contains("Open on the website"))
            #expect(pdfItems.contains("Save"))
        }
    }

    private func contextMenuTitles<V: View>(for view: V) throws -> [String] {
        let size = CGSize(width: 400, height: 44)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: size.width / 2, y: size.height / 2),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        func findMenu(in view: NSView) -> NSMenu? {
            if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
            for subview in view.subviews.reversed() {
                if let menu = findMenu(in: subview) { return menu }
            }
            return nil
        }
        let menu = try #require(findMenu(in: host))
        return menu.items.map(\.title)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for the open")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func file(_ title: String, id: Int = 900) -> Resource {
        Resource(elementId: id, elementType: "LearningToolElement", title: title, learningObjectId: id - 881)
    }

    private func stage(_ bytes: Data, named name: String, type: String, in directory: URL) throws -> FileAcquirer.Staged {
        let url = directory.appending(path: UUID().uuidString)
        try bytes.write(to: url)
        return .init(file: url, suggestedName: name, contentType: type)
    }

    private func withFileOpen(
        fetch: @escaping (Resource, FileAcquirer.PDFPageReady?, URL) async throws -> FileAcquirer.Staged,
        _ body: (AppModel, URL) async throws -> Void
    ) async throws {
        let staging = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await withTestModel(fileFetcher: { try await fetch($0, $1, staging) }) { model in
            try await body(model, staging)
        }
    }

    private func expectNothingSaved(_ resource: Resource, model: AppModel, staging: URL) async throws {
        #expect(model.savedAssets[resource.id] == nil)
        #expect(await model.savedFileURL(for: resource) == nil)
        #expect(!model.viewerTabs.contains { $0.id == resource.id })
        let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        #expect(stagedFiles.isEmpty)
        let store = try #require(model.downloads)
        #expect(await store.allAssets().isEmpty)
    }
}
