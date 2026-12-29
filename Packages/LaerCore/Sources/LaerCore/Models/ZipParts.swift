import Compression
import Foundation

/// Reads named parts of a ZIP file from somewhere else into memory, within limits. Nothing is ever written to disk, so a
/// name in the archive is only a key, and what the archive says about its own sizes is never trusted.
struct ZipParts {
    struct Part {
        var data: Data
        /// Cut off at the limit.
        var isCut: Bool
    }

    static let maxDirectorySize = 8 * 1024 * 1024
    static let maxEntries = 20_000

    private struct Entry {
        var method: Int
        var size: Int
        var offset: UInt64
    }

    private let file: FileHandle
    private let fileSize: UInt64
    private var entries: [String: Entry] = [:]
    /// What may still be read and unpacked from this file, all parts and failed attempts together.
    private(set) var budget: Int

    /// Nil for anything but a plain ZIP file: ZIP64, split and damaged ones are not read.
    init?(_ file: FileHandle, budget: Int) throws {
        self.file = file
        self.budget = budget
        guard let fileSize = try? file.seekToEnd(), fileSize >= 22 else { return nil }
        self.fileSize = fileSize
        // The end record is last, before a comment of up to 65,535 bytes.
        let tailSize = Int(min(fileSize, 22 + 65_535))
        guard let tail = Self.read(file, at: fileSize - UInt64(tailSize), count: tailSize),
              let end = stride(from: tailSize - 22, through: 0, by: -1).first(where: { tail.number($0, 4) == 0x0605_4b50 })
        else { return nil }
        let count = tail.number(end + 10, 2), size = tail.number(end + 12, 4), start = tail.number(end + 16, 4)
        guard count > 0, count <= Self.maxEntries, size <= Self.maxDirectorySize, UInt64(start) + UInt64(size) <= fileSize,
              let directory = Self.read(file, at: UInt64(start), count: size) else { return nil }
        var at = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            guard at + 46 <= directory.count, directory.number(at, 4) == 0x0201_4b50 else { return nil }
            let nameSize = directory.number(at + 28, 2)
            let next = at + 46 + nameSize + directory.number(at + 30, 2) + directory.number(at + 32, 2)
            guard next <= directory.count else { return nil }
            let name = String(decoding: directory[(at + 46)..<(at + 46 + nameSize)], as: UTF8.self)
            // Bit 0: encrypted. The first of two parts with one name counts.
            if directory.number(at + 8, 2) & 1 == 0, entries[name.lowercased()] == nil {
                entries[name.lowercased()] = Entry(
                    method: directory.number(at + 10, 2), size: directory.number(at + 20, 4), offset: UInt64(directory.number(at + 42, 4)))
            }
            at = next
        }
    }

    func has(_ name: String) -> Bool { entries[name.lowercased()] != nil }

    /// Up to `limit` bytes of a part, or nil when it is missing, damaged or the file's budget is spent.
    mutating func part(_ name: String, limit: Int) throws -> Part? {
        let name = name.lowercased(), limit = min(limit, budget)
        guard limit > 0, let entry = entries[name] else { return nil }
        guard let part = try read(entry, limit: limit) else {
            // Damaged once is damaged for good, however many times the file asks for it.
            entries[name] = nil
            return nil
        }
        return part
    }

    private mutating func read(_ entry: Entry, limit: Int) throws -> Part? {
        guard let header = Self.read(file, at: entry.offset, count: 30), header.number(0, 4) == 0x0403_4b50 else { return nil }
        let start = entry.offset + 30 + UInt64(header.number(26, 2)) + UInt64(header.number(28, 2))
        guard start + UInt64(entry.size) <= fileSize else { return nil }
        let data: Data
        switch entry.method {
        case 0:
            let count = min(entry.size, limit + 1)
            budget = max(0, budget - count)
            guard let stored = Self.read(file, at: start, count: count) else { return nil }
            data = stored
        case 8:
            guard let unpacked = try unpack(at: start, size: entry.size, limit: limit) else { return nil }
            data = unpacked
        default: return nil
        }
        return Part(data: Data(data.prefix(limit)), isCut: data.count > limit)
    }

    /// Stops soon after `limit` bytes, however much more the part would unpack to.
    private mutating func unpack(at start: UInt64, size: Int, limit: Int) throws -> Data? {
        var position = start
        var output = Data()
        defer { budget = max(0, budget - Int(position - start) - output.count) }
        // A part can be long and unpack to nothing, so what is read has a limit too.
        let end = start + UInt64(min(size, budget))
        let file = file
        do {
            let filter = try InputFilter(.decompress, using: .zlib) { count -> Data? in
                let chunk = min(UInt64(count), end - position)
                guard chunk > 0, let data = Self.read(file, at: position, count: Int(chunk)) else { return nil }
                position += chunk
                return data
            }
            while output.count <= limit {
                try Task.checkCancellation()
                guard let data = try filter.readData(ofLength: 64 * 1024), !data.isEmpty else { break }
                output.append(data)
            }
            return output
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    /// Exactly `count` bytes, or nil.
    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) -> Data? {
        guard count > 0, (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count),
              data.count == count else { return nil }
        return data
    }
}

private extension Data {
    /// A little-endian number of `width` bytes. The caller has checked that they are there; what `read` returns starts at 0.
    func number(_ offset: Int, _ width: Int) -> Int {
        (0..<width).reduce(0) { $0 | Int(self[startIndex + offset + $1]) << (8 * $1) }
    }
}
