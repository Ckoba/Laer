import LaerCore
import Testing
@testable import Laer

/// The site is asked for one link at a time and never twice for a row the pointer only rests on.
@MainActor
struct LinkLookaheadTests {
    /// Lookups finish when the spec says so.
    @MainActor private final class Site {
        var asked: [Int] = []
        var known: Set<Int> = []
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func find(_ resource: Resource) async -> Bool {
            asked.append(resource.elementId)
            await withCheckedContinuation { waiting.append($0) }
            return !Task.isCancelled
        }

        /// Ends the oldest lookup under way.
        func answer(link: Bool, for id: Int) {
            if link { known.insert(id) }
            waiting.removeFirst().resume()
        }

        /// Ends the newest one, as a quick answer after a slow one.
        func answerLast(link: Bool, for id: Int) {
            if link { known.insert(id) }
            waiting.removeLast().resume()
        }

        func waitUntilAsked(_ count: Int) async {
            while asked.count < count { await Task.yield() }
        }
    }

    private func make() -> (LinkLookahead, Site) {
        let site = Site()
        return (LinkLookahead(isNeeded: { !site.known.contains($0.elementId) }, resolver: { resource in { await site.find(resource) } }), site)
    }

    private func file(_ id: Int) -> Resource { Resource(elementId: id, elementType: "LearningToolElement", title: "File \(id).pdf", courseId: 1) }

    @Test func aRowWithNoLinkIsAskedForOnceWhileThePointerRests() async {
        let (links, site) = make()
        links.pointer(file(1), isOver: true, after: .zero)
        await site.waitUntilAsked(1)
        links.open("folder", showing: [file(2)])
        site.answer(link: false, for: 1)
        await site.waitUntilAsked(2)
        #expect(site.asked == [1, 2], "the row already tried must not be asked for again")
        links.stop()
        site.answer(link: false, for: 2)
    }

    @Test func theRowUnderThePointerGoesBeforeTheRestOfTheScreen() async {
        let (links, site) = make()
        links.open("folder", showing: [file(1), file(2), file(3)])
        await site.waitUntilAsked(1)
        links.pointer(file(3), isOver: true, after: .zero)
        await site.waitUntilAsked(2)
        #expect(site.asked == [1, 3])
        #expect(links.lookup(for: file(3)) != nil && links.lookup(for: file(1)) == nil)
        site.answer(link: false, for: 1)
        site.answer(link: true, for: 3)
        await site.waitUntilAsked(3)
        #expect(site.asked == [1, 3, 1], "the one it stopped goes next")
        links.leave("folder")
        let last = links.lookup(for: file(1))
        site.answer(link: true, for: 1)
        _ = await last?.value
        #expect(site.asked.count == 3, "leaving the place drops the rest")
    }

    @Test func aQueuedRowThatFailsUnderThePointerIsNotAskedForAgain() async {
        let (links, site) = make()
        links.open("folder", showing: [file(1), file(2), file(3)])
        await site.waitUntilAsked(1)
        links.pointer(file(3), isOver: true, after: .zero)
        await site.waitUntilAsked(2)
        site.answer(link: false, for: 1)
        site.answer(link: false, for: 3)
        await site.waitUntilAsked(3)
        site.answer(link: false, for: 1)
        await site.waitUntilAsked(4)
        let last = links.lookup(for: file(2))
        site.answer(link: false, for: 2)
        _ = await last?.value
        #expect(site.asked == [1, 3, 1, 2])
    }

    @Test func aStoppedLookupThatEndsLateLeavesItsReplacementRunning() async {
        let (links, site) = make()
        links.open("folder", showing: [file(1), file(2)])
        await site.waitUntilAsked(1)
        let stopped = links.lookup(for: file(1))
        links.pointer(file(3), isOver: true, after: .zero)
        await site.waitUntilAsked(2)
        site.answerLast(link: true, for: 3)
        await site.waitUntilAsked(3)
        site.answer(link: false, for: 1)
        _ = await stopped?.value
        #expect(links.lookup(for: file(1)) != nil, "a click on the file waits for the lookup still under way")
        #expect(site.asked == [1, 3, 1])
        links.stop()
        site.answer(link: false, for: 1)
    }
}
