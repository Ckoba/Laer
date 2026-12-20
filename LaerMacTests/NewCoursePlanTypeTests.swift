import AppKit
import SwiftUI
import Testing
@testable import Laer

/// The Plans list's type steps in a narrow column: a title steps down only as far as its longest word (a topic's
/// whole name) needs, a word is never cut when a step fits it, wider columns keep the full scale, and a smaller
/// topic title keeps the header's height.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlanTypeTests {
    private func size(_ role: NewCoursePlanType.Role, _ title: String, room: CGFloat) -> CGFloat {
        NewCoursePlanType.size(role, title: title, weight: .semibold, tracking: role == .topic ? -0.3 : 0, room: room)
    }

    @Test func piecesBreakAtSpacesAndAfterHyphens() {
        #expect(NewCoursePlanType.pieces("Session 7 (Politics):\nThe state") == ["Session", "7", "(Politics):", "The", "state"])
        #expect(NewCoursePlanType.pieces("Exercise-class A – week 4") == ["Exercise-", "class", "A", "–", "week", "4"])
        #expect(NewCoursePlanType.pieces("  ") == [])
    }

    @Test func aWideColumnKeepsTheFullScale() {
        for room in [320.0, 480, 660] {
            #expect(size(.next, "Photosynthesis and primary production", room: room) == TypeScale.display)
            #expect(size(.plan, "Photosynthesis and primary production", room: room) == TypeScale.subheading)
            #expect(size(.topic, "Photosynthesis and productivity", room: room) == TypeScale.heading)
        }
    }

    @Test func aNarrowColumnStepsDownUntilTheLongestWordFits() {
        let title = "Photosynthesis and primary production in estuaries"
        var previous = CGFloat.infinity
        for room in stride(from: 330.0, through: 90, by: -10) {
            let chosen = size(.next, title, room: room)
            #expect(chosen <= previous, "a narrower column never takes a larger size")
            previous = chosen
            // Whenever a step fits the word, the one chosen does: the word is whole on its line.
            let word = NewCoursePlanType.need(.next, title: title, size: chosen, weight: .semibold, tracking: 0)
            let fits = NewCoursePlanType.steps(.next).contains {
                NewCoursePlanType.need(.next, title: title, size: $0, weight: .semibold, tracking: 0) + 2 <= room
            }
            if fits { #expect(word + 2 <= room, "\(room): \(chosen)") }
        }
        // Room for the word at a middle step and no more picks exactly that step.
        let middle = NewCoursePlanType.steps(.next)[2]
        let room = NewCoursePlanType.need(.next, title: title, size: middle, weight: .semibold, tracking: 0) + 2
        #expect(size(.next, title, room: room) == middle, "only as far as the word needs")
    }

    @Test func aWordThatFitsNoStepTakesTheSmallestAndNeverGoesBelow() {
        #expect(size(.next, "Photosynthesis", room: 20) == NewCoursePlanType.steps(.next).last)
        #expect(size(.plan, "Photosynthesis", room: 20) == NewCoursePlanType.steps(.plan).last)
        #expect(size(.topic, "Photosynthesis and productivity", room: 20) == NewCoursePlanType.steps(.topic).last)
    }

    @Test func theStepsKeepTheHierarchy() {
        let next = NewCoursePlanType.steps(.next), plan = NewCoursePlanType.steps(.plan), topic = NewCoursePlanType.steps(.topic)
        #expect(next.first == TypeScale.display && plan.first == TypeScale.subheading && topic.first == TypeScale.heading)
        #expect(next.last! > plan.first!, "the next plan stays larger than any plan title")
        #expect(topic.last! > TypeScale.body, "a topic stays larger than content")
        #expect(plan.last! > TypeScale.body)
        for steps in [next, plan, topic] { #expect(steps == steps.sorted(by: >)) }
    }

    @Test func aTopicTakesTheLargestStepAtWhichItsWholeNameFits() {
        let title = "Photosynthesis and productivity"
        let full = NewCoursePlanType.need(.topic, title: title, size: TypeScale.heading, weight: .semibold, tracking: -0.3)
        #expect(size(.topic, title, room: full + 2) == TypeScale.heading)
        #expect(size(.topic, title, room: full) < TypeScale.heading)
    }

    @Test func aSmallerTopicTitleKeepsTheHeadersHeight() async throws {
        let tokens = NewUITokens(scheme: .dark)
        var heights: [CGFloat: CGFloat] = [:]
        for textWidth in [CGFloat?.none, 420, 150, 100] {
            let host = NSHostingView(rootView: NewCourseTopicHeading(
                tokens: tokens, title: "Photosynthesis and productivity", range: "Nov 19 – Dec 3", past: false,
                fold: (isOpen: true, foldKey: "t1"), toggle: { _ in }, textWidth: textWidth
            ).frame(width: (textWidth ?? 600) + 60, alignment: .leading))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 200), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            heights[textWidth ?? 0] = host.fittingSize.height
        }
        let full = try #require(heights[0])
        for (width, height) in heights { #expect(height == full, "\(width): \(height) is not \(full)") }
    }
}
