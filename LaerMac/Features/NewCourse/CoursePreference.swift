import Foundation

/// What a person keeps about one course on this Mac alone; nothing of it is written to the site. Each account has its
/// own, also when a classmate signs in on the same Mac.
enum CoursePreference: String, CaseIterable {
    case pinnedPlans = "coursePinnedPlans"
    case donePlans = "courseDonePlans"
    case hiddenResources = "courseHiddenResources"
    case foldedTopics = "courseCollapsedTopics"

    /// A key without dots, so `@AppStorage` observes it directly.
    func key(courseId: Int, account: String?) -> String { "\(rawValue)\(account ?? "")-\(courseId)" }

    /// Up to version 0.1.9 the keys named only the course. What was kept then goes to the account now signed in; ask
    /// only when it is the one account this Mac has known, or a classmate would be given another's pins.
    static func adopt(for account: String, in defaults: UserDefaults) {
        for old in defaults.dictionaryRepresentation().keys {
            guard let preference = allCases.first(where: { old.hasPrefix($0.rawValue) }) else { continue }
            let course = old.dropFirst(preference.rawValue.count)
            guard course.allSatisfy(\.isNumber), let courseId = Int(course) else { continue }
            let key = preference.key(courseId: courseId, account: account)
            if defaults.object(forKey: key) == nil { defaults.set(defaults.object(forKey: old), forKey: key) }
            defaults.removeObject(forKey: old)
        }
    }
}
