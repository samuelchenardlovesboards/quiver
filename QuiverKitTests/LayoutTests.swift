import XCTest
@testable import QuiverKit

final class LevelDBWriteTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "ldb-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func varint(_ v: UInt64) -> [UInt8] { var v = v; var o: [UInt8] = []; while v >= 0x80 { o.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }; o.append(UInt8(v)); return o }

    /// A tiny database: MANIFEST (log 5, last sequence 100) and 000005.log with one put at 101.
    func makeDB(extraManifestTag: UInt8? = nil) throws {
        let cmp = Array("leveldb.BytewiseComparator".utf8)
        var edit: [UInt8] = [1]
        edit += varint(UInt64(cmp.count))
        edit += cmp
        for (tag, value) in [(UInt8(2), UInt64(5)), (3, 7), (4, 100)] { edit.append(tag); edit += varint(value) }
        if let t = extraManifestTag { edit.append(t); edit += varint(1) }
        try Data(LevelDB.logFragments(edit, offset: 0)).write(to: dir.appending(path: "MANIFEST-000004"))
        try Data("MANIFEST-000004\n".utf8).write(to: dir.appending(path: "CURRENT"))
        let batch = LevelDB.batch(sequence: 101, puts: [(Data("a".utf8), Data("1".utf8)), (Data("c".utf8), Data("old".utf8))], deletes: [])
        try Data(LevelDB.logFragments(batch, offset: 0)).write(to: dir.appending(path: "000005.log"))
    }

    func testCRC32CKnownValue() {
        XCTAssertEqual(LevelDB.crc32c(Array("123456789".utf8)), 0xE3069283)
    }

    func testAppendIsReadBackAsNewest() throws {
        try makeDB()
        XCTAssertEqual(LevelDB.read(folder: dir)[Data("a".utf8)], Data("1".utf8))
        let big = Data((0..<70_000).map { UInt8($0 % 251) })       // spans three log blocks
        try LevelDB.append(folder: dir, puts: [(Data("a".utf8), Data("2".utf8)), (Data("b".utf8), big)], deletes: [Data("c".utf8)])
        let kv = LevelDB.read(folder: dir)
        XCTAssertEqual(kv[Data("a".utf8)], Data("2".utf8))
        XCTAssertEqual(kv[Data("b".utf8)], big)
        XCTAssertNil(kv[Data("c".utf8)])
        // The new batch follows the newest sequence in the log (101 + 2 entries).
        let records = LevelDB.logRecords([UInt8](try Data(contentsOf: dir.appending(path: "000005.log"))))
        XCTAssertEqual(records.count, 2)
        var r = LevelDB.Reader(records[1])
        XCTAssertEqual(try r.fixed64(), 103)
    }

    func testEveryFragmentHasAValidChecksum() throws {
        try makeDB()
        try LevelDB.append(folder: dir, puts: [(Data("b".utf8), Data(repeating: 7, count: 40_000))], deletes: [])
        let file = [UInt8](try Data(contentsOf: dir.appending(path: "000005.log")))
        var pos = 0, checked = 0
        while pos + 7 <= file.count {
            let room = LevelDB.logBlockSize - pos % LevelDB.logBlockSize
            if room < 7 { pos += room; continue }
            let stored = file[pos..<pos + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let n = Int(file[pos + 4]) | Int(file[pos + 5]) << 8
            let type = file[pos + 6]
            if type == 0 && n == 0 { break }
            XCTAssertEqual(stored, LevelDB.maskCRC(LevelDB.crc32c([type] + Array(file[(pos + 7)..<(pos + 7 + n)]))))
            pos += 7 + n
            checked += 1
        }
        XCTAssertEqual(checked, 3)       // the first batch, then the big one in two pieces
    }

    func testRefusesAManifestItDoesNotUnderstand() throws {
        try makeDB(extraManifestTag: 42)
        XCTAssertThrowsError(try LevelDB.append(folder: dir, puts: [(Data("a".utf8), Data("2".utf8))], deletes: []))
        XCTAssertEqual(LevelDB.read(folder: dir)[Data("a".utf8)], Data("1".utf8))
    }

    func testRefusesWithoutALog() throws {
        try makeDB()
        try FileManager.default.removeItem(at: dir.appending(path: "000005.log"))
        XCTAssertThrowsError(try LevelDB.append(folder: dir, puts: [(Data("a".utf8), Data("2".utf8))], deletes: [])) {
            XCTAssertEqual($0 as? LevelDB.WriteError, .noLog)
        }
    }
}

final class LayoutPlanTests: XCTestCase {
    let hello = ClaudeLayout.Who(account: "AAAA", org: "o1")
    let sam = ClaudeLayout.Who(account: "bbbb", org: "o2")

    func v(_ s: String) -> Data { ClaudeLayout.encode(s) }
    func k(_ s: String) -> Data { ClaudeLayout.key(s) }

    func testCopiesTabsAndDraftsAndRemovesStaleOnes() {
        let source: [Data: Data] = [
            k("desktop-frame.paneStore.v1"): v(#"{"open":"local_1"}"#),
            k("composer-draft:epitaxy-local_1"): v("half a sentence"),
            k("__qk_hint_account_uuid"): v("aaaa"),                          // account stuff: never copied
        ]
        let target: [Data: Data] = [
            k("desktop-frame.paneStore.v1"): v(#"{"open":"local_9"}"#),
            k("epitaxy.terminalTabs.v1"): v("{}"),                          // source has none: removed
            k("composer-draft:epitaxy-local_9"): v("sent already"),          // source has none: removed
            k("__qk_hint_account_uuid"): v("bbbb"),
        ]
        let p = ClaudeLayout.plan(source: source, target: target, from: hello, to: sam)
        XCTAssertEqual(p.puts[k("desktop-frame.paneStore.v1")], v(#"{"open":"local_1"}"#))
        XCTAssertEqual(p.puts[k("composer-draft:epitaxy-local_1")], v("half a sentence"))
        XCTAssertEqual(p.deletes, [k("epitaxy.terminalTabs.v1"), k("composer-draft:epitaxy-local_9")])
        XCTAssertNil(p.puts[k("__qk_hint_account_uuid")])
        XCTAssertFalse(p.deletes.contains(k("__qk_hint_account_uuid")))
    }

    func testNothingToDoWhenAlreadyTheSame() {
        let same: [Data: Data] = [k("dframe-store"): v("{}")]
        XCTAssertTrue(ClaudeLayout.plan(source: same, target: same, from: hello, to: sam).isEmpty)
    }

    func testSidebarSectionsMoveToTheOtherAccount() throws {
        let name = "LSS-persisted.dframe-code-sections"
        let source: [Data: Data] = [k(name): v(#"{"value":{"aaaa/o1":{"sections":["pinned"]}},"timestamp":5}"#)]
        let target: [Data: Data] = [k(name): v(#"{"value":{"bbbb/o2":{"sections":[]},"cccc/o3":{"keep":true}},"timestamp":1}"#)]
        let p = ClaudeLayout.plan(source: source, target: target, from: hello, to: sam)
        let text = try XCTUnwrap(p.puts[k(name)].flatMap(ClaudeLayout.decode))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let map = try XCTUnwrap(obj["value"] as? [String: Any])
        XCTAssertEqual((map["bbbb/o2"] as? [String: Any])?["sections"] as? [String], ["pinned"])
        XCTAssertEqual((map["cccc/o3"] as? [String: Any])?["keep"] as? Bool, true)
        XCTAssertEqual(obj["timestamp"] as? Int, 5)
    }

    func testProjectOrderIsRenamedForTheOtherAccount() {
        let source: [Data: Data] = [k("LSS-persisted.code-projects-order.aaaa"): v("[1,2]")]
        let p = ClaudeLayout.plan(source: source, target: [:], from: hello, to: sam)
        XCTAssertEqual(p.puts[k("LSS-persisted.code-projects-order.bbbb")], v("[1,2]"))
    }

    func testValueEncodingRoundTrips() {
        XCTAssertEqual(ClaudeLayout.decode(ClaudeLayout.encode("plain")), "plain")
        XCTAssertEqual(ClaudeLayout.decode(ClaudeLayout.encode("emoji 🎿 here")), "emoji 🎿 here")
        XCTAssertEqual(ClaudeLayout.encode("plain").first, 1)
        XCTAssertEqual(ClaudeLayout.encode("🎿").first, 0)
    }

    func testCarryWritesTheTargetAndKeepsABackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "carry-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        func makeProfile(_ name: String, pane: String) throws -> URL {
            let d = root.appending(path: name, directoryHint: .isDirectory)
            let db = ClaudeLayout.leveldb(d)
            try fm.createDirectory(at: db, withIntermediateDirectories: true)
            let edit: [UInt8] = [2, 5, 4, 10]
            try Data(LevelDB.logFragments(edit, offset: 0)).write(to: db.appending(path: "MANIFEST-000001"))
            try Data("MANIFEST-000001\n".utf8).write(to: db.appending(path: "CURRENT"))
            let batch = LevelDB.batch(sequence: 11, puts: [(k("desktop-frame.paneStore.v1"), v(pane))], deletes: [])
            try Data(LevelDB.logFragments(batch, offset: 0)).write(to: db.appending(path: "000005.log"))
            try Data(#"{"width":\#(pane.count)}"#.utf8).write(to: d.appending(path: "window-state.json"))
            return d
        }
        let a = try makeProfile("a", pane: "open-local_1")
        let b = try makeProfile("b", pane: "open-local_99")
        let backup = root.appending(path: "backup", directoryHint: .isDirectory)
        let r = ClaudeLayout.carry(from: a, who: hello, to: b, who: sam, backupTo: backup)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.changed, 1)
        XCTAssertTrue(r.windowCopied)
        XCTAssertEqual(LevelDB.read(folder: ClaudeLayout.leveldb(b))[k("desktop-frame.paneStore.v1")], v("open-local_1"))
        XCTAssertEqual(LevelDB.read(folder: backup)[k("desktop-frame.paneStore.v1")], v("open-local_99"))
        XCTAssertEqual(try Data(contentsOf: b.appending(path: "window-state.json")), try Data(contentsOf: a.appending(path: "window-state.json")))
    }
}

/// Runs only when `QUIVER_REAL_LDB` names a real Chromium Local Storage folder (closed). Used to
/// check, with a real browser, that Chromium reads what `LevelDB.append` writes.
final class RealChromiumLevelDBTests: XCTestCase {
    func testWriteIntoARealChromiumProfile() throws {
        guard let path = ProcessInfo.processInfo.environment["QUIVER_REAL_LDB"] else { throw XCTSkip("no real folder") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let origin = Data("_http://localhost:47321".utf8) + Data([0])
        func key(_ s: String) -> Data { origin + Data([1]) + Data(s.utf8) }
        try LevelDB.append(folder: folder,
                           puts: [(key("a"), ClaudeLayout.encode(ProcessInfo.processInfo.environment["QUIVER_REAL_A"] ?? "2")),
                                  (key("big"), ClaudeLayout.encode(String(repeating: "y", count: 70_000))),
                                  (key("emoji"), ClaudeLayout.encode("🎿 ok"))],
                           deletes: [key("c")])
        let kv = LevelDB.read(folder: folder)
        XCTAssertEqual(kv[key("a")], ClaudeLayout.encode(ProcessInfo.processInfo.environment["QUIVER_REAL_A"] ?? "2"))
        XCTAssertNil(kv[key("c")])
    }
}
