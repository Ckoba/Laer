import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Laer

/// Library search is shelved (owner, 7 Dec 2026): the redesigned reader's ⋯ menu offers no library search.
@MainActor
struct ReaderMenuTests {
    @Test func redesignedFileMenuHasNoLibrarySearch() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture().write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let file = ViewerItem(id: "fixture-reader-menu", title: "Estuary.pdf", fileURL: url)
            let suite = "LaerReaderMenu-\(UUID())"
            let preferences = try #require(UserDefaults(suiteName: suite))
            defer { preferences.removePersistentDomain(forName: suite) }

            let menu = NSHostingMenu(rootView: FileMenu(item: file, onToggleFull: {}, usesNewUI: true, controller: nil)
                .environment(model).defaultAppStorage(preferences))
            func titles(_ menu: NSMenu) -> [String] {
                menu.update()
                return menu.items.flatMap { [$0.title] + ($0.submenu.map(titles) ?? []) }
            }
            let all = titles(menu)
            #expect(all.contains("Copy Title"))
            #expect(!all.contains { $0.localizedCaseInsensitiveContains("Library") }, "\(all)")
        }
    }
}
