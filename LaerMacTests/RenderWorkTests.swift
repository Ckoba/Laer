import Foundation
import LaerCore
import Observation
import os
import Testing
@testable import Laer

@MainActor
struct RenderWorkTests {
    @Test func fileStateChangesOnlyInvalidateMatchingRows() {
        let values = FileValues<AppModel.DownloadState>()
        let changed = OSAllocatedUnfairLock(initialState: Set<String>())
        for key in ["reading", "notes"] {
            withObservationTracking {
                #expect(values[key] == nil)
            } onChange: {
                changed.withLock { _ = $0.insert(key) }
            }
        }

        values["reading"] = .downloading
        #expect(changed.withLock { $0 } == ["reading"])
        #expect(values["reading"] == .downloading)

        values["notes"] = .websiteOnly
        #expect(changed.withLock { $0 } == ["reading", "notes"])
        #expect(values.values.contains(.downloading))
        #expect(values.values.contains(.websiteOnly))
    }

    @Test func transcriptMergesAndPlacesOverlappingHistory() throws {
        let decoder = JSONDecoder()
        let embedded = try decoder.decode([InstantMessage].self, from: Data("""
            [{"MessageId":3,"CreatedBy":7},{"MessageId":2,"CreatedBy":7}]
            """.utf8))
        let fetched = try decoder.decode([InstantMessage].self, from: Data("""
            [{"MessageId":2,"CreatedBy":7,"Text":"Edited"},{"MessageId":1,"CreatedBy":6}]
            """.utf8))
        let history = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
        let placements = MessagePlacement.transcript(embedded: embedded, history: history, me: 7)

        #expect(placements.map(\.id) == [1, 2, 3])
        #expect(placements.map(\.isMine) == [false, true, true])
        #expect(placements.map(\.startsGroup) == [true, true, false])
        #expect(placements[1].message.text == "Edited")
    }

    @Test func richTextKeyRetainsSHA256HexFormat() {
        #expect(RichTextCache.key(for: "abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
