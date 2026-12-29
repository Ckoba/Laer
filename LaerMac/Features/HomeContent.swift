import LaerCore

/// What Home's lists share.
@MainActor
enum HomeContent {
    /// Until Home's first load has run, a collection nothing has read yet is still loading.
    static func displayState(_ state: CollectionState, hasLoaded: Bool) -> CollectionState {
        guard !hasLoaded, state.lastSuccess == nil, state.phase == .idle else { return state }
        return CollectionState(phase: .loading)
    }
}
