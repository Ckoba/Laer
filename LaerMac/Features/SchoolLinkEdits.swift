import Foundation

struct SchoolLinkEdits {
    private(set) var removed: (link: StudyLink, index: Int)?

    static func link(id: UUID, title: String, address: String, symbol: String?) -> StudyLink? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let address = validatedAddress(address), !address.isEmpty else { return nil }
        return StudyLink(id: id, title: title, address: address, symbol: symbol)
    }

    /// A blank address clears the exam plan. Other addresses must be browser links without credentials.
    static func validatedAddress(_ address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        guard let url = StudyLink(title: "", address: trimmed).url,
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else { return nil }
        return trimmed
    }

    static func move(_ id: UUID, to target: UUID, in links: inout [StudyLink]) {
        guard id != target, let from = links.firstIndex(where: { $0.id == id }),
              let to = links.firstIndex(where: { $0.id == target }) else { return }
        let link = links.remove(at: from)
        links.insert(link, at: to)
    }

    mutating func remove(_ id: UUID, from links: inout [StudyLink]) {
        guard let index = links.firstIndex(where: { $0.id == id }) else { return }
        removed = (links.remove(at: index), index)
    }

    mutating func undoRemoval(in links: inout [StudyLink]) {
        guard let removed else { return }
        self.removed = nil
        guard !links.contains(where: { $0.id == removed.link.id }) else { return }
        links.insert(removed.link, at: min(removed.index, links.count))
    }
}
