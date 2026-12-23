import AppKit

/// The PDFs in the README's pictures, drawn here: a lecture's slides and a journal article. The texts, the names and
/// the numbers in the figure are invented.
enum ReadmePages {
    static func pdf(named name: String) -> Data {
        name.hasPrefix("Lecture 6") ? slides() : article()
    }

    private static let ink = NSColor(srgbRed: 0.11, green: 0.13, blue: 0.17, alpha: 1)
    private static let soft = NSColor(srgbRed: 0.38, green: 0.42, blue: 0.48, alpha: 1)
    private static let teal = NSColor(srgbRed: 0.05, green: 0.47, blue: 0.51, alpha: 1)
    private static let coral = NSColor(srgbRed: 0.85, green: 0.36, blue: 0.24, alpha: 1)

    // MARK: Slides

    private static func slides() -> Data {
        document(CGSize(width: 960, height: 540), pages: [
            { box in
                teal.setFill()
                CGRect(x: 0, y: 0, width: 24, height: box.height).fill()
                draw("Why we forget", 64, .bold, at: CGRect(x: 88, y: 176, width: 800, height: 84))
                draw("Cognitive Psychology, lecture 6", 28, .regular, soft, at: CGRect(x: 90, y: 272, width: 800, height: 40))
                draw("Karin Solberg", 22, .regular, soft, at: CGRect(x: 90, y: 440, width: 800, height: 32))
            },
            { _ in
                heading("The forgetting curve")
                draw("Most of it goes in the first two days.\n\nWhat is left after a week stays much longer.\n\nThree short sessions beat one long one.",
                     23, .regular, at: CGRect(x: 60, y: 146, width: 260, height: 340))
                curve(in: CGRect(x: 400, y: 176, width: 500, height: 284), label: 17)
            },
            { _ in
                heading("Three explanations")
                for (index, item) in [("It fades", "A memory you never use gets weaker with time."),
                                      ("It gets mixed up", "New memories get in the way of old ones."),
                                      ("You lost the way", "The memory is there, but nothing leads you to it.")].enumerated() {
                    let x = 60 + CGFloat(index) * 286
                    [teal, coral, soft][index].setFill()
                    CGRect(x: x, y: 158, width: 262, height: 6).fill()
                    draw(item.0, 28, .bold, at: CGRect(x: x, y: 184, width: 262, height: 40))
                    draw(item.1, 23, .regular, at: CGRect(x: x, y: 236, width: 250, height: 200))
                }
            },
            { _ in
                heading("Try it now")
                draw("1.  Write down everything you remember from last week's lecture.\n\n2.  Compare with the person next to you.\n\n3.  Which things did you both remember? Why those?",
                     27, .regular, at: CGRect(x: 60, y: 160, width: 820, height: 320))
            },
        ])
    }

    private static func heading(_ text: String) {
        draw(text, 42, .bold, at: CGRect(x: 60, y: 48, width: 840, height: 60))
    }

    // MARK: Article

    private static func article() -> Data {
        let column = CGRect(x: 76, y: 70, width: 443, height: 700)
        func body(_ text: String, y: CGFloat) -> CGFloat {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3.4
            paragraph.paragraphSpacing = 7
            paragraph.alignment = .justified
            paragraph.hyphenationFactor = 0.9
            let string = NSAttributedString(string: text, attributes: [.font: serif(11.2), .foregroundColor: ink, .paragraphStyle: paragraph])
            let height = string.boundingRect(with: CGSize(width: column.width, height: 2_000), options: .usesLineFragmentOrigin).height
            string.draw(with: CGRect(x: column.minX, y: y, width: column.width, height: height + 4), options: .usesLineFragmentOrigin)
            return y + height
        }
        func section(_ text: String, y: CGFloat) -> CGFloat {
            draw(text, serif(14, bold: true), ink, at: CGRect(x: column.minX, y: y, width: column.width, height: 20))
            return y + 24
        }
        func foot(_ number: Int) {
            draw("\(number)", serif(9.5), soft, at: CGRect(x: column.minX, y: 792, width: column.width, height: 14), centred: true)
        }
        return document(CGSize(width: 595, height: 842), pages: [
            { _ in
                draw("Everyday Memory Papers 12 (2019), 41–56", serif(9.5), soft, at: CGRect(x: column.minX, y: 44, width: column.width, height: 14))
                draw("Forgetting in everyday life", serif(25, bold: true), ink, at: CGRect(x: column.minX, y: 74, width: column.width, height: 36))
                draw("Marit Nordby", serif(12.5), soft, at: CGRect(x: column.minX, y: 112, width: column.width, height: 18))
                var y = body("Most studies of forgetting ask people to learn lists of words in a quiet room. This paper follows sixty students through an ordinary month instead. They wrote down what they remembered from their lectures after one day, one week and four weeks. Much was lost in the first two days, but not evenly: people kept the things they had used, told to a friend or laughed about.", y: 146)
                y = section("1. A month of ordinary days", y: y + 18)
                y = body("Forgetting has a bad name. We notice it when a name is gone or a key is missing, and we rarely notice the many times it helps. A person who remembered every parking space from the last ten years would have a hard time finding the car today.\nThe students in this study were not asked to try harder than usual. They went to lectures, worked in the evening and slept too little. Each lecture had twelve main points, and the question was simply how many of them were still there later.", y: y)
                y = section("2. What stayed and what went", y: y + 16)
                _ = body("After one day the students remembered a little more than half of the points. After a week they remembered about a third. From there the curve is almost flat: what survives the first week tends to survive the month.\nThe second group heard the same lectures but looked at their notes for ten minutes on three different days. They spent no more time in total than the students who read everything once, on the evening before the test. The difference is shown in Figure 1.", y: y)
                foot(41)
            },
            { _ in
                curve(in: CGRect(x: 112, y: 78, width: 372, height: 196), label: 10)
                draw("Figure 1. Main points remembered in the two groups, in per cent.", serif(10), soft,
                     at: CGRect(x: column.minX, y: 308, width: column.width, height: 16))
                var y = body("Two things stand out. The first is how early the groups part: after four days they are already far from each other. The second is how little it took. Ten minutes is the time it takes to wait for a bus, and several students did exactly that.", y: 340)
                y = section("3. The things people laughed about", y: y + 16)
                y = body("The most surprising result was not planned. When we read the answers, the same few points came back again and again, also from students who had forgotten nearly everything else. They were rarely the most important ones. In one lecture the teacher dropped a cup of coffee while explaining attention. Four weeks later almost everyone remembered that part.\nIt would be easy to conclude that teachers should drop more cups. A better reading is that a memory needs something to hold on to. A picture, a question from the back row or a story will do the job, and so will a good example.", y: y)
                y = section("4. What to do about it", y: y + 16)
                _ = body("The advice that follows is not new. Look at your notes the same day, for a short time. Come back to them later in the week. Explain the hardest point to somebody who was not there.", y: y)
                foot(42)
            },
            { _ in
                var y = section("5. Forgetting on purpose", y: 74)
                y = body("Some of what we lose, we are better off without. The students who remembered most were also the ones who could say what did not matter.", y: y)
                foot(43)
            },
        ])
    }

    // MARK: Drawing

    /// Two falling curves on plain axes. `label` is the size of the text beside them.
    private static func curve(in plot: CGRect, label: CGFloat) {
        let scale = label / 17
        soft.withAlphaComponent(0.22).setStroke()
        for step in 0...4 {
            let y = plot.maxY - plot.height * CGFloat(step) / 4
            line([CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)], width: 1)
            draw("\(step * 25)", label, .regular, soft, at: CGRect(x: plot.minX - 52 * scale, y: y - label * 0.65, width: 44 * scale, height: label * 1.4), right: true)
        }
        for day in stride(from: 0, through: 28, by: 7) {
            let x = plot.minX + plot.width * CGFloat(day) / 28
            draw(day == 0 ? "Day 0" : "\(day)", label, .regular, soft, at: CGRect(x: x - 40 * scale, y: plot.maxY + 8 * scale, width: 80 * scale, height: label * 1.4), centred: true)
        }
        func points(floor: Double, speed: Double) -> [CGPoint] {
            (0...112).map { step in
                let day = Double(step) / 4
                let kept = floor + (1 - floor) * exp(-day / speed)
                return CGPoint(x: plot.minX + plot.width * day / 28, y: plot.maxY - plot.height * kept)
            }
        }
        coral.setStroke()
        line(points(floor: 0.27, speed: 2.6), width: 4 * scale)
        teal.setStroke()
        line(points(floor: 0.63, speed: 4.5), width: 4 * scale)
        draw("Three short sessions", label, .semibold, teal, at: CGRect(x: plot.minX + plot.width * 0.46, y: plot.maxY - plot.height * 0.74, width: 260 * scale, height: label * 1.4))
        draw("One long session", label, .semibold, coral, at: CGRect(x: plot.minX + plot.width * 0.46, y: plot.maxY - plot.height * 0.40, width: 260 * scale, height: label * 1.4))
    }

    private static func line(_ points: [CGPoint], width: CGFloat) {
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineJoinStyle = .round
        path.move(to: points[0])
        points.dropFirst().forEach(path.line)
        path.stroke()
    }

    private static func serif(_ size: CGFloat, bold: Bool = false) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular).fontDescriptor.withDesign(.serif)
        return base.flatMap { NSFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
    }

    private static func draw(
        _ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ colour: NSColor = ink, at box: CGRect, right: Bool = false, centred: Bool = false
    ) {
        draw(text, .systemFont(ofSize: size, weight: weight), colour, at: box, right: right, centred: centred)
    }

    private static func draw(_ text: String, _ font: NSFont, _ colour: NSColor, at box: CGRect, right: Bool = false, centred: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = right ? .right : centred ? .center : .left
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: paragraph])
            .draw(with: box, options: .usesLineFragmentOrigin)
    }

    /// Pages drawn from the top left, as text runs.
    private static func document(_ size: CGSize, pages: [(CGRect) -> Void]) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for page in pages {
            context.beginPDFPage(nil)
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSColor.white.setFill()
            box.fill()
            page(box)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
