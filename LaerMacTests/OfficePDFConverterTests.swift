import Foundation
import Testing
import WebKit
@testable import Laer

struct OfficePDFConverterTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) @MainActor
    func handlesXPCWarmupCallbacksOffMain(acceptsConnection: Bool) async {
        let listener = NSXPCListener.anonymous()
        let service = PreviewService(acceptsConnection: acceptsConnection)
        listener.delegate = service
        listener.resume()

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: QuickLookPreviewing.self)
        connection.resume()
        defer {
            connection.invalidate()
            listener.invalidate()
            withExtendedLifetime(service) {}
        }

        let (prepared, offMain) = await withCheckedContinuation { continuation in
            OfficePDFConverter.prepareService(on: connection) { prepared in
                continuation.resume(returning: (prepared, !Thread.isMainThread))
            }
        }
        #expect(prepared == acceptsConnection)
        #expect(offMain)
    }

    /// WebKit refuses the whole list over one unsupported pattern, and the converter then fails every file.
    @Test @MainActor func localOnlyRulesCompile() async throws {
        let store = try #require(WKContentRuleListStore.default())
        let identifier = "LaerOfficeLocalOnlySpec-\(UUID().uuidString)"
        defer { store.removeContentRuleList(forIdentifier: identifier) { _ in } }
        _ = try await store.compileContentRuleList(
            forIdentifier: identifier, encodedContentRuleList: OfficePDFConverter.localOnlyRuleSource)
    }

    /// With the rules, a page cannot fetch anything that is not local; without them the same page does.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) @MainActor
    func localOnlyRulesBlockOtherSchemes(withRules: Bool) async throws {
        let store = try #require(WKContentRuleListStore.default())
        let identifier = "LaerOfficeLocalOnlySpec-\(UUID().uuidString)"
        defer { store.removeContentRuleList(forIdentifier: identifier) { _ in } }
        let counter = SchemeCounter()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(counter, forURLScheme: "laerspec")
        if withRules {
            let rules = try #require(try await store.compileContentRuleList(
                forIdentifier: identifier, encodedContentRuleList: OfficePDFConverter.localOnlyRuleSource))
            configuration.userContentController.add(rules)
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        let page = FileManager.default.temporaryDirectory.appending(path: "LaerRulesSpec-\(UUID().uuidString).html")
        try Data(#"<html><body><img src="laerspec://example.itslearning.com/a.png"></body></html>"#.utf8).write(to: page)
        defer { try? FileManager.default.removeItem(at: page) }
        view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline, counter.requests == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(counter.requests == (withRules ? 0 : 1))
    }
}

private final class PreviewService: NSObject, NSXPCListenerDelegate, QuickLookPreviewing {
    let acceptsConnection: Bool

    init(acceptsConnection: Bool) { self.acceptsConnection = acceptsConnection }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard acceptsConnection else { return false }
        connection.exportedInterface = NSXPCInterface(with: QuickLookPreviewing.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func preparePreview(reply: @escaping () -> Void) { reply() }
    func writePreview(sourcePath: String, outputPath: String, reply: @escaping (Bool) -> Void) { reply(false) }
}

private final class SchemeCounter: NSObject, WKURLSchemeHandler {
    private(set) var requests = 0

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        requests += 1
        task.didFailWithError(URLError(.cancelled))
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
