import AppKit
import CryptoKit
import PDFKit

/// Page-space geometry stays independent of the window, zoom, and downloaded path.
nonisolated struct ReaderMark: Codable, Equatable, Sendable {
    enum Ink: String, Codable, CaseIterable, Sendable {
        case yellow, green, blue

        var name: String {
            switch self {
            case .yellow: String(localized: "Yellow highlight")
            case .green: String(localized: "Green highlight")
            case .blue: String(localized: "Blue highlight")
            }
        }

        var color: NSColor {
            switch self {
            case .yellow: .systemYellow
            case .green: .systemGreen
            case .blue: .systemBlue
            }
        }
    }

    enum Content: Codable, Equatable, Sendable {
        case highlight(lines: [CGRect], color: Ink)
        case note(at: CGPoint, text: String)
    }

    static let noteSize: CGFloat = 18

    var id = UUID()
    let page: Int
    var content: Content

    static func highlight(page: Int, lines: [CGRect], color: Ink) -> Self {
        Self(page: page, content: .highlight(lines: lines, color: color))
    }

    static func note(page: Int, at: CGPoint, text: String) -> Self {
        Self(page: page, content: .note(at: at, text: text))
    }

    static func noteBounds(at point: CGPoint) -> CGRect {
        CGRect(origin: point, size: CGSize(width: noteSize, height: noteSize))
    }

    func annotations() -> [PDFAnnotation] {
        switch content {
        case let .highlight(lines, color):
            return lines.map { line in
                let annotation = PDFAnnotation(bounds: line, forType: .highlight, withProperties: nil)
                annotation.color = color.color
                annotation.quadrilateralPoints = [
                    NSValue(point: CGPoint(x: 0, y: line.height)),
                    NSValue(point: CGPoint(x: line.width, y: line.height)),
                    NSValue(point: .zero),
                    NSValue(point: CGPoint(x: line.width, y: 0))
                ]
                return annotation
            }
        case let .note(point, text):
            let annotation = PDFAnnotation(bounds: Self.noteBounds(at: point), forType: .text, withProperties: nil)
            annotation.iconType = .comment
            annotation.color = .systemYellow
            annotation.contents = text
            return [annotation]
        }
    }

    static func annotatedPDF(from source: URL, marks: [Self], rotations: [Int]) throws -> Data {
        guard let copy = PDFDocument(url: source), !copy.isLocked, copy.pageCount == rotations.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for (index, rotation) in rotations.enumerated() { copy.page(at: index)?.rotation = rotation }
        for mark in marks {
            guard let page = copy.page(at: mark.page) else { continue }
            for annotation in mark.annotations() { page.addAnnotation(annotation) }
        }
        guard let data = copy.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}

struct ReaderMarkupStore {
    private let file: URL

    init(accountDirectory: URL, fileID: String) {
        let hash = SHA256.hash(data: Data(fileID.utf8)).map { String(format: "%02x", $0) }.joined()
        file = accountDirectory.appending(component: "ReaderMarkup", directoryHint: .isDirectory)
            .appending(component: hash + ".json")
    }

    func read() throws -> [ReaderMark] {
        do {
            return try JSONDecoder().decode([ReaderMark].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func save(_ marks: [ReaderMark], replacing previous: [ReaderMark]) throws {
        // An older reader session must not overwrite edits made in a newer one.
        guard try read() == previous else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(marks).write(to: file, options: .atomic)
    }
}

struct ReaderMarkup {
    private let store: ReaderMarkupStore
    private(set) var marks: [ReaderMark]
    private var undoStack: [[ReaderMark]] = []

    init(store: ReaderMarkupStore) throws {
        self.store = store
        marks = try store.read()
    }

    var canUndo: Bool { !undoStack.isEmpty }

    mutating func add(_ newMarks: [ReaderMark]) throws {
        try change(to: marks + newMarks)
    }

    mutating func replace(_ mark: ReaderMark) throws {
        try change(to: marks.map { $0.id == mark.id ? mark : $0 })
    }

    mutating func erase(_ mark: ReaderMark) throws {
        try change(to: marks.filter { $0.id != mark.id })
    }

    mutating func undo() throws {
        guard let previous = undoStack.last else { return }
        try store.save(previous, replacing: marks)
        marks = previous
        undoStack.removeLast()
    }

    private mutating func change(to next: [ReaderMark]) throws {
        guard next != marks else { return }
        try store.save(next, replacing: marks)
        undoStack.append(marks)
        marks = next
    }
}
