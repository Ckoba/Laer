import LaerCore

/// Finds files' download links before a click needs them, so the click only fetches the bytes. One lookup runs at a
/// time, so resting on rows never floods the site: the row under the pointer first, then the files on screen in the
/// place that is open.
@MainActor
final class LinkLookahead {
    typealias Resolve = @MainActor () async -> Bool

    /// Whether a link is still worth finding: signed in, not saved, not known already.
    private let isNeeded: (Resource) -> Bool
    /// The work of finding one link, or nil when nothing can fetch it now.
    private let resolver: (Resource) -> Resolve?

    private var running: (id: Int, resource: Resource, byPointer: Bool, task: Task<Bool, Never>)?
    private var started = 0
    private var pointed: Resource?
    private var dwell: Task<Void, Never>?
    private var visible: (place: String, queue: [Resource]) = ("", [])

    init(isNeeded: @escaping (Resource) -> Bool, resolver: @escaping (Resource) -> Resolve?) {
        self.isNeeded = isNeeded
        self.resolver = resolver
    }

    /// The pointer came to rest on a file's row, or left it. A row it only passes over is not looked up.
    func pointer(_ resource: Resource, isOver: Bool, after pause: Duration = .milliseconds(50)) {
        guard isOver else {
            if pointed?.id == resource.id {
                pointed = nil
                dwell?.cancel()
            }
            return
        }
        pointed = resource
        dwell?.cancel()
        guard isNeeded(resource) else { return }
        dwell = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard let self, !Task.isCancelled, isNeeded(resource) else { return }
            // The row under the pointer goes before the rest of the screen.
            if let running, !running.byPointer, running.resource.id != resource.id {
                running.task.cancel()
                self.running = nil
                visible.queue.insert(running.resource, at: 0)
            }
            lookUp(resource, byPointer: true)
        }
    }

    /// A folder or lesson opened: its first files are looked up one after another. Leaving the place drops the rest.
    func open(_ place: String, showing resources: [Resource]) {
        visible = (place, Array(resources.filter(isNeeded).prefix(8)))
        next()
    }

    func leave(_ place: String) {
        if visible.place == place { visible = ("", []) }
    }

    func stop() {
        visible = ("", [])
        pointed = nil
        dwell?.cancel()
        running?.task.cancel()
        running = nil
    }

    /// The lookup under way for this file, for a click to wait on instead of starting its own.
    func lookup(for resource: Resource) -> Task<Bool, Never>? {
        running.flatMap { $0.resource.id == resource.id ? $0.task : nil }
    }

    private func lookUp(_ resource: Resource, byPointer: Bool) {
        guard running == nil, isNeeded(resource), let resolve = resolver(resource) else { return }
        // Tried once, a file with no link to find is left alone until the pointer comes back to it.
        visible.queue.removeAll { $0.id == resource.id }
        started += 1
        let id = started
        let task = Task { [weak self] in
            let finished = await resolve()
            // A lookup that was stopped may end after another began, even one for the same file.
            guard let self, running?.id == id else { return finished }
            running = nil
            if pointed?.id == resource.id {
                pointed = nil
                dwell?.cancel()
            }
            next()
            return finished
        }
        running = (id, resource, byPointer, task)
    }

    private func next() {
        guard running == nil else { return }
        if let pointed, isNeeded(pointed) {
            lookUp(pointed, byPointer: true)
            return
        }
        while running == nil, !visible.queue.isEmpty {
            lookUp(visible.queue.removeFirst(), byPointer: false)
        }
    }
}
