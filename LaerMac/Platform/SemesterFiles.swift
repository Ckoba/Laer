#if DEBUG
import AppKit
import LaerFixtures

/// Draws the semester fixture's files: landscape slides with few words, and portrait readings and
/// exercise sheets with running text, so the reader meets the page shapes students open.
enum SemesterFiles {
    static func pdf(_ file: SemesterFixtures.File) -> Data {
        switch file.kind {
        case .slides: document(size: CGSize(width: 960, height: 540), pages: slides(file))
        case .reading: document(size: CGSize(width: 595, height: 842), pages: reading(file))
        case .exercise: document(size: CGSize(width: 595, height: 842), pages: exercise(file))
        }
    }

    private static func slides(_ file: SemesterFixtures.File) -> [NSAttributedString] {
        let title = text([(file.subject, 44, .bold), ("\n\nNorthport, lecture slides", 22, .regular)])
        let plan = text([("Today\n\n", 34, .bold), (file.points.map { "•  \($0)" }.joined(separator: "\n\n"), 26, .regular)])
        let body = file.points.flatMap { point in
            [text([("\(point)\n\n", 34, .bold), (bullets.map { "•  \($0)" }.joined(separator: "\n\n"), 22, .regular)]),
             text([("\(point): an example\n\n", 34, .bold), (paragraphs[point.count % paragraphs.count], 18, .regular)])]
        }
        return [title, plan] + body + [text([("Next time\n\n", 34, .bold), ("Read the text for the next lecture and bring one question.", 24, .regular)])]
    }

    private static func reading(_ file: SemesterFixtures.File) -> [NSAttributedString] {
        (0..<9).map { page in
            let heading = page == 0 ? file.subject : file.points[(page - 1) % file.points.count]
            let body = (0..<4).map { paragraphs[(page * 3 + $0) % paragraphs.count] }.joined(separator: "\n\n")
            return text([("\(heading)\n\n", page == 0 ? 22 : 14, .bold), (body, 11, .regular), ("\n\n\(77 + page)", 9, .regular)])
        }
    }

    private static func exercise(_ file: SemesterFixtures.File) -> [NSAttributedString] {
        let questions = file.points.enumerated().map { index, point in
            "\(index + 1). \(point)\n\na) Explain the idea in your own words.\nb) Use it on the harbour office case.\nc) What would a critic say? Give one reason."
        }.joined(separator: "\n\n\n")
        return [text([("\(file.name.replacingOccurrences(of: ".pdf", with: ""))\n\n", 20, .bold), (questions, 12, .regular)])]
    }

    private static let bullets = [
        "Who decides, and who only carries it out?", "What can be seen from outside, and what cannot?", "What would have to change for this to fail?",
    ]

    /// Invented prose about an invented city.
    private static let paragraphs = [
        "The harbour office of Northport was set up to do one thing: keep the quays open. Within ten years it ran a ferry, two schools and most of the parking in the old town. Nobody had planned this. Each task arrived because the office was nearby, had staff to spare in winter, and answered its letters.",
        "Coordination is often described as a matter of good will. The records suggest something duller. Departments that shared a corridor settled most questions in a day, while departments in different buildings took three weeks on average, whatever their staff thought of one another.",
        "When the council asked every department to cut four per cent, the schools cut cleaning, the parks cut planting and the harbour office cut its night watch. The sums added up. The effects did not: the night watch had also been the only people who noticed broken street lamps.",
        "Residents were invited to three evening meetings. The first drew two hundred people, the second forty and the last eleven, nine of whom had been to the other two. The report calls this broad involvement. The people who stayed at home had, in their own way, also given an answer.",
        "A measure changes what it measures. Once the office published how quickly it answered letters, letters were answered quickly, and the difficult ones were passed to another office with no such table. The average improved for five years in a row.",
        "It would be wrong to conclude that the reform failed. Staff described clearer tasks and fewer urgent evenings. What it did not do was settle who should pay for the ferry, which was the question that had started it, and which returned unchanged two winters later.",
        "Compare this with the neighbouring town of Hollin, where a single manager was given the whole waterfront. Decisions came faster. So did complaints, since there was now one person to send them to, and the manager left after eighteen months.",
    ]

    private static func text(_ runs: [(String, CGFloat, NSFont.Weight)]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (string, size, weight) in runs {
            result.append(NSAttributedString(string: string, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.black,
            ]))
        }
        return result
    }

    private static func document(size: CGSize, pages: [NSAttributedString]) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for page in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            page.draw(with: box.insetBy(dx: 64, dy: 56), options: [.usesLineFragmentOrigin])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
#endif
