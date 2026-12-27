import Foundation
import os

/// Whether a read is for something the person is waiting on, or work Laer does ahead of them.
/// Set it around background work with `RequestLane.$current.withValue(.background) { ... }`; child tasks inherit it.
public enum RequestLane: Sendable {
    case foreground, background

    @TaskLocal public static var current = RequestLane.foreground
    /// Lets the background work around it move to the foreground once someone waits on it.
    @TaskLocal public static var promotion: LanePromotion?

    /// Someone waits on the work around this, though background work may have started it.
    public static var isForeground: Bool { current == .foreground || promotion?.isPromoted == true }
}

/// Moves one background read, with every request it still makes, to the foreground.
public final class LanePromotion: Sendable {
    private struct State {
        var isPromoted = false
        var waiting: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func promote() {
        let waiting = state.withLock { state in
            state.isPromoted = true
            defer { state.waiting = [:] }
            return state.waiting
        }
        for move in waiting.values { move() }
    }

    var isPromoted: Bool { state.withLock(\.isPromoted) }

    /// Runs `move` at the promotion, or now when that has happened.
    func whenPromoted(_ id: UUID, _ move: @escaping @Sendable () -> Void) {
        let isPromoted = state.withLock { state in
            if !state.isPromoted { state.waiting[id] = move }
            return state.isPromoted
        }
        if isPromoted { move() }
    }

    func forget(_ id: UUID) { state.withLock { $0.waiting[id] = nil } }
}

/// Caps how many reads go to the institution's site at once, so a burst of reads (Home's plans, the launch
/// prefetch) can't draw enough throttling to pause every refresh. Waiting foreground reads always start before
/// background ones, and background reads never take more than `backgroundLimit` slots.
/// Writes pass straight through, in the order they arrive, and never wait behind reads.
public final class RequestLimitTransport: WriteTransport, Sendable {
    public static let defaultLimit = 10

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<RequestLane, any Error>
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
        let promotion = RequestLane.promotion
        let asked = RequestLane.isForeground ? RequestLane.foreground : .background
        let lane = try await acquire(asked, promotion: promotion)
        defer { release(lane) }
        // A slot can be granted just as the read is cancelled; don't send it then.
        try Task.checkCancellation()
        return try await RequestLane.$current.withValue(lane) { try await base.send(request) }
    }

    public func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        guard let base = base as? any WriteTransport else { throw WriteError.unavailable }
        return try await base.sendWrite(request)
    }

    /// Returns the lane it holds a slot in, or throws `CancellationError` holding none.
    private func acquire(_ lane: RequestLane, promotion: LanePromotion?) async throws -> RequestLane {
        let id = UUID()
        defer { promotion?.forget(id) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RequestLane, any Error>) in
                let start: Result<RequestLane, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if Self.canStart(lane, state, limit: limit, backgroundLimit: backgroundLimit) {
                        Self.take(lane, &state)
                        return .success(lane)
                    }
                    let waiter = Waiter(id: id, continuation: continuation)
                    switch lane {
                    case .foreground: state.foreground.append(waiter)
                    case .background: state.background.append(waiter)
                    }
                    return nil
                }
                if let start {
                    continuation.resume(with: start)
                } else if lane == .background {
                    promotion?.whenPromoted(id) { [weak self] in self?.moveForward(id) }
                }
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

    /// A read still queued in the background starts now, or waits with the foreground ones.
    private func moveForward(_ id: UUID) {
        let started: Waiter? = state.withLock { state in
            guard let index = state.background.firstIndex(where: { $0.id == id }) else { return nil }
            let waiter = state.background.remove(at: index)
            guard Self.canStart(.foreground, state, limit: limit, backgroundLimit: backgroundLimit) else {
                state.foreground.append(waiter)
                return nil
            }
            Self.take(.foreground, &state)
            return waiter
        }
        started?.continuation.resume(returning: .foreground)
    }

    /// Reads waiting for a slot.
    var waitingCount: Int { state.withLock { $0.foreground.count + $0.background.count } }

    private func release(_ lane: RequestLane) {
        let started: [(waiter: Waiter, lane: RequestLane)] = state.withLock { state in
            state.inFlight -= 1
            if lane == .background { state.backgroundInFlight -= 1 }
            var started: [(waiter: Waiter, lane: RequestLane)] = []
            while state.inFlight < limit {
                if !state.foreground.isEmpty {
                    Self.take(.foreground, &state)
                    started.append((state.foreground.removeFirst(), .foreground))
                } else if !state.background.isEmpty, state.backgroundInFlight < backgroundLimit {
                    Self.take(.background, &state)
                    started.append((state.background.removeFirst(), .background))
                } else {
                    break
                }
            }
            return started
        }
        for (waiter, lane) in started { waiter.continuation.resume(returning: lane) }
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
