import XCTest
@testable import QuiverKit

/// All tests run in a temp folder. They never touch the real Claude data.
final class SyncTests: XCTestCase {
    var root: URL!
    var env: QuiverEnvironment!
    var trashed: [URL] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "quiver-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        env = QuiverEnvironment(home: root)
        trashed = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: helpers

    func dataDir(_ name: String, account: String, org: String, signedIn: Bool = true) throws -> (DesktopDataDir, URL) {
        let dir = root.appending(path: name, directoryHint: .isDirectory)
        let folder = dir.appending(path: "claude-code-sessions/\(account)/\(org)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var cfg: [String: Any] = ["lastKnownAccountUuid": account]
        if signedIn { cfg["oauth:tokenCache"] = "secret-not-read" }
        try writeJSONObject(cfg, to: dir.appending(path: "config.json"))
        return (DesktopDataDir(url: dir), folder)
    }

    @discardableResult
    func entry(_ id: String, in folder: URL, title: String = "T", last: Int64, archived: Bool = false, archiveAt: Int64? = nil,
               extra: [String: Any] = [:]) throws -> URL {
        var d: [String: Any] = ["sessionId": id, "cliSessionId": "cli-\(id)", "cwd": "/tmp/p", "originCwd": "/tmp/p",
                                "createdAt": 1000, "lastActivityAt": last, "isArchived": archived, "permissionMode": "default",
                                "title": title, "remoteMcpServersConfig": [["name": "acct-connector"]], "bridgeSessionIds": ["b1"],
                                "chromeTabGroupId": 7]
        if let archiveAt { d["archiveSetAtMs"] = archiveAt }
        for (k, v) in extra { d[k] = v }
        let url = folder.appending(path: "\(id).json")
        try writeJSONObject(d, to: url)
        return url
    }

    func makeSync() -> SessionSync {
        let s = SessionSync(env: env, scanner: SessionScanner(env: env))
        let box = TrashBox()
        s.trash = { url in box.add(url); try FileManager.default.removeItem(at: url) }
        s.backup = { _, _ in }
        trashBox = box
        return s
    }
    var trashBox: TrashBox!

    func ids(_ folder: URL) -> Set<String> {
        Set(FileManager.default.children(of: folder).map { $0.deletingPathExtension().lastPathComponent })
    }

    // MARK: tests

    func testCopiesSessionsIntoOtherProfilesWithoutAccountFields() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, title: "From A", last: 2000)
        try entry("local_2", in: fb, title: "From B", last: 3000)
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        let report = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(report.errors, [])
        XCTAssertEqual(ids(fa), ["local_1", "local_2"])
        XCTAssertEqual(ids(fb), ["local_1", "local_2"])
        let copy = try XCTUnwrap(readJSONObject(fb.appending(path: "local_1.json")))
        XCTAssertEqual(copy["title"] as? String, "From A")
        XCTAssertNil(copy["remoteMcpServersConfig"], "connectors belong to the account")
        XCTAssertNil(copy["bridgeSessionIds"])
        XCTAssertNil(copy["chromeTabGroupId"])
        XCTAssertEqual(copy["cliSessionId"] as? String, "cli-local_1")
        // The original keeps its own fields.
        let orig = try XCTUnwrap(readJSONObject(fa.appending(path: "local_1.json")))
        XCTAssertNotNil(orig["remoteMcpServersConfig"])
        XCTAssertEqual(Set(state.copies[pb.id.uuidString] ?? []), ["local_1"])
    }

    func testNeverWritesIntoOpenProfile() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000)
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: true, targetFolder: fb)
        var state = SyncState()
        let report = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(ids(fb), [])
        XCTAssertEqual(report.skipped[pb.id], "Claude is open")
    }

    func testDryRunWritesNothing() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000)
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        let report = makeSync().run([pa, pb], state: &state, dryRun: true)
        XCTAssertEqual(report.added[pb.id], 1)
        XCTAssertEqual(ids(fb), [])
        XCTAssertNil(state.lastSync)
    }

    func testNewerActivityUpdatesTitleButKeepsAccountFields() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, title: "Old", last: 2000)
        try entry("local_1", in: fb, title: "Newer", last: 5000, extra: ["remoteMcpServersConfig": [["name": "B-connector"]]])
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        _ = makeSync().run([pa, pb], state: &state)
        let inA = try XCTUnwrap(readJSONObject(fa.appending(path: "local_1.json")))
        XCTAssertEqual(inA["title"] as? String, "Newer")
        XCTAssertEqual(int64(inA["lastActivityAt"]), 5000)
        let conn = (inA["remoteMcpServersConfig"] as? [[String: Any]])?.first?["name"] as? String
        XCTAssertEqual(conn, "acct-connector", "A keeps its own connectors")
    }

    func testArchiveWinsByArchiveTimeEvenIfOtherCopyIsBusier() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000, archived: true, archiveAt: 9000)
        try entry("local_1", in: fb, last: 8000, archived: false)
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(readJSONObject(fb.appending(path: "local_1.json"))?["isArchived"] as? Bool, true)
        XCTAssertEqual(readJSONObject(fa.appending(path: "local_1.json"))?["isArchived"] as? Bool, true)
    }

    func testRemovedOriginalIsRemovedEverywhereButRemovedCopyIsNot() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000)
        try entry("local_2", in: fa, last: 2000)
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        let sync = makeSync()
        _ = sync.run([pa, pb], state: &state)
        XCTAssertEqual(ids(fb), ["local_1", "local_2"])
        // The user removes the original of local_1 in A, and the copy of local_2 in B.
        try FileManager.default.removeItem(at: fa.appending(path: "local_1.json"))
        try FileManager.default.removeItem(at: fb.appending(path: "local_2.json"))
        let r2 = sync.run([pa, pb], state: &state)
        XCTAssertEqual(r2.newTombstones, 1)
        XCTAssertEqual(ids(fb), [], "local_1 went everywhere; local_2 stays removed in B only")
        XCTAssertEqual(ids(fa), ["local_2"], "the original of local_2 is kept")
        // A third sync changes nothing.
        let r3 = sync.run([pa, pb], state: &state)
        XCTAssertEqual(r3.totalWrites, 0)
    }

    func testMassDisappearanceIsNotTreatedAsDeletion() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        for i in 0..<60 { try entry("local_\(i)", in: fa, last: 2000) }
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        let sync = makeSync()
        _ = sync.run([pa, pb], state: &state)
        for i in 0..<60 { try FileManager.default.removeItem(at: fa.appending(path: "local_\(i).json")) }
        let r = sync.run([pa, pb], state: &state)
        XCTAssertEqual(r.newTombstones, 0)
        XCTAssertFalse(r.errors.isEmpty)
        XCTAssertEqual(ids(fb).count, 60, "B keeps everything")
        XCTAssertEqual(ids(fa).count, 60, "A gets them back from B")
    }

    func testArchiveFromQuiverReachesOpenProfileAtNextSync() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000)
        let id = UUID(), idB = UUID()
        var pa = SyncProfile(id: id, name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: idB, name: "B", dataDir: b, isOpen: false, targetFolder: fb)
        var state = SyncState()
        let sync = makeSync()
        _ = sync.run([pa, pb], state: &state)
        pa.isOpen = true
        _ = sync.setArchived(["local_1"], archived: true, profiles: [pa, pb], state: &state)
        XCTAssertEqual(readJSONObject(fb.appending(path: "local_1.json"))?["isArchived"] as? Bool, true)
        XCTAssertEqual(readJSONObject(fa.appending(path: "local_1.json"))?["isArchived"] as? Bool, false, "open profile untouched")
        // A's Claude keeps working on it (newer activity), then closes.
        try entry("local_1", in: fa, title: "Worked on", last: 99_999_999_999_999)
        pa.isOpen = false
        _ = sync.run([pa, pb], state: &state)
        let inA = readJSONObject(fa.appending(path: "local_1.json"))
        XCTAssertEqual(inA?["isArchived"] as? Bool, true)
        XCTAssertEqual(inA?["title"] as? String, "Worked on")
        XCTAssertTrue(state.archiveOverrides.isEmpty)
    }

    func testTrashSessionsRemovesTranscriptAndEntries() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        try entry("local_1", in: fa, last: 2000)
        let proj = env.projectsDir.appending(path: "-tmp-p", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: proj.appending(path: "cli-local_1.jsonl"))
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: true, targetFolder: fb)
        var state = SyncState()
        let sync = makeSync()
        _ = sync.run([pa, pb], state: &state)
        let s = try XCTUnwrap(SessionScanner(env: env).scan(a).first)
        let res = sync.trashSessions([s], profiles: [pa, pb], transcripts: TranscriptIndex(env: env), state: &state)
        XCTAssertEqual(res.errors, [])
        XCTAssertEqual(ids(fa), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: proj.appending(path: "cli-local_1.jsonl").path))
        XCTAssertNotNil(state.tombstones["local_1"])
    }

    func testDesktopDataFacts() throws {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        try entry("local_1", in: fa, last: 2000)
        XCTAssertEqual(a.configFacts(), .init(accountUUID: "acctA", signedIn: true))
        XCTAssertEqual(a.currentSessionFolder()?.standardizedFileURL, fa.standardizedFileURL)
        let (c, _) = try dataDir("C", account: "acctC", org: "orgC", signedIn: false)
        XCTAssertFalse(c.configFacts().signedIn)
    }
}

final class TrashBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var urls: [URL] = []
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
}

final class UsageTests: XCTestCase {
    func testSummaryAndReset() {
        let h: Int64 = 3_600_000
        let base: Int64 = 1_796_000_000_000
        let raw: [[String: Any]] = [
            ["t": base, "org": "o", "u": ["sd": 80, "xu": 0]],
            ["t": base + 2 * h, "org": "o", "u": ["sd": 100]],
            ["t": base + 4 * h, "org": "o", "u": ["sd": 3]],
            ["t": base + 6 * h, "org": "o", "u": ["sd": 12, "xu": 4.5, "opus": 20]],
            ["t": base + 1 * h, "org": "other", "u": ["sd": 50]],
        ]
        let s = UsageSummary.make(samples: UsageReader.parse(raw))
        XCTAssertEqual(s.org, "o")
        XCTAssertEqual(s.weekly, 12)
        XCTAssertEqual(s.extra, 4.5)
        XCTAssertEqual(s.latest?.otherWindows.first?.0, "opus")
        XCTAssertEqual(s.lastResetWindow, Date(milliseconds: base + 2 * h)...Date(milliseconds: base + 4 * h))
        XCTAssertEqual(s.weeklyPeaks, [100, 12])
        XCTAssertEqual(s.limitHits(days: 100000, now: Date(milliseconds: base + 7 * h)), 1)
    }

    func testVersionsSortNumerically() {
        XCTAssertTrue(StorageScanner.compareVersions("2.1.99", "2.1.251"))
        XCTAssertFalse(StorageScanner.compareVersions("2.2.0", "2.1.999"))
    }

    func testChromeOpenArguments() {
        let env = QuiverEnvironment()
        XCTAssertEqual(Chrome.openArguments(profileDir: "Profile 62", env: env),
                       ["-n", "-a", "/Applications/Google Chrome.app", "--args", "--profile-directory=Profile 62"])
    }

    func testDataDirFromArguments() {
        let env = QuiverEnvironment(home: URL(fileURLWithPath: "/Users/x"))
        XCTAssertEqual(ClaudeApp.dataDir(fromArguments: ["/A/Claude"], env: env).path, "/Users/x/Library/Application Support/Claude")
        XCTAssertEqual(ClaudeApp.dataDir(fromArguments: ["/A/Claude", "--user-data-dir=/tmp/p"], env: env).path, "/tmp/p")
    }

    func testOwnProcessHasEnvironment() {
        let me = ProcessTable.record(getpid())
        XCTAssertNotNil(me)
        XCTAssertFalse(me?.environment.isEmpty ?? true)
        XCTAssertEqual(me?.ppid, getppid())
    }
}

extension SyncTests {
    func testReplyingNeedsOpenTurnAndFreshTranscript() throws {
        let (d, folder) = try dataDir("A", account: "acct-a", org: "org-a")
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        try entry("local_busy", in: folder, last: nowMs, extra: ["turnOpenAt": nowMs - 5000])
        try entry("local_stale", in: folder, last: nowMs, extra: ["turnOpenAt": nowMs - 5000])
        try entry("local_idle", in: folder, last: nowMs)
        let fresh = root.appending(path: "fresh.jsonl"), stale = root.appending(path: "stale.jsonl")
        try Data("x".utf8).write(to: fresh)
        try Data("x".utf8).write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: stale.path)
        let index = TranscriptIndex(files: ["cli-local_busy": fresh, "cli-local_stale": stale, "cli-local_idle": fresh])
        let infos = SessionScanner(env: env).scan(d)
        XCTAssertEqual(SessionMerge.replying(infos, transcripts: index, now: now).map(\.id), ["local_busy"])
    }

    func testMergeMarksOriginalsInOtherAccountFoldersAsStartedThere() {
        let a = UUID(), b = UUID()
        func info(_ acct: String) -> SessionInfo {
            SessionInfo(id: "local_x", cliSessionId: nil, title: "T", cwd: "/p", createdAt: 1, lastActivityAt: 2, isArchived: false,
                        archiveSetAtMs: nil, scheduled: false, worktreeName: nil, worktreePath: nil, turnOpenAt: nil,
                        account: acct, org: "o", filePath: "/f/\(acct)")
        }
        // Profile A's folder holds Quiver's copy (in A's account folder) and also B's original
        // (in B's account folder, left from before B had its own profile).
        let rows = SessionMerge.merge([a: [info("acct-a"), info("acct-b")]],
                                      copies: [a: ["local_x"]],
                                      accountOwner: ["acct-a": a, "acct-b": b])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.startedIn, b)
    }
}
