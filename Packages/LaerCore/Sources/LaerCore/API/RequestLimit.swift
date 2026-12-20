import Foundation
import os

/// Whether a read is for something the person is waiting on, or work Laer does ahead of them.
/// Set it around background work with `RequestLane.$current.withValue(.background) { ... }`; child tasks inherit it.
public enum RequestLane: Sendable {
    case foreground, background

    @TaskLocal public static var current = RequestLane.foreground
}

/// Caps how many reads go to the institution's site at once, so a burst of reads (Home's plans, the launch
/// prefetch) can't draw enough throttling to pause every refresh. Waiting foreground reads always start before
/// background ones, and background reads never take more than `backgroundLimit` slots.
/// Writes pass straight through, in the order they arrive, and never wait behind reads.
public final class RequestLimitTransport: WriteTransport, Sendable {
    public static let defaultLimit = 10

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var inFlight = 0
        var backgroundInFlight = 0
        var foreground: [Waiter] = []
        var background: [Waiter] = []
    }

    public let base: any ReadTransport
    public let limit: Int
    public let backgroundLimit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(base: any ReadTransport, limit: Int = RequestLimitTransport.defaultLimit, backgroundLimit: Int? = nil) {
        self.base = base
        self.limit = max(1, limit)
        self.backgroundLimit = max(1, min(self.limit, backgroundLimit ?? self.limit / 2))
    }

    public func send(_ request: ReadRequest) async throws -> ReadResponse {
        let lane = RequestLane.current
        try await acquire(lane)
        defer { release(lane) }
        // A slot can be granted just as the read is cancelled; don't send it then.
        try Task.checkCancellation()
        return try await base.send(request)
    }

    public func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        guard let base = base as? any WriteTransport else { throw WriteError.unavailable }
        return try await base.sendWrite(request)
    }

    /// Returns holding a slot, or throws `CancellationError` holding none.
    private func acquire(_ lane: RequestLane) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let start: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if Self.canStart(lane, state, limit: limit, backgroundLimit: backgroundLimit) {
                        Self.take(lane, &state)
                        return .success(())
                    }
                    let waiter = Waiter(id: id, continuation: continuation)
                    switch lane {
                    case .foreground: state.foreground.append(waiter)
                    case .background: state.background.append(waiter)
                    }
                    return nil
                }
                if let start { continuation.resume(with: start) }
            }
        } onCancel: {
            // Only a waiter still queued is removed; one already given a slot keeps it and releases it after its read.
            let removed: Waiter? = state.withLock { state in
                if let index = state.foreground.firstIndex(where: { $0.id == id }) {
                    return state.foreground.remove(at: index)
                }
                if let index = state.background.firstIndex(where: { $0.id == id }) {
                    return state.background.remove(at: index)
                }
                return nil
            }
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Reads waiting for a slot.
    var waitingCount: Int { state.withLock { $0.foreground.count + $0.background.count } }

    private func release(_ lane: RequestLane) {
        let started: [Waiter] = state.withLock { state in
            state.inFlight -= 1
            if lane == .background { state.backgroundInFlight -= 1 }
            var started: [Waiter] = []
            while state.inFlight < limit {
                if !state.foreground.isEmpty {
                    Self.take(.foreground, &state)
                    started.append(state.foreground.removeFirst())
                } else if !state.background.isEmpty, state.backgroundInFlight < backgroundLimit {
                    Self.take(.background, &state)
                    started.append(state.background.removeFirst())
                } else {
                    break
                }
            }
            return started
        }
        for waiter in started { waiter.continuation.resume() }
    }

    private static func canStart(_ lane: RequestLane, _ state: State, limit: Int, backgroundLimit: Int) -> Bool {
        guard state.inFlight < limit else { return false }
        switch lane {
        case .foreground: return true
        case .background: return state.foreground.isEmpty && state.backgroundInFlight < backgroundLimit
        }
    }

    private static func take(_ lane: RequestLane, _ state: inout State) {
        state.inFlight += 1
        if lane == .background { state.backgroundInFlight += 1 }
    }
}
