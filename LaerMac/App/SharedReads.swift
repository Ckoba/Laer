import LaerCore

/// Reads that several callers want at once, by what they read. The first caller does it; the others wait for its answer.
@MainActor
final class SharedReads<Key: Hashable> {
    /// Each read under way is known by its own promotion, so one that was given up on ends nothing for a later one.
    private var underWay: [Key: LanePromotion] = [:]
    private(set) var waiters: [Key: [CheckedContinuation<Bool, Never>]] = [:]

    func isUnderWay(_ key: Key) -> Bool { underWay[key] != nil }

    /// The returned promotion moves the read to the foreground, once someone looking at the screen waits for it.
    func begin(_ keys: some Sequence<Key>) -> LanePromotion {
        let promotion = LanePromotion()
        for key in keys { underWay[key] = promotion }
        return promotion
    }

    /// `givenUp` are the reads that were cancelled along with whoever asked for them.
    func end(_ promotion: LanePromotion, givenUp: Set<Key> = []) {
        end({ $0 === promotion }, isFinished: { !givenUp.contains($0) })
    }

    /// Whoever waits goes on without an answer.
    func endAll() { end({ _ in true }, isFinished: { _ in false }) }

    private func end(_ isEnded: (LanePromotion) -> Bool, isFinished: (Key) -> Bool) {
        for (key, promotion) in underWay where isEnded(promotion) {
            underWay[key] = nil
            let finished = isFinished(key)
            waiters.removeValue(forKey: key)?.forEach { $0.resume(returning: finished) }
        }
    }

    /// Waits for a read of `key` that is under way. True when it finished, whatever it brought, so it did for this
    /// caller too. False when there was none, or it was given up.
    func join(_ key: Key) async -> Bool {
        while !Task.isCancelled, let promotion = underWay[key] {
            if RequestLane.isForeground { promotion.promote() }
            if await withCheckedContinuation({ waiters[key, default: []].append($0) }) { return true }
        }
        return false
    }
}
