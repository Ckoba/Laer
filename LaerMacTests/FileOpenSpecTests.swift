import AppKit
import Foundation
import LaerCore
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
        let model = await AppModel.forTesting()
        do {
            let resources = try await ItslearningClient(transport: FixtureTransport()).rootResources(courseId: 12).items
            let link = try #require(resources.first { $0.elementId == 703 })
            let pdf = try #require(resources.first { $0.elementId == 702 })

            let linkItems = try contextMenuTitles(for: ResourceRow(resource: link, open: {}).environment(model))
            let pdfItems = try contextMenuTitles(for: ResourceRow(resource: pdf, open: {}).environment(model))
            #expect(!linkItems.contains("Save"))
            #expect(linkItems.contains("Open on the website"))
            #expect(pdfItems.contains("Save"))
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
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

    private func file(_ title: String) -> Resource {
        Resource(elementId: 900, elementType: "LearningToolElement", title: title, learningObjectId: 19)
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
        let model = await AppModel.forTesting(fileFetcher: { resource, preview in
            try await fetch(resource, preview, staging)
        })
        do {
            try await body(model, staging)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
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
