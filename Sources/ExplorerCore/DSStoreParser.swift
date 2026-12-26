import Foundation

/// Read-only parser for macOS `.DS_Store` (`Bud1` / `DSDB`) files to extract Finder's
/// Put Back records (`ptbL` original parent path relative to volume root, `ptbN` original filename).
public enum DSStoreParser {
    public struct PutBackRecord: Equatable {
        public var location: String?
        public var name: String?

        public init(location: String? = nil, name: String? = nil) {
            self.location = location
            self.name = name
        }
    }

    /// Reads and parses Put Back records from a `.DS_Store` file on disk. Returns empty on any error.
    public static func putBackRecords(at url: URL) -> [String: PutBackRecord] {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return [:] }
        return parse(data: data)
    }

    /// Reconstructs the original URL for a trashed entry using Finder's `ptbL` / `ptbN` record.
    public static func resolveOriginalURL(
        trashedName: String,
        volumeRoot: URL,
        records: [String: PutBackRecord]
    ) -> URL? {
        guard let rec = records[trashedName], let rawLoc = rec.location else { return nil }
        let cleanLoc = rawLoc.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let origName = (rec.name?.isEmpty == false) ? rec.name! : trashedName
        var dir = volumeRoot.standardizedFileURL
        if !cleanLoc.isEmpty {
            dir = dir.appendingPathComponent(cleanLoc, isDirectory: true)
        }
        return dir.appendingPathComponent(origName).standardizedFileURL
    }

    /// Parses raw `.DS_Store` binary data and returns `[trashedFilename: PutBackRecord]`.
    /// Strictly bounds-checked so malformed or truncated inputs never trap.
    public static func parse(data: Data) -> [String: PutBackRecord] {
        // Minimum header is 36 bytes: 4-byte alignment + 4-byte "Bud1" + 3x4-byte root offset/size/offset + 16-byte reserved.
        guard data.count >= 36 else { return [:] }
        let bytes = [UInt8](data)

        guard readUInt32(bytes, at: 0) == 0x0000_0001 else { return [:] }
        guard readASCII(bytes, at: 4, count: 4) == "Bud1" else { return [:] }
        guard let rootOffset = readUInt32(bytes, at: 8),
              let rootSize = readUInt32(bytes, at: 12),
              let rootOffset2 = readUInt32(bytes, at: 16),
              rootOffset == rootOffset2 else { return [:] }

        let rootStart = 4 + Int(rootOffset)
        guard rootStart >= 36, rootSize >= 8, rootStart + Int(rootSize) <= bytes.count else { return [:] }

        guard let blockCountU32 = readUInt32(bytes, at: rootStart) else { return [:] }
        let blockCount = Int(blockCountU32)
        guard blockCount > 0, blockCount <= 65_536 else { return [:] }

        // Block address table is padded to multiples of 256 entries.
        let paddedBlocks = ((blockCount + 255) / 256) * 256
        let tableStart = rootStart + 8
        let tocStart = tableStart + paddedBlocks * 4
        guard tocStart + 4 <= rootStart + Int(rootSize) else { return [:] }

        var blockRanges: [(offset: Int, size: Int)] = []
        blockRanges.reserveCapacity(blockCount)
        for i in 0..<blockCount {
            guard let addr = readUInt32(bytes, at: tableStart + i * 4) else { return [:] }
            let sizeExp = Int(addr & 0x1F)
            let offset = Int(addr & ~0x1F)
            if addr == 0 {
                blockRanges.append((0, 0))
            } else if sizeExp >= 5 && sizeExp <= 28 {
                let sz = 1 << sizeExp
                let fileOff = 4 + offset
                blockRanges.append((fileOff, sz))
            } else {
                blockRanges.append((0, 0))
            }
        }

        // Parse TOC to find "DSDB" superblock ID.
        guard let tocCount = readUInt32(bytes, at: tocStart) else { return [:] }
        var pos = tocStart + 4
        var dsdbBlockID: Int?
        for _ in 0..<min(Int(tocCount), 256) {
            guard pos < bytes.count else { break }
            let nameLen = Int(bytes[pos])
            pos += 1
            guard pos + nameLen + 4 <= bytes.count else { break }
            let name = readASCII(bytes, at: pos, count: nameLen)
            pos += nameLen
            guard let bid = readUInt32(bytes, at: pos) else { break }
            pos += 4
            if name == "DSDB" {
                dsdbBlockID = Int(bid)
                break
            }
        }

        guard let superID = dsdbBlockID,
              superID >= 0, superID < blockRanges.count else { return [:] }
        let superRange = blockRanges[superID]
        guard superRange.size >= 20,
              superRange.offset >= 4,
              superRange.offset + superRange.size <= bytes.count else { return [:] }

        guard let treeRootID = readUInt32(bytes, at: superRange.offset) else { return [:] }

        var out: [String: PutBackRecord] = [:]
        var visited = Set<Int>()
        walkNode(
            blockID: Int(treeRootID),
            depth: 0,
            bytes: bytes,
            blockRanges: blockRanges,
            visited: &visited,
            records: &out
        )
        return out
    }

    private static func walkNode(
        blockID: Int,
        depth: Int,
        bytes: [UInt8],
        blockRanges: [(offset: Int, size: Int)],
        visited: inout Set<Int>,
        records: inout [String: PutBackRecord]
    ) {
        guard depth < 32, !visited.contains(blockID),
              blockID >= 0, blockID < blockRanges.count else { return }
        visited.insert(blockID)

        let range = blockRanges[blockID]
        guard range.size >= 8, range.offset >= 4, range.offset + range.size <= bytes.count else { return }
        let limit = range.offset + range.size

        guard let nextChild = readUInt32(bytes, at: range.offset),
              let countU32 = readUInt32(bytes, at: range.offset + 4) else { return }
        let count = Int(countU32)
        guard count <= 100_000 else { return }

        var pos = range.offset + 8
        let isInternal = nextChild != 0

        for _ in 0..<count {
            if isInternal {
                guard pos + 4 <= limit, let leftChild = readUInt32(bytes, at: pos) else { return }
                pos += 4
                walkNode(
                    blockID: Int(leftChild),
                    depth: depth + 1,
                    bytes: bytes,
                    blockRanges: blockRanges,
                    visited: &visited,
                    records: &records
                )
            }
            guard let nextPos = parseRecord(bytes: bytes, at: pos, limit: limit, records: &records) else { return }
            pos = nextPos
        }

        if isInternal {
            walkNode(
                blockID: Int(nextChild),
                depth: depth + 1,
                bytes: bytes,
                blockRanges: blockRanges,
                visited: &visited,
                records: &records
            )
        }
    }

    private static func parseRecord(
        bytes: [UInt8],
        at start: Int,
        limit: Int,
        records: inout [String: PutBackRecord]
    ) -> Int? {
        var pos = start
        guard pos + 4 <= limit, let nameUnits = readUInt32(bytes, at: pos) else { return nil }
        pos += 4
        let nameByteCount = Int(nameUnits) * 2
        guard nameByteCount >= 0, pos + nameByteCount + 8 <= limit else { return nil }
        let filename = readUTF16BE(bytes, at: pos, byteCount: nameByteCount)
        pos += nameByteCount

        guard let structID = readASCII(bytes, at: pos, count: 4),
              let dataType = readASCII(bytes, at: pos + 4, count: 4) else { return nil }
        pos += 8

        switch dataType {
        case "bool":
            guard pos + 1 <= limit else { return nil }
            pos += 1
        case "long", "shor", "type":
            guard pos + 4 <= limit else { return nil }
            pos += 4
        case "comp", "dutc":
            guard pos + 8 <= limit else { return nil }
            pos += 8
        case "blob":
            guard pos + 4 <= limit, let blobLen = readUInt32(bytes, at: pos) else { return nil }
            pos += 4
            let len = Int(blobLen)
            guard len >= 0, pos + len <= limit else { return nil }
            pos += len
        case "ustr":
            guard pos + 4 <= limit, let charCount = readUInt32(bytes, at: pos) else { return nil }
            pos += 4
            let byteLen = Int(charCount) * 2
            guard byteLen >= 0, pos + byteLen <= limit else { return nil }
            if let filename, structID == "ptbL" || structID == "ptbN" {
                if let str = readUTF16BE(bytes, at: pos, byteCount: byteLen) {
                    var rec = records[filename] ?? PutBackRecord()
                    if structID == "ptbL" { rec.location = str }
                    if structID == "ptbN" { rec.name = str }
                    records[filename] = rec
                }
            }
            pos += byteLen
        default:
            return nil
        }

        return pos
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readASCII(_ bytes: [UInt8], at offset: Int, count: Int) -> String? {
        guard offset >= 0, count >= 0, offset + count <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + count)], encoding: .ascii)
    }

    private static func readUTF16BE(_ bytes: [UInt8], at offset: Int, byteCount: Int) -> String? {
        guard offset >= 0, byteCount >= 0, byteCount % 2 == 0, offset + byteCount <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + byteCount)], encoding: .utf16BigEndian)
    }
}
