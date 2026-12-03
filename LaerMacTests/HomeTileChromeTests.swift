import AppKit
import Observation
import SwiftUI
import Testing
@testable import Laer

/// Entering and leaving edit mode adds the tile's outline and controls around its content; the
/// content itself stays the same view, so it never fades or flickers.
@MainActor
@Suite(.serialized)
struct HomeTileChromeTests {
    @Test func tileContentKeepsItsIdentityAcrossTheEditToggle() async throws {
        let flag = EditFlag()
        let log = AppearLog()
        let host = NSHostingView(rootView: ChromeHost(flag: flag, log: log).frame(width: 320, height: 200))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.appeared == 1)

        for editing in [true, false, true] {
            withAnimation(Motion.base) { flag.isEditing = editing }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
        }
        #expect(log.appeared == 1, "Tile content was replaced when edit mode changed")
        #expect(log.disappeared == 0, "Tile content was removed when edit mode changed")
        #expect(!window.isVisible)
    }
}

@MainActor @Observable
private final class EditFlag {
    var isEditing = false
}

@MainActor
private final class AppearLog {
    var appeared = 0
    var disappeared = 0
}

private struct ChromeHost: View {
    let flag: EditFlag
    let log: AppearLog

    var body: some View {
        HomeTileChrome(
            placement: HomeGridPlacement(item: HomeLayout.Item(block: .due), column: 0, row: 0, columnSpan: 2, rowSpan: 1),
            isEditing: flag.isEditing, isLifted: false, isResizing: false, gridColumns: 4,
            onRemove: {}, onSetSize: { _ in }, onMoveChanged: { _ in }, onResizeChanged: { _ in },
            onEnded: { _ in }, onReset: {}
        ) {
            Text("Due")
                .onAppear { log.appeared += 1 }
                .onDisappear { log.disappeared += 1 }
        }
    }
}
