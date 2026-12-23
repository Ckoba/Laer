import AppKit
import LaerCore
import LaerFixtures
import PDFKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Laer

/// Takes the README's pictures: Laer's real window, with its frame, corners and shadow, on invented data.
/// `just readme-images` runs it and copies the pictures to `docs/assets`; other runs skip it.
@MainActor
@available(macOS 14.4, *)
final class ReadmeImageTests: XCTestCase {
    private static let size = CGSize(width: 1360, height: 850)

    func testReadmeImages() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LAER_README_IMAGES"] == "1", "Run with just readme-images")

        let standard = UserDefaults.standard
        let outer = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let previousAppearance = NSApp.appearance
        let (preferences, suite) = try makeTestDefaults("LaerReadme")
        defer {
            standard.setVolatileDomain(outer, forName: UserDefaults.argumentDomain)
            discardTestDefaults(preferences, suite: suite)
            NSApp.appearance = previousAppearance
        }
        var arguments = outer
        arguments[HomeInterface.preferenceKey] = true
        arguments[AppModel.optionalFeaturesAskedKey] = true
        arguments[AppModel.fetchesAheadKey] = false
        arguments[AppModel.searchOCRPreference] = false
        arguments["examPlanAddress"] = ""
        arguments["studyLinks"] = try JSONEncoder().encode([StudyLink]())
        standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        preferences.set(true, forKey: HomeInterface.preferenceKey)

        let semester = ReadmeSemester(now: Date())
        try await withTestModel(transport: specTransport(semester.answer), fileFetcher: { resource, _ in
            let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try ReadmePages.pdf(named: resource.title).write(to: staged, options: .atomic)
            return .init(file: staged, suggestedName: resource.title, contentType: "application/pdf")
        }) { model in
            await model.refreshAll()
            for course in model.activeCourses { await model.loadPlans(courseId: course.courseId) }
            let plan = try XCTUnwrap(model.plans[ReadmeSemester.memory]?.first { $0.id == ReadmeSemester.lecture })
            let files = try XCTUnwrap(plan.elements).map { Resource(planElement: $0, courseId: ReadmeSemester.memory) }
            for file in files.prefix(2) { await model.download(file) }
            await model.waitForSearchReadyForTesting()

            model.navigation.show(.home)
            try await capture("home", model: model, preferences: preferences)

            var search = SearchReturnState(text: "forgetting", scope: .everywhere, kind: nil, fileType: nil, selectedID: nil,
                                           visibleCount: 60, localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: [])
            search.localHits = await model.search(search.text, scope: .everywhere, kinds: [], fileExtension: nil)
            XCTAssertFalse(search.localHits.isEmpty)
            try await capture("search", model: model, preferences: preferences, search: search)

            model.navigation.show(.course(ReadmeSemester.memory), tab: .plans)
            model.viewerWidth = 620
            // The slides open where the student stopped, on the page with the figure.
            model.studyLog.positions[files[0].id] = .init(page: 1, pageCount: 4, at: Date())
            for file in files.prefix(2).reversed() { _ = await model.open(file) }
            try await capture("reader", model: model, preferences: preferences, showsPDF: true)
        }
    }

    /// Shows the window behind every other app's, without taking the keyboard, long enough to photograph it.
    private func capture(
        _ name: String, model: AppModel, preferences: UserDefaults, search: SearchReturnState? = nil,
        showsPDF: Bool = false
    ) async throws {
        for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
            preferences.set(theme, forKey: Appearance.key)
            NSApp.appearance = NSAppearance(named: appearance)
            // As SwiftUI makes Laer's window for `.windowStyle(.hiddenTitleBar)`.
            let window = PictureWindow(
                contentRect: CGRect(origin: .zero, size: Self.size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: LaerWindowContent(model: model, updater: Updater())
                .overlay { if let search { CommandPalette(restoring: search) } }
                .environment(model).environment(model.navigation)
                .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .transaction { $0.disablesAnimations = true })
            window.contentView = host
            window.setContentSize(Self.size)
            // Beside the pointer, so nothing in the picture is hovered; it may hang over the screen's edge.
            window.center()
            let pointer = NSEvent.mouseLocation, middle = NSScreen.main?.frame.midX ?? 0
            window.setFrameOrigin(NSPoint(x: pointer.x < middle ? pointer.x + 40 : pointer.x - 40 - Self.size.width, y: window.frame.minY))
            window.orderBack(nil)
            defer {
                window.contentView = nil
                window.close()
            }
            let isReady = { !showsPDF || (Self.pdfView(in: host)?.document?.pageCount ?? 0) > 0 }
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(50))
                host.layoutSubtreeIfNeeded()
                if isReady() { break }
            }
            XCTAssertTrue(isReady(), "\(name) did not settle")
            // Nothing is focused until the person presses a key; the search field is the exception.
            if search == nil { window.makeFirstResponder(nil) }
            // Tiles, glass and dark pages finish after the layout does.
            try await Task.sleep(for: .seconds(1.5))
            let image = try await Self.photograph(window)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = "\(name)-\(theme)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private static func pdfView(in view: NSView) -> LaerPDFView? {
        if let pdf = view as? LaerPDFView, !pdf.isHiddenOrHasHiddenAncestor { return pdf }
        return view.subviews.lazy.compactMap(pdfView).first
    }

    private static func photograph(_ window: NSWindow) async throws -> CGImage {
        let content = try await SCShareableContent.currentProcess
        let shown = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: shown)
        let settings = SCStreamConfiguration()
        // Room for the shadow around the window; `tools/readme-images/collect.py` cuts off what stays empty.
        settings.width = Int((filter.contentRect.width + 200) * CGFloat(filter.pointPixelScale))
        settings.height = Int((filter.contentRect.height + 200) * CGFloat(filter.pointPixelScale))
        settings.scalesToFit = false
        settings.captureResolution = .best
        settings.showsCursor = false
        settings.shouldBeOpaque = false
        settings.backgroundColor = .clear
        settings.ignoreShadowsSingleWindow = false
        settings.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
    }
}

/// Draws as the active window, with coloured window buttons, while the person keeps working in another app.
private final class PictureWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    // AppKit asks these private questions when it draws the window buttons and the shadow. Test code only.
    @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
    @objc(_hasActiveControls) func hasActiveControls() -> Bool { true }
    @objc(_hasKeyAppearance) func hasKeyAppearance() -> Bool { true }
    @objc(_hasMainAppearance) func hasMainAppearance() -> Bool { true }
}
