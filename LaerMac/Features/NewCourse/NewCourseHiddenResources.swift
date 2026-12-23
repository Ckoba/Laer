import Foundation

/// The top-level Resources items the person hid in one course, by resource id (see `CoursePreference`). The items
/// come back when shown again.
enum NewCourseHiddenResources {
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
}
