import Foundation
import FoundationModels
import LaerCore
import Testing
@testable import Laer

/// What a brief makes of a reading's encoding and of the model's errors, without the model.
struct OnDeviceBriefSpecTests {
    @Test(arguments: [String.Encoding.utf8, .windowsCP1252, .utf16])
    func aTextReadingIsReadInItsOwnEncoding(encoding: String.Encoding) throws {
        let text = "Læs om “kystens” økologi"
        let file = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).txt")
        try #require(text.data(using: encoding)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(ReadingExtractor.text(of: file) == text)
    }

    #if compiler(>=6.4)
    private static let chunk = ReadingChunk(title: "Reading", index: 0, text: String(repeating: "A sentence of a reading. ", count: 40))

    private static let digest = ChunkDigest(summary: "Half", keyPoints: ["Point"], concepts: [])

    @available(macOS 27, *)
    private static var passingErrors: [any Error] {
        [
            LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")),
            LanguageModelError.timeout(.init(debugDescription: "")),
            LanguageModelSession.Error.concurrentRequests,
            SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")),
            CancellationError(),
        ]
    }

    /// A brief is saved for good once written, so an error that passes must stop it, not leave a passage out.
    @available(macOS 27, *)
    @Test func aPassingErrorStopsTheBrief() async {
        for error in Self.passingErrors {
            let writer = OnDeviceBriefWriter(language: "en", notes: { _ in throw error })
            await #expect(throws: (any Error).self, "\(error)") { try await writer.digest(Self.chunk) }
        }
    }

    /// Nor may it leave out the questions, or what combining the notes would have kept.
    @available(macOS 27, *)
    @Test func aPassingErrorAfterTheNotesStopsTheBriefToo() async {
        for error in Self.passingErrors {
            let writer = OnDeviceBriefWriter(language: "en", combined: { throw error }, written: { throw error })
            await #expect(throws: (any Error).self, "\(error)") { try await writer.combine([Self.digest, Self.digest]) }
            await #expect(throws: (any Error).self, "\(error)") { try await writer.brief(from: [Self.digest], lectureTitle: nil) }
        }
    }

    /// What the model declines to write from the notes would be declined again, so the notes themselves are shown.
    @available(macOS 27, *)
    @Test func notesTheModelDeclinesToWriteFromAreShown() async throws {
        let error = LanguageModelError.guardrailViolation(.init(debugDescription: ""))
        let writer = OnDeviceBriefWriter(language: "en", combined: { throw error }, written: { throw error })
        #expect(try await writer.combine([Self.digest, Self.digest]).summary.contains("Half"))
        let brief = try await writer.brief(from: [Self.digest], lectureTitle: nil)
        #expect(!brief.summary.isEmpty && brief.keyQuestions.isEmpty)
    }

    @available(macOS 27, *)
    @Test func aPassageTheModelDeclinesIsLeftOut() async throws {
        let errors: [any Error] = [
            LanguageModelError.guardrailViolation(.init(debugDescription: "")),
            LanguageModelError.refusal(.init(explanation: "", debugDescription: "")),
            LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: .danish, debugDescription: "")),
        ]
        for error in errors {
            let writer = OnDeviceBriefWriter(language: "en", notes: { _ in throw error })
            #expect(try await writer.digest(Self.chunk).isEmpty, "\(error)")
        }
    }

    /// macOS 27 reports an overfull request with a new error.
    @available(macOS 27, *)
    @Test func aPassageTooLongForTheModelIsHalved() async throws {
        let writer = OnDeviceBriefWriter(language: "en", notes: { chunk in
            guard chunk.text.count < Self.chunk.text.count else {
                throw LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: ""))
            }
            return ChunkNotesOutput(summary: "Half", keyPoints: [], concepts: [])
        })
        #expect(try await writer.digest(Self.chunk).count >= 2)
    }

    /// Readings the model was too busy for are tried again when Laer next looks for briefs to write; ones it could not
    /// make sense of are not.
    @available(macOS 27, *)
    @MainActor @Test(arguments: [true, false]) func aBriefIsTriedAgainAfterABusyModel(isBusy: Bool) async throws {
        try await withTestModel { model in
            let plan = CoursePlanFixture.plan(7, "Coasts", files: ["Dunes.pdf", "Tides.pdf", "Syllabus.pdf"])
            let reading = Resource(planElement: try #require(plan.elements?.last), courseId: 11)
            await model.files.download(reading)
            try #require(model.files.saved[reading.id] != nil)
            let briefs = model.briefs
            briefs.isEnabled = true
            defer { briefs.isEnabled = false }
            var tries = 0
            briefs.write = {
                tries += 1
                if tries == 1 { throw isBusy ? LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")) : OnDeviceBriefError.nothingUsable }
                return BriefDraft(summary: "Coasts move.", keyQuestions: [], concepts: [])
            }
            for _ in 0..<3 {
                model.scheduleBrief(for: plan, courseId: 11)
                await briefs.worker?.value
            }
            #expect(tries == (isBusy ? 2 : 1), "A finished brief is not written again either")
            #expect((briefs.generated[plan.planId] != nil) == isBusy)
        }
    }
    #endif
}
