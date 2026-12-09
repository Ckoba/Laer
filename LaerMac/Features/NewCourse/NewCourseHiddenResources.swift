import Foundation

/// The top-level Resources items the person hid in one course, by resource id. Kept on this Mac only;
/// hiding writes nothing to the site and the items come back when shown again.
enum NewCourseHiddenResources {
    /// A key without dots, so `@AppStorage` observes it directly.
    static func key(courseId: Int) -> String { "courseHiddenResources\(courseId)" }

    static func decode(_ stored: String) -> Set<String> {
        Set(stored.split(separator: ",").map(String.init))
    }

    static func encode(_ ids: Set<String>) -> String { ids.sorted().joined(separator: ",") }

    static func hiding(_ id: String, in stored: String) -> String {
        encode(decode(stored).union([id]))
    }

    static func showing(_ id: String, in stored: String) -> String {
        encode(decode(stored).subtracting([id]))
    }

    static func ids(courseId: Int, defaults: UserDefaults = .standard) -> Set<String> {
        decode(defaults.string(forKey: key(courseId: courseId)) ?? "")
    }
}
