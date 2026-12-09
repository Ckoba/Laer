import Foundation

struct ReaderPairLayout {
    let slides: CGRect
    let reading: CGRect?
    let divider: CGRect?

    init(size: CGSize, paired: Bool) {
        if !paired {
            slides = CGRect(origin: .zero, size: size)
            reading = nil
            divider = nil
        } else if size.width < 820 {
            let split = (size.height / 2).rounded(.down)
            slides = CGRect(x: 0, y: 0, width: size.width, height: split)
            reading = CGRect(x: 0, y: split, width: size.width, height: size.height - split)
            divider = CGRect(x: 0, y: split, width: size.width, height: 1)
        } else {
            let split = (size.width / 2).rounded(.down)
            slides = CGRect(x: 0, y: 0, width: split, height: size.height)
            reading = CGRect(x: split, y: 0, width: size.width - split, height: size.height)
            divider = CGRect(x: split, y: 0, width: 1, height: size.height)
        }
    }
}
