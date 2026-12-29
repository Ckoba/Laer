import CryptoKit
import Foundation

enum ViewerFiles {
    private static let root = URL.cachesDirectory.appending(path: "NamedFiles", directoryHint: .isDirectory)
    private static let focusRoot = root.appending(path: "Focus", directoryHint: .isDirectory)

    static let editedCopiesName = "EditedCopies"

    /// Named copies hold course files, so they don't outlive the account's session. One changed in another app may hold
    /// the student's only edits: it moves to `account`, their own folder, where their saved files stay too. When Laer does
    /// not know whose they are, as when the saved sign-in could not be read, a changed copy stays where it is.
    @MainActor
    static func removeDerivedFiles(in root: URL = root, keepingChangedIn account: URL?) {
        let files = FileManager.default
        func folders(in place: URL) -> [URL] { (try? files.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? [] }
        let kept = account?.appending(path: editedCopiesName, directoryHint: .isDirectory)
        let focus = root.appending(path: "Focus", directoryHint: .isDirectory)
        var isEverythingMoved = true
        for folder in folders(in: root).filter({ $0.lastPathComponent != "Focus" }) + folders(in: focus) {
            if wasChanged(folder) {
                guard let kept else {
                    isEverythingMoved = false
                    continue
                }
                do {
                    try files.createDirectory(at: kept, withIntermediateDirectories: true)
                    try files.moveItem(at: folder, to: kept.appending(path: "\(folder.lastPathComponent)-\(UUID().uuidString.prefix(8))"))
                } catch {
                    isEverythingMoved = false
                }
            } else {
                try? files.removeItem(at: folder)
            }
        }
        if isEverythingMoved { try? files.removeItem(at: root) }
    }

    /// Every copy, edited or not: only for removing all local data.
    static func removeEverything(in root: URL = root) { try? FileManager.default.removeItem(at: root) }

    /// Whether another app has saved into a copy's folder since. A fresh copy keeps the date of its file, which is older
    /// than the folder made for it. One that cannot be looked at counts as changed, and so does a file hidden in Finder;
    /// what Finder and Office leave beside a file does not.
    private static func wasChanged(_ folder: URL) -> Bool {
        guard let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
              let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return true }
        return files.contains { file in
            guard !file.lastPathComponent.hasPrefix("."), !file.lastPathComponent.hasPrefix("~$") else { return false }
            return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { $0 > made } ?? true
        }
    }

    /// Saved files have opaque names on disk. Anything leaving the app gets its real name. The copy is the app's
    /// to hand out (Open, Share, Show in Finder), so it stays until the session ends. Another app may have saved
    /// edits into it: a copy that no longer matches the file is left alone, and the next one goes in a folder beside it.
    static func namedCopy(of source: URL, title: String) -> URL? {
        let key = key(for: source)
        var number = 1
        while true {
            let folderName = number == 1 ? key : "\(key)-\(number)"
            let named = place(of: source, title: title, in: root, folderName: folderName)
            guard FileManager.default.fileExists(atPath: named.path) else {
                return copy(of: source, title: title, in: root, folderName: folderName)
            }
            if isUnchanged(named, from: source) { return named }
            number += 1
        }
    }

    /// A fresh copy keeps the file's size and date, so only one that was touched is read through.
    private static func isUnchanged(_ copy: URL, from source: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        if let a = try? copy.resourceValues(forKeys: keys), let b = try? source.resourceValues(forKeys: keys),
           a.fileSize == b.fileSize, a.contentModificationDate == b.contentModificationDate { return true }
        return FileManager.default.contentsEqual(atPath: copy.path, andPath: source.path)
    }

    /// The copy a focus-mode title's proxy icon drags. It is the title's alone, kept apart from the copies handed
    /// out, so `removeFocusCopy` can never take one of those away. One that was handed out through the title
    /// (dragged to another app, opened from its path) is left where it is, and this makes another beside it.
    static func focusCopy(of source: URL, title: String) -> URL? {
        purgeHandedOutFocusCopies()
        let key = key(for: source)
        let handedOut = wasHandedOut(focusRoot.appending(path: key, directoryHint: .isDirectory))
        return copy(of: source, title: title, in: focusRoot, folderName: handedOut ? "\(key)-\(UUID().uuidString.prefix(8))" : key)
    }

    /// Notes that a focus copy went to another app, so leaving focus mode keeps it.
    static func markHandedOut(_ copy: URL?) {
        guard let folder = focusFolder(of: copy) else { return }
        FileManager.default.createFile(atPath: handedOutMarker(in: folder).path, contents: nil)
    }

    /// Deletes a copy `focusCopy` made, with its folder, unless it was handed out. Anything else is left alone.
    static func removeFocusCopy(_ copy: URL?) {
        guard let folder = focusFolder(of: copy), !wasHandedOut(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A copy handed out stays while another app may hold it; a week on it goes, unless that app changed it.
    private static func purgeHandedOutFocusCopies(olderThan age: TimeInterval = 7 * 24 * 3600) {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: focusRoot, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders where wasHandedOut(folder) && !wasChanged(folder) {
            let marked = (try? handedOutMarker(in: folder).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let marked, Date().timeIntervalSince(marked) > age { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private static func handedOutMarker(in folder: URL) -> URL { folder.appending(path: ".handed-out") }

    private static func wasHandedOut(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: handedOutMarker(in: folder).path)
    }

    /// The folder holding a focus copy, or nil for anything that is not one.
    private static func focusFolder(of copy: URL?) -> URL? {
        guard let copy else { return nil }
        let root = focusRoot.standardizedFileURL.path
        let folder = copy.deletingLastPathComponent().standardizedFileURL
        guard folder.path.hasPrefix(root + "/"), folder.path.dropFirst(root.count + 1).split(separator: "/").count == 1 else { return nil }
        return folder
    }

    private static func key(for source: URL) -> String {
        SHA256.hash(data: Data(source.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// A title without its file extension, for a name that gets the file's own after it. An extension too long to be
    /// told from words ("Budget.numbers") goes when it is the file's.
    static func baseName(_ title: String, of file: URL?) -> String {
        let name = title as NSString
        guard let file, !file.pathExtension.isEmpty,
              name.pathExtension.caseInsensitiveCompare(file.pathExtension) == .orderedSame,
              !name.deletingPathExtension.isEmpty else { return NewMaterialFileRow.displayName(title) }
        return name.deletingPathExtension
    }

    /// `base` with the file's own extension, if it has one.
    static func name(_ base: String, like file: URL) -> String {
        file.pathExtension.isEmpty ? base : "\(base).\(file.pathExtension)"
    }

    /// Each document gets its own folder, named for a hash of where it is saved (not for the account, course or
    /// file), so two files with one name never replace each other's copy.
    private static func copy(of source: URL, title: String, in root: URL, folderName: String) -> URL? {
        let named = place(of: source, title: title, in: root, folderName: folderName)
        try? FileManager.default.createDirectory(at: named.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: named)
        do {
            try FileManager.default.copyItem(at: source, to: named)
            return named
        } catch {
            return nil
        }
    }

    /// Where a copy with this title goes.
    private static func place(of source: URL, title: String, in root: URL, folderName: String) -> URL {
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        let base = baseName(title, of: source)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        // A single visible character can occupy several UTF-16 units on disk.
        var short = ""
        let limit = 255 - 1 - source.pathExtension.utf16.count
        for character in base.prefix(120) {
            guard short.utf16.count + character.utf16.count <= limit else { break }
            short.append(character)
        }
        return folder.appending(path: name(short.isEmpty ? "File" : short, like: source))
    }
}
