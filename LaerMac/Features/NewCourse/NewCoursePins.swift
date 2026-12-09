import Foundation

/// Which plans the person pinned in one course. Kept on this Mac only; pinning writes nothing to the site.
enum NewCoursePins {
    /// A key without dots, so `@AppStorage` observes it directly.
    static func key(courseId: Int) -> String { "coursePinnedPlans\(courseId)" }

    static func decode(_ stored: String) -> Set<Int> {
        Set(stored.split(separator: ",").compactMap { Int($0) })
    }

    static func encode(_ pins: Set<Int>) -> String {
        pins.sorted().map(String.init).joined(separator: ",")
    }

    /// The stored pins with `id` pinned, or unpinned when it was. Every pin and unpin writes this through the
    /// course's `@AppStorage`, so it lands in the store the list reads.
    static func toggling(_ id: Int, in stored: String) -> String {
        var pins = decode(stored)
        if !pins.insert(id).inserted { pins.remove(id) }
        return encode(pins)
    }
}
