import Foundation
import os
import Testing
@testable import LaerCore

/// Holds every read until the test lets it answer, recording which reads reached the site and in what order.
private final class HeldSite: WriteTransport, Sendable {
    private struct State {
        var started: [String] = []
        var inFlight = 0
        var peak = 0
        var held: [String: CheckedContinuation<Void, Never>] = [:]
        var writes = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var started: [String] { state.withLock(\.started) }
    var peak: Int { state.withLock(\.peak) }
    var writes: Int { state.withLock(\.writes) }
    /// Reads at the site still waiting for an answer, in the order they arrived.
    var held: [String] { state.withLock { state in state.started.filter { state.held[$0] != nil } } }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        await withCheckedContinuation { continuation in
            state.withLock {
                $0.started.append(request.path)
                $0.inFlight += 1
                $0.peak = max($0.peak, $0.inFlight)
                $0.held[request.path] = continuation
            }
        }
        state.withLock { $0.inFlight -= 1 }
        return ReadResponse(status: 200, contentType: "application/json", body: Data("{}".utf8))
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        state.withLock { $0.writes += 1 }
        return ReadResponse(status: 200, contentType: "application/json", body: Data())
    }

    func answer(_ path: String) {
        state.withLock { $0.held.removeValue(forKey: path) }?.resume()
    }

    func waitUntil(_ condition: @escaping @Sendable () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }
}

private func read(_ path: String, through limit: RequestLimitTransport, lane: RequestLane) -> Task<Void, any Error> {
    Task {
        try await RequestLane.$current.withValue(lane) {
            _ = try await limit.send(ReadRequest(path: path, routeTemplate: "test"))
        }
    }
}

struct RequestLimitTests {
    /// Reads the person waits on start before prefetching; prefetching never fills the cap; writes never wait.
    @Test func capsReadsStartsForegroundFirstAndLetsWritesThrough() async throws {
        let site = HeldSite()
        let limit = RequestLimitTransport(base: site, limit: 4, backgroundLimit: 2)
        let background = (1...4).map { read("/b\($0)", through: limit, lane: .background) }
        await site.waitUntil { site.started.count == 2 && limit.waitingCount == 2 }
        let foreground = (1...4).map { read("/f\($0)", through: limit, lane: .foreground) }
        await site.waitUntil { site.started.count == 4 && limit.waitingCount == 4 }
        #expect(site.started.suffix(2).allSatisfy { $0.hasPrefix("/f") })

        _ = try await limit.sendWrite(WriteRequest(method: .post, path: "/w", routeTemplate: "test"))
        #expect(site.writes == 1)

        // Each freed slot goes to a waiting foreground read before any background one.
        let firstBackground = site.started.filter { $0.hasPrefix("/b") }
        for (index, path) in firstBackground.enumerated() {
            site.answer(path)
            await site.waitUntil { site.started.count == 5 + index }
            #expect(site.started.last?.hasPrefix("/f") == true)
        }
        // With no foreground read waiting, background reads take the freed slots again.
        while site.started.count < 8 {
            let count = site.started.count
            site.answer(try #require(site.held.first { $0.hasPrefix("/f") }))
            await site.waitUntil { site.started.count > count }
        }
        #expect(site.started.suffix(2).allSatisfy { $0.hasPrefix("/b") })
        for path in site.started { site.answer(path) }
        for task in background + foreground { try await task.value }
        #expect(site.peak == 4)
        #expect(site.started.count == 8)
    }

    /// A read cancelled while waiting never reaches the site and leaves the slot count as it was.
    @Test func cancelledWaiterTakesNoSlot() async throws {
        let site = HeldSite()
        let limit = RequestLimitTransport(base: site, limit: 1)
        let first = read("/a", through: limit, lane: .foreground)
        await site.waitUntil { site.started == ["/a"] }
        let cancelled = read("/b", through: limit, lane: .foreground)
        await site.waitUntil { limit.waitingCount == 1 }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(limit.waitingCount == 0)

        site.answer("/a")
        try await first.value
        let next = read("/c", through: limit, lane: .foreground)
        await site.waitUntil { site.started == ["/a", "/c"] }
        #expect(site.started == ["/a", "/c"])
        site.answer("/c")
        try await next.value
    }
}
