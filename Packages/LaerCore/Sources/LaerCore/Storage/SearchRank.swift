import Foundation
import SQLite3

/// FTS5's `bm25(8.0, 1.0)` with the same scores, for searches that match much of the index.
/// The built-in function runs a separate query for the length of every matching row, which is nearly all of its cost.
/// This one reads the lengths with a single cursor, since FTS5 visits the matches in row order.
final class SearchRank {
    private static let name = "laer_bm25"
    static let function = name + "()"
    /// SQLite keeps this pointer, so it points at a literal.
    private static var pointerType: UnsafePointer<CChar> {
        UnsafeRawPointer(StaticString("fts5_api_ptr").utf8Start).assumingMemoryBound(to: CChar.self)
    }

    private static let titleWeight = 8.0
    private static let k1 = 1.2
    private static let b = 0.75
    /// Rows to step over before a new lookup is cheaper.
    private static let maximumSteps = 32

    private let averageLength: Double
    private let inverseFrequencies: [Double]
    private var frequencies: [Double]
    private let lengths: OpaquePointer
    private var current: Int64?

    private init(_ api: Fts5ExtensionApi, _ context: OpaquePointer?, database: OpaquePointer?) throws {
        var rows: Int64 = 0
        var tokens: Int64 = 0
        try Self.check(api.xRowCount(context, &rows))
        try Self.check(api.xColumnTotalSize(context, -1, &tokens))
        averageLength = Double(tokens) / Double(rows)
        inverseFrequencies = try (0..<api.xPhraseCount(context)).map { phrase in
            var matches: Int64 = 0
            try Self.check(api.xQueryPhrase(context, phrase, &matches) { _, _, count in
                count?.assumingMemoryBound(to: Int64.self).pointee += 1
                return SQLITE_OK
            })
            // As in FTS5: a word in over half of the rows still counts a little.
            let value = log((Double(rows - matches) + 0.5) / (Double(matches) + 0.5))
            return value > 0 ? value : 1e-6
        }
        frequencies = Array(repeating: 0, count: inverseFrequencies.count)
        var statement: OpaquePointer?
        try Self.check(sqlite3_prepare_v2(
            database, "SELECT id, sz FROM search_text_docsize WHERE id >= ? ORDER BY id", -1, &statement, nil))
        guard let statement else { throw SearchDatabaseError.sqlite(SQLITE_ERROR) }
        lengths = statement
    }

    deinit { sqlite3_finalize(lengths) }

    /// Known to this connection only, never stored in the file, so every released version can open the index.
    static func register(on database: OpaquePointer) throws {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(database, "SELECT fts5(?)", -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        var api: UnsafeMutablePointer<fts5_api>?
        try withUnsafeMutablePointer(to: &api) { slot in
            try check(sqlite3_bind_pointer(statement, 1, slot, pointerType, nil))
            try check(sqlite3_step(statement), expected: SQLITE_ROW)
        }
        guard let api, let create = api.pointee.xCreateFunction else { throw SearchDatabaseError.unavailable }
        try check(create(api, name, UnsafeMutableRawPointer(database), score, nil))
    }

    private static let score: fts5_extension_function = { api, context, result, _, _ in
        guard let api = api?.pointee else { return sqlite3_result_error_code(result, SQLITE_ERROR) }
        do {
            let rank: SearchRank
            if let saved = api.xGetAuxdata(context, 0) {
                rank = Unmanaged<SearchRank>.fromOpaque(saved).takeUnretainedValue()
            } else {
                rank = try SearchRank(api, context, database: api.xUserData(context).map { OpaquePointer($0) })
                // FTS5 releases the object with the query, and also when this call fails.
                try check(api.xSetAuxdata(context, Unmanaged.passRetained(rank).toOpaque()) { saved in
                    if let saved { Unmanaged<SearchRank>.fromOpaque(saved).release() }
                })
            }
            sqlite3_result_double(result, try rank.score(api, context))
        } catch SearchDatabaseError.sqlite(let code) {
            sqlite3_result_error_code(result, code)
        } catch {
            sqlite3_result_error_code(result, SQLITE_ERROR)
        }
    }

    private func score(_ api: Fts5ExtensionApi, _ context: OpaquePointer?) throws -> Double {
        for phrase in frequencies.indices { frequencies[phrase] = 0 }
        var instances: Int32 = 0
        try Self.check(api.xInstCount(context, &instances))
        for instance in 0..<instances {
            var phrase: Int32 = 0
            var column: Int32 = 0
            var offset: Int32 = 0
            try Self.check(api.xInst(context, instance, &phrase, &column, &offset))
            frequencies[Int(phrase)] += column == 0 ? Self.titleWeight : 1
        }
        let length = Double(try length(of: api.xRowid(context)))
        var score = 0.0
        for (frequency, inverse) in zip(frequencies, inverseFrequencies) {
            let weight = Self.multiplyAdd(Self.k1, 1 - Self.b + Self.b * length / averageLength, frequency)
            score = Self.multiplyAdd(inverse, frequency * (Self.k1 + 1) / weight, score)
        }
        return -score
    }

    /// Rounds as the system's SQLite does, so equally good results keep the same order.
    private static func multiplyAdd(_ a: Double, _ b: Double, _ c: Double) -> Double {
        #if arch(arm64)
        c.addingProduct(a, b)
        #else
        c + a * b
        #endif
    }

    /// The number of words in a row, which FTS5 stores as one varint per column.
    private func length(of row: Int64) throws -> Int {
        var steps = 0
        while let id = current, id < row, steps < Self.maximumSteps {
            try step()
            steps += 1
        }
        if current != row {
            try Self.check(sqlite3_reset(lengths))
            try Self.check(sqlite3_bind_int64(lengths, 1, row))
            try step()
        }
        guard current == row, let bytes = sqlite3_column_blob(lengths, 1),
              let length = Self.length(in: UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(lengths, 1))))
        else {
            throw SearchDatabaseError.sqlite(SQLITE_CORRUPT)
        }
        return length
    }

    /// Nil unless the bytes are one varint for the title and one for the text, each in the 5 bytes a 32-bit number takes.
    static func length(in bytes: UnsafeRawBufferPointer) -> Int? {
        var total = 0
        var value = 0
        var columns = 0
        var width = 0
        for byte in bytes {
            value = value << 7 | Int(byte & 0x7f)
            width += 1
            guard width <= 5, value <= Int32.max else { return nil }
            if byte & 0x80 == 0 {
                total += value
                value = 0
                width = 0
                columns += 1
            }
        }
        return columns == 2 && bytes.last! & 0x80 == 0 ? total : nil
    }

    private func step() throws {
        let status = sqlite3_step(lengths)
        if status == SQLITE_DONE {
            current = nil
        } else {
            try Self.check(status, expected: SQLITE_ROW)
            current = sqlite3_column_int64(lengths, 0)
        }
    }

    private static func check(_ result: Int32, expected: Int32 = SQLITE_OK) throws {
        guard result == expected else { throw SearchDatabaseError.sqlite(result) }
    }
}
