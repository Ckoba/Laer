import CryptoKit
import Foundation

enum ViewerFiles {
    private static let root = URL.cachesDirectory.appending(path: "NamedFiles", directoryHint: .isDirectory)
    private static let focusRoot = root.appending(path: "Focus", directoryHint: .isDirectory)

    /// Named copies hold course files, so they don't outlive the account's session.
    @MainActor
    static func removeDerivedFiles() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Saved files have opaque names on disk. Anything leaving the app gets its real name. The copy is the app's
    /// to hand out (Open, Share, Show in Finder), so it stays until the session ends.
    static func namedCopy(of source: URL, title: String) -> URL? {
        copy(of: source, title: title, in: root)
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

    /// A copy handed out stays while another app may hold it; a week on, with the caches it lives in, it goes.
    private static func purgeHandedOutFocusCopies(olderThan age: TimeInterval = 7 * 24 * 3600) {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: focusRoot, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders where wasHandedOut(folder) {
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

    /// Each document gets its own folder, named for a hash of where it is saved (not for the account, course or
    /// file), so two files with one name never replace each other's copy.
    private static func copy(of source: URL, title: String, in root: URL, folderName: String? = nil) -> URL? {
        let folder = root.appending(path: folderName ?? key(for: source), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (title as NSString).deletingPathExtension
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        // File systems cap names at 255 bytes, and course titles can run long.
        let short = String(base.prefix(120))
        let named = folder.appending(path: "\(short.isEmpty ? "File" : short).\(source.pathExtension)")
        try? FileManager.default.removeItem(at: named)
        do {
            try FileManager.default.copyItem(at: source, to: named)
            return named
        } catch {
            return nil
        }
    }
}
