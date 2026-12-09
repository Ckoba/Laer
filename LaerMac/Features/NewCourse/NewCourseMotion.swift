import SwiftUI

/// The one motion the course screens use for opening and folding a group (a Plans topic, a Resources
/// folder). It plays for a pointer click only: a keyboard toggle, a jump that opens a folded topic, and
/// Reduce Motion all change at once (docs/ui-redesign.md: keyboard actions do not animate).
enum NewCourseMotion {
    /// Strong ease-out, 150 ms: the chevron turns and what it opens or folds fades and settles in one beat.
    static let disclosure: Animation = Motion.disclosure

    #if DEBUG
    /// Lets headless specs exercise pointer-animated folds without driving the real screen.
    @MainActor static var forcePointerForTesting = false
    #endif

    /// The animation for a toggle made right now, or nil when it should not animate.
    @MainActor
    static func disclosureAnimation(reduceMotion: Bool) -> Animation? {
        #if DEBUG
        let pointer = forcePointerForTesting || NewHomeInput.isPointer
        #else
        let pointer = NewHomeInput.isPointer
        #endif
        return NewHomeInput.pointerAnimation(disclosure, pointer: pointer, reduceMotion: reduceMotion)
    }
}
