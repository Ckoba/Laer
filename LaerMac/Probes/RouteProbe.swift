#if DEBUG
import Foundation
import LaerCore
import OSLog

/// Debug-only feasibility checks. The report holds route templates, statuses, key names and
/// value types. It never holds values from the account, so it is safe to read while developing.
/// It still describes a real account, and git ignores it.
@MainActor
final class RouteProbe {
    struct Entry: Codable {
        var gate: String
        var check: String
        var outcome: String
        var detail: String?
    }

    private let session: WebSession
    private let log = Logger(subsystem: "app.laer.Laer", category: "probe")
    private var entries: [Entry] = []
    private var shapes: [String: String] = [:]

    init(session: WebSession) {
        self.session = session
    }

    private func add(_ gate: String, _ check: String, outcome: String, detail: String? = nil) {
        entries.append(Entry(gate: gate, check: check, outcome: outcome, detail: detail))
        log.info("\(gate, privacy: .public) \(check, privacy: .public) \(outcome, privacy: .public)")
    }

    private func category(_ error: Error) -> String {
        if let error = error as? APIError { return String(describing: error) }
        return "other: \(type(of: error))"
    }

    /// Shapes for the remaining screens. Key names and types only.
    func runShapes(transport: BearerTransport) async {
        let client = ItslearningClient(transport: transport)
        var routes = [
            "/restapi/personal/courses/cards/starred/v1", "/restapi/personal/instantmessages/recipients/v1",
            "/restapi/personal/instantmessages/messagethreads/suggestions/v1", "/restapi/personal/instantmessages/suggestions/v1",
            "/restapi/personal/instantmessages/recipients/search/v1?searchText=a", "/restapi/personal/yourfiles/courses/v1",
            "/restapi/personal/yourfiles/attachments/v1", "/restapi/personal/planner/plansinfo/v1",
            "/restapi/personal/person/sitelinks/v1", "/restapi/personal/person/features/v1",
        ]
        let tasks = (try? await client.tasks().items) ?? []
        var kinds: [String: Int] = [:]
        tasks.forEach { kinds[$0.elementType ?? "none", default: 0] += 1 }
        add("O", "task element types", outcome: kinds.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "))
        for type in Set(tasks.compactMap(\.elementType)) {
            if let id = tasks.first(where: { $0.elementType == type })?.elementId {
                routes.append("/restapi/personal/assignments/\(id)/v1")
                routes.append("/restapi/personal/elements/folders/\(id)/v1")
            }
        }
        if let id = try? await firstThreadId(transport: transport) {
            routes.append("/restapi/personal/instantmessages/messagethreads/\(id)/messages/v3")
            routes.append("/restapi/personal/instantmessages/messagethreads/\(id)/v3")
        }
        for route in routes {
            let template = route.replacingOccurrences(of: #"/\d+(?=/|$)"#, with: "/{id}", options: .regularExpression)
            let parts = route.split(separator: "?", maxSplits: 1).map(String.init)
            var components = URLComponents()
            components.query = parts.count > 1 ? parts[1] : nil
            do {
                let response = try await transport.send(ReadRequest(path: parts[0], query: components.queryItems ?? [], routeTemplate: template))
                shapes[template + " #\(shapes.count)"] = "status \(response.status)\n" + (ShapeReport.describe(json: response.body) ?? "(not JSON)")
                add("S", template, outcome: "\(response.status)")
            } catch {
                add("S", template, outcome: "fail", detail: category(error))
            }
        }
        add("S", "finished", outcome: "yes")
        await write()
    }

    private func firstThreadId(transport: BearerTransport) async throws -> Int? {
        let response = try await transport.send(ReadRequest(path: "/restapi/personal/instantmessages/messagethreads/v4", query: [URLQueryItem(name: "PageSize", value: "1")], routeTemplate: "threads"))
        guard let json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let threads = json["Threads"] as? [String: Any],
              let items = threads["EntityArray"] as? [[String: Any]] else { return nil }
        return items.first?["InstantMessageThreadId"] as? Int
    }

    /// Diagnostic GETs for the activity opened by the owner. Responses are reduced to shapes here.
    nonisolated static func activityShapes(elementId: Int, transport: any ReadTransport) async throws -> [String: String] {
        let routes = [
            "courses/resources/{id}/v1",
            "pages/{id}/v1",
            "assignments/{id}/v1",
            "element/embedded/{id}/v1",
            "element/embedded/{id}/content/v1",
            "element/embedded/{id}/tasks/status/v1",
        ]
        var shapes: [String: String] = [:]
        for route in routes {
            try Task.checkCancellation()
            let path = "/restapi/personal/" + route.replacingOccurrences(of: "{id}", with: String(elementId))
            do {
                let response = try await transport.send(ReadRequest(path: path, routeTemplate: route))
                let shape = ShapeReport.describe(json: response.body, includeEnumValues: false) ?? "(not JSON)"
                shapes[route] = "status \(response.status)\n" + shape
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                shapes[route] = "request failed"
            }
        }
        return shapes
    }

    /// Checks the exact CustomActivity opened in Files, without retaining any response values.
    func runCustomActivity(_ resource: Resource, using model: AppModel) async {
        let account = CollectionSession(model)
        let elementId = resource.elementId
        if let transport = model.makeTransport(), let json = try? await model.fetch(key: "activity-shapes-\(elementId)", { _ in
            try await Self.activityShapes(elementId: elementId, transport: transport)
        }) {
            shapes.merge(json) { _, new in new }
        }
        let site = session.site.baseURL
        for request in ActivityRoutes.overviewRequests(for: resource, site: site) {
            guard account.isCurrent(model), session === model.webSession else { return }
            do {
                let response = try await session.read(request)
                let accepted = ActivityRoutes.acceptsHTML(response, for: request, site: site)
                let shape = ActivityContent.diagnosticShape(in: response.body) ?? "(no HTML shape)"
                let recognized = accepted && ActivityContent.body(in: response.body) != nil
                shapes[request.routeTemplate] = "status \(response.status)\n\(shape)\nreader recognized body: \(recognized)"
            } catch {
                shapes[request.routeTemplate] = "request failed"
            }
        }
        guard account.isCurrent(model), session === model.webSession else { return }
        add("activity", "finished", outcome: "yes")
        await write(fileName: "probe-report-activity.json")
    }

    /// Checks whether the assignment response or page exposes a route for the clicked file.
    func runAssignmentAttachment(_ file: AssignmentFile, elementId: Int, page: URL) async {
        let origin = session.site.baseURL
        guard ItslearningHosts.sameOrigin(page, origin),
              let parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return }

        let route = "assignments/{id}/v1"
        let api = ReadRequest(path: "/restapi/personal/assignments/\(elementId)/v1", routeTemplate: route)
        if let response = try? await session.read(api) {
            let shape = ShapeReport.describe(json: response.body, includeEnumValues: false) ?? "(not JSON)"
            shapes[route] = "status \(response.status)\n\(shape)"
        } else {
            add("assignment attachment", route, outcome: "request failed")
        }

        let request = ReadRequest(path: parts.path, query: parts.queryItems ?? [], routeTemplate: "assignment page", accept: .page)
        if let response = try? await session.read(request) {
            let html = String(decoding: response.body, as: UTF8.self)
            let matches = html.matches(of: #/(?i)href\s*=\s*["']([^"']+)["']/#)
            let candidates = matches.compactMap { match -> URL? in
                let href = String(match.output.1).replacingOccurrences(of: "&amp;", with: "&")
                guard let url = URL(string: href, relativeTo: response.finalURL ?? page)?.absoluteURL,
                      ItslearningHosts.isHostedFile(url, site: origin),
                      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      query.contains(where: { $0.name.lowercased() == "fileid" && Int($0.value ?? "") == file.fileId })
                else { return nil }
                return url
            }
            add("assignment attachment", "page links with matching FileId", outcome: "\(Set(candidates).count)",
                detail: "page status \(response.status)")
            add("assignment attachment", "known download handler", outcome: candidates.contains {
                $0.path.lowercased().hasSuffix("/downloadredirect.ashx")
            } ? "found" : "not found")
        } else {
            add("assignment attachment", "assignment page", outcome: "request failed")
        }
        await write(fileName: "probe-report-assignment-attachment.json")
    }

    private func write(fileName: String = "probe-report.json") async {
        struct Report: Codable {
            var entries: [Entry]
            var shapes: [String: String]
        }
        let report = Report(entries: entries, shapes: shapes)
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: "Laer", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: directory.appending(path: fileName), options: .atomic)
            log.info("probe report written")
        } catch {
            log.error("probe report failed")
        }
    }
}
#endif
