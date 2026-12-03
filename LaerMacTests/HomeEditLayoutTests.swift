import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// Entering edit mode draws outlines around Home's tiles without moving any of them.
@MainActor
@Suite(.serialized)
struct HomeEditLayoutTests {
    private static func item(_ block: HomeBlock, _ size: HomeTileSize, column: Int, row: Int) -> HomeLayout.Item {
        var item = HomeLayout.Item(block: block, size: size)
        item.positions["4"] = HomeGridCell(column: column, row: row)
        return item
    }

    /// Schedule on the right of the first row, nothing in the second, Next lectures in the third:
    /// the empty row is closed up out of edit mode and must stay closed in it.
    private static let layoutWithEmptyRow = HomeLayout(items: [
        item(.due, .s2x1, column: 0, row: 0),
        item(.schedule, .s2x1, column: 2, row: 0),
        item(.plans, .s2x1, column: 0, row: 2),
        item(.updates, .s2x1, column: 2, row: 3),
    ])

    /// Updates first, above Due: with no recent updates it must hold its place in both modes.
    private static let layoutUpdatesFirst = HomeLayout(items: [
        item(.updates, .s2x2, column: 0, row: 0),
        item(.due, .s2x1, column: 0, row: 2),
        item(.schedule, .s2x1, column: 2, row: 0),
        item(.plans, .s2x1, column: 2, row: 2),
    ])

    @Test(arguments: [false, true])
    func editModeKeepsEveryTileWhereItIs(withoutUpdates: Bool) async throws {
        let model = await AppModel.forTesting(transport: withoutUpdates ? NoUpdates() : nil)
        let layout = withoutUpdates ? Self.layoutUpdatesFirst : Self.layoutWithEmptyRow
        do {
            await model.refreshAll()
            let normal = try await tileFrames(model: model, layout: layout, editing: false)
            let editing = try await tileFrames(model: model, layout: layout, editing: true)
            #expect(normal.keys.contains(.plans))
            #expect(normal.keys.contains(.due))
            #expect(normal.keys.contains(.updates), "A placed tile shows even when it has nothing to show")
            #expect(Set(normal.keys) == Set(editing.keys))
            for (block, frame) in normal {
                let edited = try #require(editing[block])
                #expect(
                    abs(edited.minX - frame.minX) < 0.5 && abs(edited.minY - frame.minY) < 0.5
                        && abs(edited.width - frame.width) < 0.5 && abs(edited.height - frame.height) < 0.5,
                    "\(block.rawValue): \(frame) out of edit mode, \(edited) in it"
                )
            }
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// While a tile is held, rows keep their height, a closed row stays closed unless a tile is
    /// pushed into it, and resizing counts the rows the tile's bottom edge reaches.
    @Test func heldRowsStayPutAndCountRealHeights() {
        var rows = HomeGridRows()
        rows.append(height: 200, gap: 32)
        rows.append(height: 0, gap: 0)
        rows.append(height: 120, gap: 32)
        rows.append(height: 152, gap: 32)

        let placement = { (block: HomeBlock, row: Int) in
            HomeGridPlacement(item: HomeLayout.Item(block: block), column: 0, row: row, columnSpan: 2, rowSpan: 1)
        }
        let unchanged = rows.holding([placement(.due, 0), placement(.plans, 2)], gap: 32, dropRowHeight: 152)
        #expect(unchanged == rows)

        let pushed = rows.holding([placement(.due, 0), placement(.plans, 1), placement(.schedule, 4)], gap: 32, dropRowHeight: 152)
        #expect(pushed.heights == [200, 152, 120, 152, 152])
        #expect(pushed.top(of: 2) == CGFloat(200 + 32 + 152 + 32))

        #expect(rows.rowsReached(from: 0, height: 200, fallback: 152) == 1)
        // The closed row is skipped: the second row reached is the 120 pt one.
        #expect(rows.rowsReached(from: 0, height: 200 + 32 + 60, fallback: 152) == 1.5)
        #expect(rows.rowsReached(from: 3, height: 152 + 32 + 76, fallback: 152) == 1.5)
    }

    /// A two-row tile dragged next to a one-row tile, above a row Home closes up: every row the
    /// held tile can land in is drawn where the pointer finds it.
    @Test func heldTileSnapsToTheRowsAsDrawn() {
        func item(_ block: HomeBlock, _ size: HomeTileSize, column: Int, row: Int) -> HomeLayout.Item {
            var item = HomeLayout.Item(block: block, size: size)
            item.positions["4"] = HomeGridCell(column: column, row: row)
            return item
        }
        let visible = [item(.due, .s2x1, column: 0, row: 0), item(.plans, .s2x2, column: 0, row: 2)]
        var placed = HomeGridRows()
        placed.append(height: 100, gap: 32)
        placed.append(height: 0, gap: 0)
        placed.append(height: 150, gap: 32)
        placed.append(height: 150, gap: 32)

        let (start, rows) = HomeGridRows.lifting(visible, columns: 4, placed: placed, dropRowHeight: 152, gap: 32)
        // Out of edit mode and when picked up, the tiles stand in the same place.
        let shown = HomeLayout.arrange(start, columns: 4)
        for p in shown {
            let before = HomeLayout.arrange(visible, columns: 4).first { $0.item.block == p.item.block }!
            #expect(rows.top(of: p.row) == placed.top(of: before.row))
        }
        for target in [HomeGridCell(column: 2, row: 0), HomeGridCell(column: 0, row: 0), HomeGridCell(column: 2, row: 1)] {
            let preview = HomeLayout.placing(.plans, at: target, size: nil, in: start, columns: 4)
            let drawn = rows.holding(HomeLayout.arrange(preview, columns: 4), gap: 32, dropRowHeight: 152)
            for r in 0..<rows.count where rows.isOpen(r) {
                #expect(drawn.top(of: r) == rows.top(of: r), "row \(r) with Next lectures at \(target)")
                #expect(rows.nearestOpenRow(to: drawn.top(of: r)) == r)
            }
        }
    }

    /// The second row of a two-row tile can measure zero when a taller neighbour sets the first:
    /// a small drag on its corner keeps it two rows.
    @Test func resizeCountsAZeroHeightRowItCovers() {
        var rows = HomeGridRows()
        rows.append(height: 200, gap: 32)
        rows.append(height: 0, gap: 32)
        let reached = rows.rowsReached(from: 0, height: 200 + 32 + 5, fallback: 152)
        #expect(HomeBlock.plans.snapSize(targetColumns: 2, targetRows: reached, maxColumns: 4) == .s2x2)
    }

    private func tileFrames(model: AppModel, layout: HomeLayout, editing: Bool) async throws -> [HomeBlock: CGRect] {
        let frames = FrameLog()
        let observer = HomeTileFrameObserver { block, frame in frames.value[block] = frame }
        let size = CGSize(width: 1_000, height: 1_400)
        let host = NSHostingView(rootView:
            HomeView(layout: layout, isEditing: editing)
                .environment(model)
                .environment(model.navigation)
                .environment(\.homeTileFrameProbe, observer)
                .transaction { $0.disablesAnimations = true }
                .frame(width: size.width, height: size.height)
        )
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        window.setContentSize(size)
        // Home's own loads update its content; wait until the tiles stop moving.
        var last: [HomeBlock: CGRect] = [:]
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            if !frames.value.isEmpty, frames.value == last { break }
            last = frames.value
        }
        #expect(!window.isVisible)
        return frames.value
    }
}

@MainActor
private final class FrameLog {
    var value: [HomeBlock: CGRect] = [:]
}

/// The fixture account with no course updates.
private struct NoUpdates: ReadTransport {
    func send(_ request: ReadRequest) async throws -> ReadResponse {
        guard request.routeTemplate == "courses/{id}/stream/v1" else { return try await FixtureTransport().send(request) }
        return ReadResponse(status: 200, contentType: "application/json", body: Data(FixtureResponses.page("", count: 0).utf8))
    }
}
