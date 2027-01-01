import Foundation
import SQLite3

struct LibraryPhoto: Equatable, Identifiable, Sendable {
    let id: String
    let modified: Date?
    let created: Date?
    let width: Int
    let height: Int
}

struct LibraryMatchGroup: Identifiable, Sendable {
    fileprivate let scanID: UUID
    let id: Int64
    let keeper: LibraryPhoto
    let count: Int
}

enum PhotoReviewError: LocalizedError {
    case index, changed, unavailable, permission, selection
    var errorDescription: String? {
        switch self {
        case .index: "Could not read or update the temporary photo index."
        case .changed: "A photo changed or is no longer available. Scan the library again."
        case .unavailable: "This full-size photo isn't available locally. Open it in Photos to download it first."
        case .permission: "Allow Photos access for Naveway in System Settings."
        case .selection: "Choose similar photos from this group and keep its reference photo."
        }
    }
}

// SQLite's temporary database automatically disappears when the connection closes.
// Only signatures and PhotoKit identifiers enter the index; image pixels stay in memory.
final class PhotoLibraryIndex {
    private let db: OpaquePointer
    private let scanID = UUID()
    private static let bands = (0..<6).map { "b\($0)" }
    init() throws {
        var connection: OpaquePointer?
        guard sqlite3_open("", &connection) == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw PhotoReviewError.index
        }
        db = connection
        try execute("PRAGMA cache_size=-2048")
        try execute("CREATE TABLE g (id INTEGER PRIMARY KEY, keeper TEXT NOT NULL, n INTEGER NOT NULL, hash INTEGER, aspect REAL, r INTEGER, g INTEGER, b INTEGER, blocks BLOB, b0 INTEGER,b1 INTEGER,b2 INTEGER,b3 INTEGER,b4 INTEGER,b5 INTEGER)")
        try execute("CREATE TABLE p (id TEXT PRIMARY KEY, groupID INTEGER NOT NULL, modified REAL, created REAL, w INTEGER, h INTEGER)")
        try execute("CREATE INDEX pg ON p(groupID,id)")
        try execute("CREATE INDEX ng ON g(n)")
        for band in Self.bands { try execute("CREATE INDEX index_\(band) ON g(\(band))") }
    }
    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw PhotoReviewError.index }
    }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw PhotoReviewError.index }
        defer { sqlite3_finalize(s) }
        return try body(s)
    }
    private func bind(_ text: String, _ s: OpaquePointer, _ pos: Int32) {
        _ = sqlite3_bind_text(s, pos, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    private func advance(_ s: OpaquePointer) throws -> Bool {
        switch sqlite3_step(s) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw PhotoReviewError.index
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN")
        do { try body(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }

    func insert(_ item: LibraryPhoto, signature sig: PhotoSignature) throws {
        guard sig.color.count == 3, sig.blockColors.count == 12 else { throw PhotoReviewError.index }
        // Hamming distance <= 5 guarantees that at least one of six disjoint bands is equal.
        let bands = (0..<6).map { Int64((sig.difference >> ($0 * 11)) & 0x7ff) }
        let whereBand = Self.bands.map { "\($0)=?" }.joined(separator: " OR ")
        let match: Int64? = try statement("SELECT id,hash,aspect,r,g,b,blocks FROM g WHERE (\(whereBand)) AND aspect BETWEEN ? AND ? AND r BETWEEN ? AND ? AND g BETWEEN ? AND ? AND b BETWEEN ? AND ?") { s in
            for (offset, value) in bands.enumerated() { sqlite3_bind_int64(s, Int32(offset + 1), value) }
            sqlite3_bind_double(s, 7, sig.aspect * exp(-0.12))
            sqlite3_bind_double(s, 8, sig.aspect * exp(0.12))
            for i in 0..<3 {
                sqlite3_bind_int(s, Int32(9 + i * 2), Int32(sig.color[i] - 24))
                sqlite3_bind_int(s, Int32(10 + i * 2), Int32(sig.color[i] + 24))
            }
            while try advance(s) {
                try Task.checkCancellation()
                guard sqlite3_column_bytes(s, 6) == 12, let raw = sqlite3_column_blob(s, 6) else { throw PhotoReviewError.index }
                let blocks = UnsafeBufferPointer(start: raw.assumingMemoryBound(to: UInt8.self), count: 12).map(Int.init)
                let candidate = PhotoSignature(difference: UInt64(bitPattern: sqlite3_column_int64(s, 1)), aspect: sqlite3_column_double(s, 2),
                                               color: (3...5).map { Int(sqlite3_column_int(s, Int32($0))) }, blockColors: blocks)
                if sig.resembles(candidate) { return sqlite3_column_int64(s, 0) }
            }
            return nil
        }
        let group: Int64
        if let match {
            group = match
            try statement("UPDATE g SET n=n+1 WHERE id=?") { s in sqlite3_bind_int64(s, 1, group); _ = try advance(s) }
        } else {
            try statement("INSERT INTO g(keeper,n,hash,aspect,r,g,b,blocks,b0,b1,b2,b3,b4,b5) VALUES(?,1,?,?,?,?,?,?,?,?,?,?,?,?)") { s in
                bind(item.id, s, 1)
                sqlite3_bind_int64(s, 2, Int64(bitPattern: sig.difference))
                sqlite3_bind_double(s, 3, sig.aspect)
                for i in 0..<3 { sqlite3_bind_int(s, Int32(4+i), Int32(sig.color[i])) }
                let blocks = sig.blockColors.map { UInt8(clamping: $0) }
                _ = blocks.withUnsafeBytes { sqlite3_bind_blob(s, 7, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                for (i, value) in bands.enumerated() { sqlite3_bind_int64(s, Int32(8+i), value) }
                _ = try advance(s)
            }
            group = sqlite3_last_insert_rowid(db)
        }
        try statement("INSERT INTO p VALUES(?,?,?,?,?,?)") { s in
            bind(item.id, s, 1); sqlite3_bind_int64(s, 2, group)
            if let modified = item.modified { sqlite3_bind_double(s, 3, modified.timeIntervalSinceReferenceDate) }
            if let created = item.created { sqlite3_bind_double(s, 4, created.timeIntervalSinceReferenceDate) }
            sqlite3_bind_int64(s, 5, Int64(item.width)); sqlite3_bind_int64(s, 6, Int64(item.height))
            _ = try advance(s)
        }
    }

    private func photo(_ s: OpaquePointer, at i: Int32) -> LibraryPhoto {
        func date(_ col: Int32) -> Date? {
            sqlite3_column_type(s, col) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(s, col))
        }
        return LibraryPhoto(id: String(cString: sqlite3_column_text(s, i)), modified: date(i+1), created: date(i+2),
                            width: Int(sqlite3_column_int64(s, i+3)), height: Int(sqlite3_column_int64(s, i+4)))
    }

    func groups(after cursor: Int64 = 0, limit: Int = 12) throws -> [LibraryMatchGroup] {
        try statement("SELECT g.id,n,p.id,modified,created,w,h FROM g JOIN p ON p.id=g.keeper WHERE n>1 AND g.id>? ORDER BY g.id LIMIT ?") { s in
            sqlite3_bind_int64(s, 1, cursor); sqlite3_bind_int(s, 2, Int32(clamping: min(100,max(0,limit))))
            var result: [LibraryMatchGroup] = []
            while try advance(s) {
                result.append(.init(scanID: scanID, id: sqlite3_column_int64(s, 0),
                                    keeper: photo(s, at: 2), count: Int(sqlite3_column_int64(s, 1))))
            }
            return result
        }
    }

    func members(_ group: LibraryMatchGroup, after cursor: String = "", limit: Int = 30) throws -> [LibraryPhoto] {
        // Group row numbers start over for each temporary database, including
        // after the user changes which photos Naveway is allowed to see.
        guard group.scanID == scanID else { throw PhotoReviewError.changed }
        return try statement("SELECT id,modified,created,w,h FROM p WHERE groupID=? AND id!=? AND id>? ORDER BY id LIMIT ?") { s in
            sqlite3_bind_int64(s, 1, group.id); bind(group.keeper.id,s,2); bind(cursor,s,3); sqlite3_bind_int(s, 4, Int32(clamping:min(100,max(0,limit))))
            var result: [LibraryPhoto] = []
            while try advance(s) { result.append(photo(s,at:0)) }
            return result
        }
    }
}
