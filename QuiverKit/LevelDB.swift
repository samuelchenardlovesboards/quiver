import Foundation

/// A small LevelDB reader, enough for Chrome's extension storage
/// (`<Chrome profile>/Local Extension Settings/<extension id>`) and Claude's Local Storage.
///
/// It reads table files (`.ldb`/`.sst`, plain or Snappy blocks) and the write-ahead log (`.log`),
/// and keeps the newest value of each key by sequence number. Reading never takes the lock, and
/// skips anything it can't parse (Chrome may be writing at the same time).
///
/// `append` is the only write: one batch added to the end of the current log, the same way LevelDB
/// itself writes, so the database replays it the next time it opens. Only call it while nothing
/// has the database open.
public enum LevelDB {
    public struct Entry: Equatable, Sendable {
        public var key: Data
        public var value: Data?        // nil = the key was deleted
        public var sequence: UInt64
    }

    enum ParseError: Error { case truncated, corrupt }

    /// The newest live value of every key in the folder.
    public static func read(folder: URL) -> [Data: Data] {
        var newest: [Data: (seq: UInt64, value: Data?)] = [:]
        for file in FileManager.default.children(of: folder) {
            let ext = file.pathExtension.lowercased()
            guard ext == "ldb" || ext == "sst" || ext == "log",
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            let entries = ext == "log" ? logEntries([UInt8](data)) : ((try? tableEntries([UInt8](data))) ?? [])
            for e in entries where newest[e.key].map({ $0.seq <= e.sequence }) ?? true {
                newest[e.key] = (e.sequence, e.value)
            }
        }
        return newest.compactMapValues { $0.value }
    }

    // MARK: Byte reading

    struct Reader {
        let bytes: [UInt8]
        var pos: Int
        let end: Int

        init(_ bytes: [UInt8], from: Int = 0, to: Int? = nil) {
            self.bytes = bytes
            pos = from
            end = to ?? bytes.count
        }

        var atEnd: Bool { pos >= end }

        mutating func byte() throws -> UInt8 {
            guard pos < end else { throw ParseError.truncated }
            defer { pos += 1 }
            return bytes[pos]
        }

        mutating func varint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let b = try byte()
                result |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return result }
                shift += 7
                if shift > 63 { throw ParseError.corrupt }
            }
        }

        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, pos + n <= end else { throw ParseError.truncated }
            defer { pos += n }
            return bytes[pos..<(pos + n)]
        }

        mutating func lengthPrefixed() throws -> ArraySlice<UInt8> {
            try take(Int(clamping: try varint()))
        }

        mutating func fixed32() throws -> UInt32 {
            let s = try take(4)
            return s.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func fixed64() throws -> UInt64 {
            let s = try take(8)
            return s.reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }
    }

    // MARK: Snappy

    /// Decompresses a raw Snappy block (the format LevelDB uses for compressed table blocks).
    public static func snappyDecompress(_ input: [UInt8]) throws -> [UInt8] {
        var r = Reader(input)
        let length = Int(clamping: try r.varint())
        guard length < 64 << 20 else { throw ParseError.corrupt }
        var out: [UInt8] = []
        out.reserveCapacity(length)
        while !r.atEnd {
            let tag = try r.byte()
            switch tag & 3 {
            case 0:
                var len = Int(tag >> 2)
                if len >= 60 {
                    let extra = len - 59
                    let s = try r.take(extra)
                    len = s.reversed().reduce(0) { $0 << 8 | Int($1) }
                }
                out.append(contentsOf: try r.take(len + 1))
            default:
                let len: Int
                let offset: Int
                switch tag & 3 {
                case 1:
                    len = Int((tag >> 2) & 7) + 4
                    offset = Int(tag >> 5) << 8 | Int(try r.byte())
                case 2:
                    len = Int(tag >> 2) + 1
                    let s = try r.take(2)
                    offset = Int(s[s.startIndex]) | Int(s[s.startIndex + 1]) << 8
                default:
                    len = Int(tag >> 2) + 1
                    offset = Int(try r.fixed32())
                }
                guard offset > 0, offset <= out.count else { throw ParseError.corrupt }
                let start = out.count - offset
                for i in 0..<len { out.append(out[start + i]) }   // copies may overlap
            }
        }
        guard out.count == length else { throw ParseError.corrupt }
        return out
    }

    // MARK: Tables (.ldb)

    static let tableMagic: UInt64 = 0xdb4775248b80fb57

    static func tableEntries(_ file: [UInt8]) throws -> [Entry] {
        guard file.count >= 48 else { throw ParseError.truncated }
        var footer = Reader(file, from: file.count - 48)
        _ = try footer.varint(); _ = try footer.varint()          // metaindex handle
        let indexOffset = Int(clamping: try footer.varint())
        let indexSize = Int(clamping: try footer.varint())
        var magicReader = Reader(file, from: file.count - 8)
        guard try magicReader.fixed64() == tableMagic else { throw ParseError.corrupt }

        var out: [Entry] = []
        for (_, handle) in try blockEntries(try blockContents(file, offset: indexOffset, size: indexSize)) {
            var h = Reader(Array(handle))
            let offset = Int(clamping: try h.varint())
            let size = Int(clamping: try h.varint())
            guard let block = try? blockContents(file, offset: offset, size: size),
                  let entries = try? blockEntries(block) else { continue }
            for (internalKey, value) in entries {
                guard internalKey.count >= 8 else { continue }
                let userKey = internalKey.prefix(internalKey.count - 8)
                var t = Reader(Array(internalKey.suffix(8)))
                let tag = try t.fixed64()
                let kind = tag & 0xff
                out.append(Entry(key: Data(userKey), value: kind == 1 ? Data(value) : nil, sequence: tag >> 8))
            }
        }
        return out
    }

    /// A block's bytes, decompressed. Each block is followed by a type byte and a 4-byte checksum.
    static func blockContents(_ file: [UInt8], offset: Int, size: Int) throws -> [UInt8] {
        guard offset >= 0, size >= 0, offset + size + 5 <= file.count else { throw ParseError.truncated }
        let raw = Array(file[offset..<(offset + size)])
        switch file[offset + size] {
        case 0: return raw
        case 1: return try snappyDecompress(raw)
        default: throw ParseError.corrupt                   // other compressions: not used by Chrome
        }
    }

    /// Key/value pairs of one block (keys share prefixes with the previous key).
    static func blockEntries(_ block: [UInt8]) throws -> [([UInt8], ArraySlice<UInt8>)] {
        guard block.count >= 4 else { throw ParseError.truncated }
        var tail = Reader(block, from: block.count - 4)
        let restarts = Int(try tail.fixed32())
        let dataEnd = block.count - 4 - restarts * 4
        guard dataEnd >= 0 else { throw ParseError.corrupt }
        var r = Reader(block, from: 0, to: dataEnd)
        var key: [UInt8] = []
        var out: [([UInt8], ArraySlice<UInt8>)] = []
        while !r.atEnd {
            let shared = Int(clamping: try r.varint())
            let unshared = Int(clamping: try r.varint())
            let valueLength = Int(clamping: try r.varint())
            guard shared <= key.count else { throw ParseError.corrupt }
            key = Array(key.prefix(shared)) + (try r.take(unshared))
            out.append((key, try r.take(valueLength)))
        }
        return out
    }

    // MARK: Write-ahead log (.log)

    static let logBlockSize = 32768

    static func logEntries(_ file: [UInt8]) -> [Entry] {
        var out: [Entry] = []
        for record in logRecords(file) {
            guard let batch = try? batchEntries(record) else { continue }
            out += batch
        }
        return out
    }

    /// Joins the log's physical fragments (full / first / middle / last) into whole records.
    static func logRecords(_ file: [UInt8]) -> [[UInt8]] {
        var records: [[UInt8]] = []
        var pending: [UInt8]? = nil
        var pos = 0
        while pos + 7 <= file.count {
            let leftInBlock = logBlockSize - pos % logBlockSize
            if leftInBlock < 7 { pos += leftInBlock; continue }
            let length = Int(file[pos + 4]) | Int(file[pos + 5]) << 8
            let type = file[pos + 6]
            let start = pos + 7
            guard start + length <= file.count, length <= leftInBlock - 7 else { break }
            let payload = Array(file[start..<(start + length)])
            pos = start + length
            switch type {
            case 1: records.append(payload); pending = nil
            case 2: pending = payload
            case 3: pending? += payload
            case 4:
                if let p = pending { records.append(p + payload) }
                pending = nil
            default:
                pos += leftInBlock - 7 - length   // zero padding: skip to the next block
            }
        }
        return records
    }

    /// A write batch: 8-byte sequence, 4-byte count, then puts (1) and deletes (0).
    static func batchEntries(_ record: [UInt8]) throws -> [Entry] {
        var r = Reader(record)
        var seq = try r.fixed64()
        let count = try r.fixed32()
        var out: [Entry] = []
        for _ in 0..<count {
            let kind = try r.byte()
            let key = Data(try r.lengthPrefixed())
            switch kind {
            case 1: out.append(Entry(key: key, value: Data(try r.lengthPrefixed()), sequence: seq))
            case 0: out.append(Entry(key: key, value: nil, sequence: seq))
            default: throw ParseError.corrupt
            }
            seq += 1
        }
        return out
    }

    // MARK: Writing (append one batch to the log)

    public enum WriteError: Error, Equatable {
        case noManifest, badManifest, noLog, inUse, nothingToWrite
    }

    struct Manifest: Equatable {
        var logNumber: UInt64 = 0
        var prevLogNumber: UInt64 = 0
        var lastSequence: UInt64 = 0
    }

    /// The log number and last sequence from the MANIFEST that CURRENT names.
    static func manifest(folder: URL) throws -> Manifest {
        guard let current = try? String(contentsOf: folder.appending(path: "CURRENT"), encoding: .utf8) else { throw WriteError.noManifest }
        let name = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.hasPrefix("MANIFEST-"), !name.contains("/"),
              let data = try? Data(contentsOf: folder.appending(path: name)) else { throw WriteError.noManifest }
        var m = Manifest()
        var sawSequence = false
        for record in logRecords([UInt8](data)) {
            var r = Reader(record)
            while !r.atEnd {
                switch try r.varint() {
                case 1: _ = try r.lengthPrefixed()                                  // comparator
                case 2: m.logNumber = try r.varint()
                case 3: _ = try r.varint()                                          // next file number
                case 4: m.lastSequence = try r.varint(); sawSequence = true
                case 5: _ = try r.varint(); _ = try r.lengthPrefixed()              // compact pointer
                case 6: _ = try r.varint(); _ = try r.varint()                      // deleted file
                case 7: _ = try r.varint(); _ = try r.varint(); _ = try r.varint()  // new file
                        _ = try r.lengthPrefixed(); _ = try r.lengthPrefixed()
                case 9: m.prevLogNumber = try r.varint()
                default: throw WriteError.badManifest                               // unknown: don't guess
                }
            }
        }
        guard sawSequence else { throw WriteError.badManifest }
        return m
    }

    static func fileNumber(_ url: URL) -> UInt64? { UInt64(url.deletingPathExtension().lastPathComponent) }

    /// The batch bytes: sequence, count, then each put (1) or delete (0).
    static func batch(sequence: UInt64, puts: [(Data, Data)], deletes: [Data]) -> [UInt8] {
        var out: [UInt8] = []
        func fixed(_ v: UInt64, _ n: Int) { for i in 0..<n { out.append(UInt8((v >> (8 * UInt64(i))) & 0xff)) } }
        func varint(_ v: Int) { var v = UInt64(v); while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }; out.append(UInt8(v)) }
        func bytes(_ d: Data) { varint(d.count); out.append(contentsOf: d) }
        fixed(sequence, 8)
        fixed(UInt64(puts.count + deletes.count), 4)
        for d in deletes { out.append(0); bytes(d) }
        for (k, v) in puts { out.append(1); bytes(k); bytes(v) }
        return out
    }

    /// Log fragments for `payload`, starting `offset` bytes into the file.
    static func logFragments(_ payload: [UInt8], offset: Int) -> [UInt8] {
        var out: [UInt8] = []
        var pos = offset
        var left = payload[...]
        var first = true
        repeat {
            let room = logBlockSize - pos % logBlockSize
            if room < 7 {                                   // too small for a header: pad
                out += [UInt8](repeating: 0, count: room)
                pos += room
                continue
            }
            let n = min(room - 7, left.count)
            let last = n == left.count
            let type: UInt8 = first && last ? 1 : first ? 2 : last ? 4 : 3
            let piece = Array(left.prefix(n))
            let crc = maskCRC(crc32c([type] + piece))
            for i in 0..<4 { out.append(UInt8((crc >> (8 * UInt32(i))) & 0xff)) }
            out += [UInt8(n & 0xff), UInt8(n >> 8), type]
            out += piece
            pos += 7 + n
            left = left.dropFirst(n)
            first = false
        } while !left.isEmpty
        return out
    }

    /// Adds one batch at the end of the current log. Throws, and writes nothing, if the folder
    /// isn't a LevelDB it understands, has no log, or is locked by a running program.
    public static func append(folder: URL, puts: [(Data, Data)], deletes: [Data]) throws {
        guard !puts.isEmpty || !deletes.isEmpty else { throw WriteError.nothingToWrite }
        let lock = open(folder.appending(path: "LOCK").path, O_RDWR)
        if lock >= 0 {
            defer { close(lock) }
            var fl = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
            if fcntl(lock, F_GETLK, &fl) == 0, fl.l_type != Int16(F_UNLCK) { throw WriteError.inUse }
            if flock(lock, LOCK_EX | LOCK_NB) != 0 { throw WriteError.inUse }
            defer { flock(lock, LOCK_UN) }
        }
        let m = try manifest(folder: folder)
        let logs = FileManager.default.children(of: folder)
            .filter { $0.pathExtension == "log" }
            .compactMap { url in fileNumber(url).map { (url, $0) } }
            .filter { $0.1 >= m.logNumber || $0.1 == m.prevLogNumber }
            .sorted { $0.1 < $1.1 }
        guard let current = logs.last?.0 else { throw WriteError.noLog }
        var lastSeq = m.lastSequence
        for (url, _) in logs {
            guard let data = try? Data(contentsOf: url) else { continue }
            for record in logRecords([UInt8](data)) where record.count >= 12 {
                var r = Reader(record)
                let seq = try r.fixed64(), count = UInt64(try r.fixed32())
                if count > 0 { lastSeq = max(lastSeq, seq + count - 1) }
            }
        }
        let handle = try FileHandle(forWritingTo: current)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let bytes = logFragments(batch(sequence: lastSeq + 1, puts: puts, deletes: deletes), offset: Int(end))
        try handle.write(contentsOf: Data(bytes))
        try handle.synchronize()
    }

    // MARK: CRC-32C (Castagnoli), as LevelDB checks every log fragment

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? (c >> 1) ^ 0x82F63B78 : c >> 1 }
        return c
    }

    static func crc32c(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xffffffff
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xffffffff
    }

    static func maskCRC(_ c: UInt32) -> UInt32 { ((c >> 15) | (c << 17)) &+ 0xa282ead8 }
}
