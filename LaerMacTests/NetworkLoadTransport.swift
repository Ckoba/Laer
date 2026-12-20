import Foundation
import LaerCore
import os
@testable import Laer

/// Wraps a transport to see how reads overlap: how many were in flight at once, and which routes were read.
/// Reads matching `hold` wait until `releaseHeld()`, so a spec can check which reads start together without timing.
/// `delay` adds a fixed round trip to every read, for measuring the critical path at a realistic latency.
final class NetworkLoadTransport: WriteTransport, Sendable {
    private struct State {
        var inFlight = 0
        var peak = 0
        var backgroundInFlight = 0
        var backgroundPeak = 0
        var heldBackground = 0
        var routes: [String] = []
        var held: [CheckedContinuation<Void, Never>] = []
        var heldCount = 0
        var isReleased = false
    }

    private let base: any ReadTransport
    private let delay: Duration
    private let hold: @Sendable (ReadRequest) -> Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(base: any ReadTransport = FixtureTransport(), delay: Duration = .zero,
         hold: @escaping @Sendable (ReadRequest) -> Bool = { _ in false }) {
        self.base = base
        self.delay = delay
        self.hold = hold
    }

    var peakInFlight: Int { state.withLock(\.peak) }
    var routes: [String] { state.withLock(\.routes) }
    var heldCount: Int { state.withLock(\.heldCount) }
    /// The most reads in flight at once that background work started.
    var backgroundPeak: Int { state.withLock(\.backgroundPeak) }
    /// Held reads that background work started.
    var heldBackground: Int { state.withLock(\.heldBackground) }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let background = RequestLane.current == .background
        state.withLock {
            $0.inFlight += 1
            $0.peak = max($0.peak, $0.inFlight)
            if background {
                $0.backgroundInFlight += 1
                $0.backgroundPeak = max($0.backgroundPeak, $0.backgroundInFlight)
            }
            $0.routes.append(request.routeTemplate)
        }
        defer {
            state.withLock {
                $0.inFlight -= 1
                if background { $0.backgroundInFlight -= 1 }
            }
        }
        if hold(request) {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state in
                    state.heldCount += 1
                    if background { state.heldBackground += 1 }
                    if state.isReleased { return true }
                    state.held.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        return try await base.send(request)
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        guard let base = base as? any WriteTransport else { throw WriteError.unavailable }
        return try await base.sendWrite(request)
    }

    /// Lets every held read, and any later one, continue.
    func releaseHeld() {
        let held = state.withLock { state in
            state.isReleased = true
            defer { state.held.removeAll() }
            return state.held
        }
        held.forEach { $0.resume() }
    }

    /// Waits until `count` reads are held at once, or gives up after `timeout` (then the spec's check fails).
    func waitUntilHeld(_ count: Int, timeout: Duration = .seconds(10)) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while heldCount < count, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
