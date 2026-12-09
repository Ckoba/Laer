import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct FileTabCloseTests {
    /// Every target is at least 24 × 24 pt (docs/ui-redesign.md). The × is drawn 16 pt, centred in its target,
    /// and the target sits on top of the tab's own button, so a click around the glyph closes rather than selects.
    @Test func closeButtonTargetIsAtLeast24PointsAndCentredOnTheGlyphBox() async throws {
        try await withTestModel { model in
            model.viewerItem = ViewerItem(id: "tab-a", title: "Alpha.pdf", fileURL: nil)
            model.viewerItem = ViewerItem(id: "tab-b", title: "Beta.pdf", fileURL: nil)
            model.viewerItem = model.viewerTabs.first { $0.id == "tab-a" }
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 80),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileTabStrip().environment(model).environment(model.navigation).padding(20))
            window.contentView = host
            defer { window.contentView = nil }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            let elements = AccessibilityTree.elements(in: host)
            let close = try #require(elements.first { AccessibilityTree.label(of: $0) == "Close Alpha.pdf" })
            let tab = try #require(elements.first {
                AccessibilityTree.label(of: $0) == "Alpha.pdf" && $0.accessibilityRole?() == .button
            })
            let target = try #require(close.accessibilityFrame?())
            let tabFrame = try #require(tab.accessibilityFrame?())
            #expect(target.width >= 24 && target.height >= 24, "Close target \(target)")
            #expect(tabFrame.contains(CGPoint(x: target.midX, y: target.midY)), "Target \(target) in tab \(tabFrame)")
        }
    }
}
