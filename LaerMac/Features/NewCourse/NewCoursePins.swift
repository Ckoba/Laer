import Foundation

/// Which plans the person pinned, and which they marked done, in one course (see `CoursePreference`).
enum NewCoursePins {
    static func decode(_ stored: String) -> Set<Int> {
        Set(stored.split(separator: ",").compactMap { Int($0) })
    }

    static func encode(_ pins: Set<Int>) -> String {
        pins.sorted().map(String.init).joined(separator: ",")
    }

    /// The stored pins with `id` pinned, or unpinned when it was, and likewise for done. Every change writes this through the
    /// course's `@AppStorage`, so it lands in the store the list reads.
    static func toggling(_ id: Int, in stored: String) -> String {
        var pins = decode(stored)
        if !pins.insert(id).inserted { pins.remove(id) }
        return encode(pins)
    }
}
