import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// What the redesigned Messages page shows around an empty inbox, a new message and a draft.
/// Hand-written threads with made-up names, example host.
@Suite(.serialized)
@MainActor
struct NewMessagesLayoutTests {
    private static let thread = #"""
    {"InstantMessageThreadId": 1, "Name": "Seminar group 3", "SortIndex": 900, "LastReadInstantMessageId": 110,
     "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
     "LastMessage": {"MessageId": 110, "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "CreatedByName": "Maja Holm",
                     "Text": "See you Thursday."}}
    """#

    private func transport(threads: [String]) -> RecordingTransport {
        specTransport { request in
            switch request.routeTemplate {
            case "instantmessages/messagethreads/v4":
                return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: threads.count)), "HasMore": false}"#)
            case "instantmessages/messagethreads/unread/count/v1":
                return .json("0")
            case "instantmessages/messagethreads/{id}/messages/v3":
                return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page("", count: 0))}"#)
            default:
                return nil
            }
        }
    }

    /// Hosts the page and waits until its texts satisfy `done`.
    private func texts(
        of page: some View, width: CGFloat, until done: ([String]) -> Bool
    ) async throws -> (texts: [String], host: NSView) {
        let size = CGSize(width: width, height: 700)
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        var texts: [String] = []
        for _ in 0..<400 {
            host.layoutSubtreeIfNeeded()
            texts = AccessibilityTree.texts(in: host)
            if done(texts) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        return (texts, host)
    }

    private func messages(_ model: AppModel) -> some View {
        NewMessagesView().environment(model).environment(model.navigation)
    }

    @Test(arguments: [1_100.0, 600.0])
    func anEmptyInboxIsOnePaneWithOneNewMessageActionAndNoStrandedSearchBar(width: CGFloat) async throws {
        try await withTestModel(transport: transport(threads: [])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let (texts, host) = try await texts(of: messages(model), width: width) { $0.contains("No messages") }
            try #require(texts.contains("No messages"), "The empty inbox never said so: \(texts)")
            #expect(!texts.contains("Search messages"), "A search bar is stranded above an empty inbox")
            let actions = AccessibilityTree.elements(in: host).filter { AccessibilityTree.label(of: $0) == "New message" }
            #expect(actions.count == 1, "New message is offered \(actions.count) times")
        }
    }

    @Test func anInboxWithConversationsKeepsItsSearchAndNewMessage() async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let (texts, _) = try await texts(of: messages(model), width: 1_100) { $0.contains("Search messages") }
            #expect(texts.contains("Search messages"))
            #expect(texts.contains("New message"))
            #expect(!texts.contains("No messages"))
        }
    }

    @Test func theRecipientFieldHoldsNoPromptThatReadsAsAnEnteredName() async throws {
        try await withTestModel(transport: transport(threads: [])) { model in
            let pane = NewMessagesNewConversation(draft: NewMessageDraft(), back: nil, onClose: {}, onSent: { _ in })
                .environment(model).environment(model.navigation)
            let (texts, host) = try await texts(of: pane, width: 900) { $0.contains("To") }
            try #require(texts.contains("To"), "The To field never appeared: \(texts)")
            // The prompt of an empty field is what VoiceOver calls its placeholder.
            let prompts = AccessibilityTree.elements(in: host).compactMap { element -> String? in
                let selector = #selector(NSAccessibilityProtocol.accessibilityPlaceholderValue)
                guard let object = element as? NSObject, object.responds(to: selector) else { return nil }
                return object.perform(selector)?.takeUnretainedValue() as? String
            }
            #expect(!prompts.contains("Name"), "The empty To field shows a \"Name\" prompt in the colour of the label, which reads as a typed name")
        }
    }

    /// The control's look (words, not a trash glyph) is judged in the snapshot; this keeps what it does: one press
    /// clears this conversation's reply and nothing else, with no other conversation's draft touched.
    @Test func discardingADraftClearsOnlyThatConversationsReply() async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            model.navigation.setRedesignedReplyDraft("I’ll bring the printed figures.", threadId: 1)
            model.navigation.setRedesignedReplyDraft("Another conversation’s draft.", threadId: 2)
            let thread = MessageFixture.thread(1, name: "Seminar group 3", with: ["Maja Holm"])
            let page = NewConversationView(thread: thread, me: 1, back: nil, onChange: { _ in })
                .environment(model).environment(model.navigation)
            let (_, host) = try await texts(of: page, width: 900) { $0.contains("Discard draft") }
            let discard = try #require(AccessibilityTree.elements(in: host).first { AccessibilityTree.label(of: $0) == "Discard draft" })
            #expect(discard.accessibilityPerformPress?() == true)
            for _ in 0..<40 where model.navigation.redesignedReplyDrafts[1] != nil { try await Task.sleep(for: .milliseconds(25)) }
            #expect(model.navigation.redesignedReplyDrafts[1] == nil, "Discarding no longer clears the draft")
            #expect(model.navigation.redesignedReplyDrafts[2] == "Another conversation’s draft.")
        }
    }
}
