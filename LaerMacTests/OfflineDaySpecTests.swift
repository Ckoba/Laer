import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// Clara's day without a network (`docs/personas.md`): she saves a course, quits, and opens Laer again offline.
@MainActor
struct OfflineDaySpecTests {
    private struct NoNetwork: ReadTransport {
        func send(_ request: ReadRequest) async throws -> ReadResponse { throw URLError(.notConnectedToInternet) }
    }

    @Test func savedCourseReadsAndOpensAfterARelaunchWithoutANetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerOffline-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func launch(_ transport: any ReadTransport, fetch: @escaping FileOpen.Fetch) async -> AppModel {
            let model = AppModel(
                site: FixtureTransport.site, transport: transport, storageRoot: root, hostedNetwork: FixtureNetwork.session,
                courseFileFetch: fetch, restoreInjectedSession: {}, retryDelay: .milliseconds(1))
            await model.startIsolatedSession(person: Person(personId: 7, fullName: "Clara Example"))
            return model
        }

        // Online: only Save course, without visiting Plans or any folder first.
        let online = await launch(FixtureTransport(searchDelay: .milliseconds(1)), fetch: FixtureFiles.fetch)
        await online.refreshCourses()
        let scope = OfflineFileScope(courseId: 12)
        let plan = try await online.prepareOfflineFiles(scope)
        #expect(!plan.files.isEmpty)
        await online.offlineFileSaves.start(plan, using: online)?.value
        #expect(!online.offlineFileSaves.incomplete.contains(scope))

        let offline = await launch(NoNetwork(), fetch: { _, _ in throw URLError(.notConnectedToInternet) })
        await offline.refreshAll()
        #expect(offline.activeCourses.contains { $0.courseId == 12 })

        await offline.loadPlans(courseId: 12)
        #expect(offline.plans[12]?.isEmpty == false)
        await offline.loadFolder(courseId: 12, folderId: nil)
        #expect(offline.resources[AppModel.folderKey(courseId: 12, folderId: nil)]?.isEmpty == false)

        await offline.offlineFileSaves.restore(courseId: 12, using: offline)
        let record = try #require(offline.offlineFileSaves.record(for: scope))
        #expect(record.isReady(with: offline.offlineFileSaves.savedCopies(for: scope, using: offline)))
        for file in plan.files {
            #expect(await offline.savedFileURL(for: file) != nil, "\(file.title)")
        }
        await online.cleanupForTesting()
        await offline.cleanupForTesting()
    }
}
