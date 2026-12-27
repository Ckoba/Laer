import Foundation

/// Converts away from the app's scratch folder, so nothing the app does there while Quick Look runs can
/// change what is read or where the result goes.
///
/// The scratch folder is opened once, without following links. The source is read and the result handed
/// back relative to that open folder, so swapping a path for a link after the checks has no effect.
final class PreviewStaging: Sendable {
    /// The helper's own copy of the document, for Quick Look to read.
    let source: String
    /// The helper's own empty folder, for Quick Look to write in.
    let output: String

    private let folder: URL
    private let scratch: Int32
    private let outputName: String

    /// Both paths are already validated: canonical, and directly inside the same scratch folder.
    init?(source: String, output: String) {
        let sourcePath = source as NSString
        let scratchPath = sourcePath.deletingLastPathComponent
        let scratch = open(scratchPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard scratch >= 0 else { return nil }
        // On the scratch folder's own volume, so handing the result back is a rename.
        guard let folder = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: URL(fileURLWithPath: scratchPath, isDirectory: true), create: true
        ) else {
            close(scratch)
            return nil
        }
        self.scratch = scratch
        self.folder = folder
        outputName = (output as NSString).lastPathComponent
        self.source = folder.appendingPathComponent("Document." + sourcePath.pathExtension, isDirectory: false).path
        self.output = folder.appendingPathComponent("Preview", isDirectory: true).path
        guard Self.copy(sourcePath.lastPathComponent, in: scratch, to: self.source),
              mkdir(self.output, 0o700) == 0 else { return nil }
    }

    /// Moves the finished folder to where the app asked for it. Fails if that is no longer an empty folder.
    func deliver() -> Bool {
        renameat(AT_FDCWD, output, scratch, outputName) == 0
    }

    deinit {
        close(scratch)
        try? FileManager.default.removeItem(at: folder)
    }

    private static func copy(_ name: String, in scratch: Int32, to destination: String) -> Bool {
        // O_NONBLOCK: a pipe put in the file's place must not hold the helper up.
        let input = openat(scratch, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { return false }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else { return false }
        // At once on APFS, whatever the size. Elsewhere the bytes are copied.
        if fclonefileat(input, AT_FDCWD, destination, 0) == 0 { return true }
        let copy = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard copy >= 0 else { return false }
        defer { close(copy) }
        return fcopyfile(input, copy, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
    }
}
