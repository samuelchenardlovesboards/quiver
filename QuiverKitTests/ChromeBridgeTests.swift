import XCTest
@testable import QuiverKit

/// LevelDB reading and Claude in Chrome account matching. Everything is written to a temp
/// folder by the small writers below; real Chrome data is never touched.
final class ChromeBridgeTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "quiver-chrome-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: writers (the format, kept minimal)

    static func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        out.append(UInt8(v))
        return out
    }
    static func fixed(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xff) } }
    static func str(_ s: String) -> [UInt8] { Array(s.utf8) }
    static func json(_ s: String) -> [UInt8] { str("\"\(s)\"") }

    /// One log file; each batch is one full record.
    static func logFile(_ batches: [(seq: UInt64, ops: [(key: String, value: [UInt8]?)])]) -> [UInt8] {
        var out: [UInt8] = []
        for b in batches {
            var rec = fixed(b.seq, 8) + fixed(UInt64(b.ops.count), 4)
            for op in b.ops {
                if let v = op.value {
                    rec += [1] + varint(UInt64(op.key.utf8.count)) + str(op.key) + varint(UInt64(v.count)) + v
                } else {
                    rec += [0] + varint(UInt64(op.key.utf8.count)) + str(op.key)
                }
            }
            out += [0, 0, 0, 0] + fixed(UInt64(rec.count), 2) + [1] + rec
        }
        return out
    }

    /// Raw Snappy using literals only (valid Snappy, just not smaller).
    static func snappyLiterals(_ data: [UInt8]) -> [UInt8] {
        var out = varint(UInt64(data.count))
        var i = 0
        while i < data.count {
            let n = min(60, data.count - i)
            out.append(UInt8((n - 1) << 2))
            out += data[i..<(i + n)]
            i += n
        }
        return out
    }

    static func block(_ entries: [([UInt8], [UInt8])]) -> [UInt8] {
        var out: [UInt8] = []
        for (k, v) in entries { out += varint(0) + varint(UInt64(k.count)) + varint(UInt64(v.count)) + k + v }
        return out + fixed(0, 4) + fixed(1, 4)     // one restart at 0
    }

    /// One table file with a single data block.
    static func tableFile(_ entries: [(key: String, seq: UInt64, value: [UInt8]?)], snappy: Bool) -> [UInt8] {
        let keyed = entries.map { e -> ([UInt8], [UInt8]) in
            (str(e.key) + fixed(e.seq << 8 | (e.value == nil ? 0 : 1), 8), e.value ?? [])
        }
        var file: [UInt8] = []
        func put(_ contents: [UInt8], compress: Bool) -> (Int, Int) {
            let stored = compress ? snappyLiterals(contents) : contents
            let at = file.count
            file += stored + [compress ? 1 : 0] + [0, 0, 0, 0]
            return (at, stored.count)
        }
        let data = put(block(keyed), compress: snappy)
        let meta = put(fixed(0, 4), compress: false)           // empty metaindex block
        let index = put(block([(keyed.last!.0, varint(UInt64(data.0)) + varint(UInt64(data.1)))]), compress: false)
        var footer = varint(UInt64(meta.0)) + varint(UInt64(meta.1)) + varint(UInt64(index.0)) + varint(UInt64(index.1))
        footer += Array(repeating: 0, count: 40 - footer.count)
        return file + footer + fixed(LevelDB.tableMagic, 8)
    }

    func write(_ bytes: [UInt8], _ name: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(bytes).write(to: folder.appending(path: name))
    }

    // MARK: tests

    func testSnappyLiteralsAndOverlappingCopy() throws {
        // "abcd" then copy length 8 from 4 back -> "abcdabcdabcd"
        let stream: [UInt8] = [12, (4 - 1) << 2] + Array("abcd".utf8) + [UInt8((8 - 4) << 2 | 1), 4]
        XCTAssertEqual(String(decoding: try LevelDB.snappyDecompress(stream), as: UTF8.self), "abcdabcdabcd")
        let long = Array(String(repeating: "quiver-", count: 40).utf8)
        XCTAssertEqual(try LevelDB.snappyDecompress(Self.snappyLiterals(long)), long)
        XCTAssertThrowsError(try LevelDB.snappyDecompress([4, 17, 9]))     // copy reaching before the start
    }

    func testLogNewestWinsAndDeletesRemove() throws {
        let f = root.appending(path: "db")
        try write(Self.logFile([
            (1, [("a", Self.json("one")), ("b", Self.json("keep"))]),
            (3, [("a", Self.json("two"))]),
            (4, [("b", nil)]),
        ]), "000003.log", in: f)
        let kv = LevelDB.read(folder: f)
        XCTAssertEqual(kv[Data("a".utf8)], Data(Self.json("two")))
        XCTAssertNil(kv[Data("b".utf8)])
    }

    func testTablePlainAndSnappyBlocksAndLogOverridesTable() throws {
        let f = root.appending(path: "db")
        try write(Self.tableFile([("accountUuid", 5, Self.json("old")), ("name", 6, Self.json("Work"))], snappy: false), "000005.ldb", in: f)
        try write(Self.tableFile([("other", 7, Self.json(String(repeating: "x", count: 200)))], snappy: true), "000007.ldb", in: f)
        try write(Self.logFile([(9, [("accountUuid", Self.json("new"))])]), "000009.log", in: f)
        try write(Array("not a table at all, just junk bytes that are long enough to have a footer".utf8), "000002.ldb", in: f)
        let kv = LevelDB.read(folder: f)
        XCTAssertEqual(kv[Data("accountUuid".utf8)], Data(Self.json("new")))
        XCTAssertEqual(kv[Data("name".utf8)], Data(Self.json("Work")))
        XCTAssertEqual(kv[Data("other".utf8)]?.count, 202)
    }

    func testTruncatedLogTailIsIgnored() throws {
        let f = root.appending(path: "db")
        var bytes = Self.logFile([(1, [("k", Self.json("v"))]), (2, [("k", Self.json("half-written"))])])
        bytes.removeLast(5)
        try write(bytes, "000001.log", in: f)
        XCTAssertEqual(LevelDB.read(folder: f)[Data("k".utf8)], Data(Self.json("v")))
    }

    func testClaudeExtensionStateAndMatching() throws {
        let home = root.appending(path: "home")
        let env = QuiverEnvironment(home: home)
        let a = "AAAA1111-0000-4000-8000-000000000001", b = "bbbb2222-0000-4000-8000-000000000002"
        func chromeProfile(_ dir: String, account: String?, name: String) throws {
            let p = env.chromeDataDir.appending(path: dir)
            try FileManager.default.createDirectory(at: p.appending(path: "Extensions/\(Chrome.claudeExtensionID)"), withIntermediateDirectories: true)
            var ops: [(key: String, value: [UInt8]?)] = [("bridgeDefaultDisplayName", Self.json(name))]
            if let account { ops.append(("accountUuid", Self.json(account))) }
            try write(Self.logFile([(1, ops)]), "000001.log", in: p.appending(path: "Local Extension Settings/\(Chrome.claudeExtensionID)"))
        }
        try chromeProfile("Profile 1", account: a, name: "Older Mac")
        try chromeProfile("Profile 2", account: a, name: "Newer Mac")
        try chromeProfile("Profile 3", account: b, name: "Work")
        try chromeProfile("Profile 4", account: nil, name: "Signed out")
        try FileManager.default.createDirectory(at: env.chromeDataDir.appending(path: "Profile 5"), withIntermediateDirectories: true)
        try writeJSONObject(["profile": ["info_cache": [
            "Profile 1": ["name": "Personal", "active_time": 100.0],
            "Profile 2": ["name": "Personal", "active_time": 200.0],
            "Profile 3": ["name": "Work", "active_time": 50.0],
            "Profile 4": ["name": "Spare"],
            "Profile 5": ["name": "No extension"],
        ]]], to: env.chromeLocalState)

        let all = Chrome.profiles(env)
        let byDir = Dictionary(uniqueKeysWithValues: all.map { ($0.dir, $0) })
        XCTAssertEqual(byDir["Profile 1"]?.claudeAccount, a.lowercased())
        XCTAssertEqual(byDir["Profile 3"]?.claudeBrowserName, "Work")
        XCTAssertNil(byDir["Profile 4"]?.claudeAccount)
        XCTAssertEqual(byDir["Profile 4"]?.hasClaudeExtension, true)
        XCTAssertEqual(byDir["Profile 5"]?.hasClaudeExtension, false)
        XCTAssertEqual(all.signedIn(to: a).map(\.dir), ["Profile 2", "Profile 1"])   // most recent first, any case
        XCTAssertEqual(all.signedIn(to: b).map(\.dir), ["Profile 3"])
        XCTAssertEqual(all.signedIn(to: nil), [])
    }

    func testProfileFileWithoutNewFieldsStillLoads() throws {
        let json = ##"{"version":1,"profiles":[{"id":"6B1E5A2C-6E0B-4F65-9B57-1D0C6F6B9C11","name":"Main","colorHex":"#3478F6","isMain":true,"dataDirPath":"/tmp/x","hideFromFloatingBar":false,"createdAt":0}]}"##
        let decoder = JSONDecoder()
        let file = try decoder.decode(ProfileFile.self, from: Data(json.utf8))
        XCTAssertNil(file.profiles.first?.expectedAccount)
        XCTAssertNil(file.profiles.first?.chromeLinkSettled)
    }
}
