import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct SettingsInteractionTests {
    @Test(arguments: [
        (SettingsConfirmation.briefs, "Turn Off and Delete"),
        (.online, "Search Online"),
        (.recognizedText, "Remove Text"),
        (.localData, "Sign Out and Remove"),
        (.institution, "Change Institution")
    ])
    func confirmationSheetOffersSeparateCancelAndConfirmActions(
        request: SettingsConfirmation, action: String
    ) async throws {
        var actions: [String] = []
        let sheet = SettingsConfirmationSheet(request: request) {
            actions.append("cancel")
        } confirm: {
            actions.append("confirm")
        }
        try await withHost(sheet, size: CGSize(width: 344, height: 190)) { host, _ in
            let buttons = AccessibilityTree.elements(in: host).filter { $0.accessibilityRole?() == .button }
            let cancel = try #require(buttons.first { AccessibilityTree.label(of: $0) == "Cancel" || AccessibilityTree.title(of: $0) == "Cancel" })
            let confirm = try #require(buttons.first { AccessibilityTree.label(of: $0) == action || AccessibilityTree.title(of: $0) == action })
            #expect(actions.isEmpty)
            #expect(cancel.accessibilityPerformPress?() == true)
            #expect(actions == ["cancel"])
            #expect(confirm.accessibilityPerformPress?() == true)
            #expect(actions == ["cancel", "confirm"])
        }
    }

    /// A lecture card's file row opens on click: no ⋯ button, and its context menu has no library search or citation.
    @Test func lectureFileRowHasNoMenuButtonOrLibraryItems() async throws {
        let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(
            #"{"id":7,"elements":[{"id":8,"title":"Handout.pdf","isResource":true}]}"#.utf8
        ))
        let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
        try await withTestModel { model in
            let card = NewHomeLectureCard(lecture: lecture, now: Date(), empty: (.init(), ""))
                .environment(model)
                .environment(model.navigation)

            try await withHost(card, size: CGSize(width: 420, height: 320)) { host, window in
                let elements = AccessibilityTree.elements(in: host)
                let row = try #require(elements.first {
                    AccessibilityTree.label(of: $0) == "Handout" || AccessibilityTree.title(of: $0) == "Handout"
                })
                let labels = elements.flatMap { [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)] }.compactMap { $0 }
                #expect(!labels.contains { $0.hasPrefix("Actions for") }, "\(labels)")
                let frame = window.convertFromScreen(try #require(row.accessibilityFrame?()))
                let event = try #require(NSEvent.mouseEvent(
                    with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                ))
                let menu = try #require(fileMenu(in: host, for: event))
                let titles = menu.items.map(\.title)
                #expect(titles.contains("Copy Title"), "\(titles)")
                #expect(!titles.contains("Copy Citation") && !titles.contains("Search Library"), "\(titles)")
            }
        }
    }

    private func withHost(
        _ view: some View, size: CGSize, body: (NSView, NSWindow) throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        try body(host, window)
        #expect(!window.isVisible)
    }

    private func fileMenu(in view: NSView, for event: NSEvent) -> NSMenu? {
        if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
        return view.subviews.reversed().lazy.compactMap { fileMenu(in: $0, for: event) }.first
    }
}
