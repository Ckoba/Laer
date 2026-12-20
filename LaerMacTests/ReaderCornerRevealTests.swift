import Testing
@testable import Laer

/// The corner button stands in for hidden reader controls, and only while the pointer is in the corner.
struct ReaderCornerRevealTests {
    @Test(arguments: [
        // (controls shown, focused, shows while hovering)
        (true, false, false),
        (false, false, true),
        (true, true, true),
        (false, true, true),
    ])
    func showsOnlyForHiddenControlsOrFocusWhileHovering(controlsShown: Bool, focused: Bool, shows: Bool) {
        #expect(ReaderCornerReveal.isVisible(controlsShown: controlsShown, focused: focused, hovering: true) == shows)
        #expect(!ReaderCornerReveal.isVisible(controlsShown: controlsShown, focused: focused, hovering: false))
    }
}
