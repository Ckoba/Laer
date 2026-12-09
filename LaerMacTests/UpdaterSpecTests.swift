import Testing
@testable import Laer

@MainActor
struct UpdaterSpecTests {
    @Test func availableUpdateKeepsOnlyItsOwnReleaseNotes() {
        let updater = Updater()
        updater.found(version: "2.0", notes: "  - Open readings from Calendar.\n", format: "markdown") { _ in }
        #expect(updater.phase == .available(version: "2.0"))
        #expect(updater.releaseNotes == "- Open readings from Calendar.")

        updater.found(version: "2.1", notes: "  ", format: "plain-text") { _ in }
        #expect(updater.releaseNotes == nil)
    }

    @Test func embeddedHTMLNotesBecomeInertText() {
        let updater = Updater()
        updater.found(version: "2.0", notes: "<p>Open <b>readings</b> from Calendar.</p>", format: "html") { _ in }
        #expect(updater.releaseNotes == "Open readings from Calendar.")
    }
}
