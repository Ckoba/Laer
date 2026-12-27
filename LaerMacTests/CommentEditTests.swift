import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct CommentEditTests {
    /// One comment the person may edit, whose save waits until released.
    private final class HeldEditTransport: WriteTransport, Sendable {
        let gate = SuspendedOperation()

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            guard request.routeTemplate == "lightbulletins/{id}/comments/v1" else { return try await FixtureTransport().send(request) }
            return .json(FixtureResponses.page(#"{"Id": 76, "CommentText": "First", "AllowEditComment": true}"#, count: 1))
        }

        func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
            await gate.pause()
            return .json("{}")
        }
    }

    private func editor(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    /// Text added while Save is still running was never sent, so the field stays open with it.
    @Test func textTypedWhileAnEditSavesStaysInTheField() async throws {
        let transport = HeldEditTransport()
        try await withTestModel(transport: transport) { model in
            let bulletin = try JSONDecoder().decode(Bulletin.self, from: Data(#"{"LightBulletinId": 5, "AllowComments": false}"#.utf8))
            let host = NSHostingView(rootView: BulletinComments(bulletin: bulletin)
                .environment(model).environment(model.navigation).frame(width: 520, height: 300))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 300), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func button(_ title: String) -> AnyObject? {
                AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button && [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)].contains(title) }
            }
            @MainActor func settle(_ condition: () -> Bool) async {
                await waitUntil { host.layoutSubtreeIfNeeded(); return condition() }
            }
            await settle { button("Edit") != nil }
            #expect(try #require(button("Edit")).accessibilityPerformPress?() == true)
            await settle { editor(in: host) != nil }
            #expect(try #require(button("Save")).accessibilityPerformPress?() == true)
            await transport.gate.waitUntilStarted()

            let field = try #require(editor(in: host))
            try #require(window.makeFirstResponder(field))
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.insertText(" and more", replacementRange: NSRange(location: typing.string.utf16.count, length: 0))
            transport.gate.resume()
            // Save works again once the write has ended.
            await settle { button("Edit") != nil || (button("Save") as? NSAccessibilityProtocol)?.isAccessibilityEnabled() == true }
            #expect(editor(in: host)?.stringValue == "First and more")
        }
    }
}
