import Foundation

enum SQLiteFileHeader {
    // Inspect the already-open file without opening a SQLite connection or
    // touching journals. This only checks the header and complete page lengths.
    // https://www.sqlite.org/fileformat2.html#the_database_header
    static func matches(_ input: FileHandle, bytes: Int64) throws -> Bool {
        guard bytes >= 512, let data = try input.read(upToCount: 100), data.count == 100,
              data.starts(with: "SQLite format 3\0".utf8) else { return false }
        let header = Array(data)
        func word(_ offset: Int) -> Int64 {
            header[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int64($1) }
        }
        let encodedSize = Int64(header[16]) << 8 | Int64(header[17])
        let pageSize = encodedSize == 1 ? 65_536 : encodedSize
        // A newer write version may still permit reads. Empty SQLite files
        // initialized with VACUUM can have zero schema format and encoding.
        guard pageSize >= 512, pageSize.nonzeroBitCount == 1, bytes.isMultiple(of: pageSize),
              header[18] != 0, (1...2).contains(header[19]), word(44) <= 4, word(56) <= 3,
              pageSize - Int64(header[20]) >= 480,
              header[21...23].elementsEqual([64, 32, 32]) else { return false }

        // Older writers may leave a stale page count. Use it only when the
        // version-valid-for number agrees with the current change counter.
        guard header[24..<28].elementsEqual(header[92..<96]) else { return true }
        return word(28) <= bytes / pageSize
    }
}
