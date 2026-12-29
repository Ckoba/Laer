import AppKit
import LaerCore
import LaerFixtures
import os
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

    /// Text added while Save is still running was never sent, so the field stays open with it.
    @Test func textTypedWhileAnEditSavesStaysInTheField() async throws {
        let transport = HeldEditTransport()
        try await withTestModel(transport: transport) { model in
            let bulletin = try JSONDecoder().decode(Bulletin.self, from: Data(#"{"LightBulletinId": 5, "AllowComments": false}"#.utf8))
            let host = NSHostingView(rootView: BulletinComments(bulletin: bulletin)
                .environment(model).environment(model.navigation).frame(width: 520, height: 300))
            let window = unshownWindow(host, 520, 300)
            defer { window.contentView = nil }
            @MainActor func button(_ title: String) -> AnyObject? {
                AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button && [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)].contains(title) }
            }
            @MainActor func settle(_ condition: () -> Bool) async {
                await waitUntil { host.layoutSubtreeIfNeeded(); return condition() }
            }
            await settle { button("Edit") != nil }
            #expect(try #require(button("Edit")).accessibilityPerformPress?() == true)
            await settle { host.views(NSTextField.self).first { $0.isEditable } != nil }
            #expect(try #require(button("Save")).accessibilityPerformPress?() == true)
            await transport.gate.waitUntilStarted()

            let field = try #require(host.views(NSTextField.self).first { $0.isEditable })
            try #require(window.makeFirstResponder(field))
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.insertText(" and more", replacementRange: NSRange(location: typing.string.utf16.count, length: 0))
            transport.gate.resume()
            // Save works again once the write has ended.
            await settle { button("Edit") != nil || (button("Save") as? NSAccessibilityProtocol)?.isAccessibilityEnabled() == true }
            #expect(host.views(NSTextField.self).first { $0.isEditable }?.stringValue == "First and more")
        }
    }

    /// The first read of the comments is held until released, and answers with what stood there before the post.
    private final class HeldReadTransport: WriteTransport, Sendable {
        let gate = SuspendedOperation()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let isPosted = OSAllocatedUnfairLock(initialState: false)

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            guard request.routeTemplate == "lightbulletins/{id}/comments/v1" else { return try await FixtureTransport().send(request) }
            let first = #"{"Id": 76, "CommentText": "First"}"#
            let isFirstRead = reads.withLock { $0 += 1; return $0 == 1 }
            if isFirstRead { await gate.pause() }
            return .json(isFirstRead ? FixtureResponses.page(first, count: 1)
                : FixtureResponses.page(first + #", {"Id": 77, "CommentText": "Second"}"#, count: 2))
        }

        func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
            isPosted.withLock { $0 = true }
            return .json(#"{"Id": 77, "CommentText": "Second"}"#)
        }
    }

    /// Joining a read that began before the post showed the list without it, as if it had not been sent.
    @Test func aPostedCommentShowsWhenTheCommentsWereStillBeingRead() async throws {
        let transport = HeldReadTransport()
        try await withTestModel(transport: transport) { model in
            let bulletin = try JSONDecoder().decode(Bulletin.self, from: Data(#"{"LightBulletinId": 5, "AllowComments": true}"#.utf8))
            let host = NSHostingView(rootView: BulletinComments(bulletin: bulletin)
                .environment(model).environment(model.navigation).frame(width: 520, height: 300))
            let window = unshownWindow(host, 520, 300)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            await transport.gate.waitUntilStarted()
            let draft = try #require(model.account?.drafts.commentDraft(for: 5))
            draft.text = "Second"
            @MainActor func post() -> AnyObject? {
                AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button && [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)].contains("Post") }
            }
            await waitUntil { host.layoutSubtreeIfNeeded(); return (post() as? NSAccessibilityProtocol)?.isAccessibilityEnabled() == true }
            #expect(try #require(post()).accessibilityPerformPress?() == true)
            await waitUntil { transport.isPosted.withLock { $0 } && draft.text.isEmpty }
            await waitUntil(timeout: .seconds(1)) { transport.reads.withLock { $0 } > 1 }
            transport.gate.resume()
            // The list, and not the field it was written in, which is empty by now.
            await waitUntil { host.layoutSubtreeIfNeeded(); return AccessibilityTree.texts(in: host).contains("First") }
            #expect(draft.text.isEmpty)
            #expect(AccessibilityTree.texts(in: host).contains("Second"))
        }
    }

    /// Closing the window, or going to another page, takes the views away. What was being written stays.
    @Test func aCommentBeingWrittenOutlivesItsPage() async throws {
        try await withTestModel(transport: specTransport { _ in nil }) { model in
            let bulletin = try JSONDecoder().decode(Bulletin.self, from: Data(#"{"LightBulletinId": 5, "AllowComments": true}"#.utf8))
            @MainActor func field(_ body: (NSWindow, NSTextField) throws -> Void) async throws {
                let host = NSHostingView(rootView: BulletinComments(bulletin: bulletin)
                    .environment(model).environment(model.navigation).frame(width: 520, height: 300))
                let window = unshownWindow(host, 520, 300)
                defer { window.contentView = nil }
                await waitUntil { host.layoutSubtreeIfNeeded(); return host.views(NSTextField.self).contains { $0.isEditable } }
                try body(window, try #require(host.views(NSTextField.self).first { $0.isEditable }))
            }
            try await field { window, field in
                try #require(window.makeFirstResponder(field))
                try #require(window.firstResponder as? NSTextView).insertText("Half a thought", replacementRange: NSRange(location: 0, length: 0))
            }
            try await field { _, field in #expect(field.stringValue == "Half a thought") }
        }
    }
}
