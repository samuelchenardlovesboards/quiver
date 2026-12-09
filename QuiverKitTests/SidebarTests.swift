import XCTest
@testable import QuiverKit

/// Renames and stars reach every profile, even with no new activity in the session.
extension SyncTests {
    func twoProfiles(bOpen: Bool = false) throws -> (SyncProfile, URL, SyncProfile, URL) {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        let pa = SyncProfile(id: UUID(), name: "A", dataDir: a, isOpen: false, targetFolder: fa)
        let pb = SyncProfile(id: UUID(), name: "B", dataDir: b, isOpen: bOpen, targetFolder: fb)
        return (pa, fa, pb, fb)
    }

    func field(_ key: String, _ id: String, in folder: URL) -> Any? {
        readJSONObject(folder.appending(path: "\(id).json"))?[key]
    }

    func edit(_ id: String, in folder: URL, _ change: (inout [String: Any]) -> Void) throws {
        let url = folder.appending(path: "\(id).json")
        var d = try XCTUnwrap(readJSONObject(url))
        change(&d)
        try writeJSONObject(d, to: url)
    }

    func testRenameReachesTheOtherProfileWithoutNewActivity() throws {
        let (pa, fa, pb, fb) = try twoProfiles()
        try entry("local_1", in: fa, title: "First name", last: 2000, extra: ["titleSetAtMs": 100])
        var state = SyncState()
        _ = makeSync().run([pa, pb], state: &state)
        try edit("local_1", in: fb) { $0["title"] = "Renamed in B"; $0["titleSetAtMs"] = 900 }   // same lastActivityAt
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("title", "local_1", in: fa) as? String, "Renamed in B")
        XCTAssertEqual(field("titleSetAtMs", "local_1", in: fa) as? Int, 900)
    }

    func testStarAndUnstarReachTheOtherProfile() throws {
        let (pa, fa, pb, fb) = try twoProfiles()
        try entry("local_1", in: fa, last: 2000)
        var state = SyncState()
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("isStarred", "local_1", in: fb) as? Bool, nil)

        try edit("local_1", in: fb) { $0["isStarred"] = true }
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("isStarred", "local_1", in: fa) as? Bool, true)

        try edit("local_1", in: fa) { $0["isStarred"] = false }
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("isStarred", "local_1", in: fb) as? Bool, false)
    }

    func testStarWaitsForAnOpenProfileAndIsNotUndone() throws {
        var (pa, fa, pb, fb) = try twoProfiles(bOpen: true)
        try entry("local_1", in: fa, last: 2000)
        try entry("local_1", in: fb, last: 2000)
        var state = SyncState()
        _ = makeSync().run([pa, pb], state: &state)

        // Starred in A while B's Claude is open: B can't be written yet.
        try edit("local_1", in: fa) { $0["isStarred"] = true }
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertNil(field("isStarred", "local_1", in: fb))
        // A sync while B is still open must not undo A's star.
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("isStarred", "local_1", in: fa) as? Bool, true)

        // B closes: it gets the star.
        pb.isOpen = false
        _ = makeSync().run([pa, pb], state: &state)
        XCTAssertEqual(field("isStarred", "local_1", in: fb) as? Bool, true)
        XCTAssertNil(state.starPending)
        _ = pa
    }
}

final class AutoArchiveTests: XCTestCase {
    let day: Double = 86_400
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func session(_ id: String, idleDays: Double, archived: Bool = false, starred: Bool = false, scheduled: Bool = false,
                 turnOpen: Bool = false, exempt: Bool = false) -> MergedSession {
        let last = Int64((now.timeIntervalSince1970 - idleDays * day) * 1000)
        let info = SessionInfo(id: id, cliSessionId: nil, title: id, cwd: "/p", createdAt: last, lastActivityAt: last,
                               isArchived: archived, archiveSetAtMs: nil, scheduled: scheduled, worktreeName: nil, worktreePath: nil,
                               turnOpenAt: turnOpen ? last : nil, account: "a", org: "o", filePath: "/tmp/\(id).json",
                               isStarred: starred, autoArchiveExempt: exempt)
        return MergedSession(info: info, startedIn: nil, inProfiles: [])
    }

    func testArchivesOnlyIdleSessionsThatAreSafeToArchive() {
        let list = [
            session("old", idleDays: 30),
            session("older", idleDays: 60),
            session("recent", idleDays: 3),
            session("already", idleDays: 40, archived: true),
            session("star", idleDays: 40, starred: true),
            session("sched", idleDays: 40, scheduled: true),
            session("replying", idleDays: 40, turnOpen: true),
            session("exempt", idleDays: 40, exempt: true),
            session("busy", idleDays: 40),
            session("pinned", idleDays: 40),
            session("unarchivedBySam", idleDays: 40),
        ]
        let skip = AutoArchive.Skip(busy: ["busy"], pinned: ["pinned"], archivedBefore: ["unarchivedBySam"])
        XCTAssertEqual(AutoArchive.candidates(list, days: 14, now: now, skip: skip).map(\.id), ["older", "old"])
        XCTAssertEqual(AutoArchive.candidates(list, days: 45, now: now, skip: skip).map(\.id), ["older"])
    }

    func testReadsShownAndPinnedSessionsFromClaudesLayout() {
        let a = "local_11111111-2222-4333-8444-555555555555", b = "local_aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let kv: [Data: Data] = [
            ClaudeLayout.key("desktop-frame.paneStore.v1"): ClaudeLayout.encode(#"{"state":{"lastPrimaryCodeSession":{"id":"\#(a)","type":"local"}}}"#),
            ClaudeLayout.key("dframe-store"): ClaudeLayout.encode(#"{"state":{"pinnedOrder":["code:\#(b)"]}}"#),
        ]
        XCTAssertEqual(AutoArchive.shownSessions(layout: kv), [a])
        XCTAssertEqual(AutoArchive.pinnedSessions(layout: kv), [b])
    }

    func testSessionsWithProcesses() {
        let r = ProcessRecord(pid: 1, ppid: 0, name: "zsh", path: "/bin/zsh", startTime: Date(), residentBytes: 0, cwd: nil,
                              arguments: [], environment: ["CLAUDE_CODE_HOST_SESSION_ID": "local_x"])
        XCTAssertEqual(AutoArchive.sessionsWithProcesses([r]), ["local_x"])
    }
}
