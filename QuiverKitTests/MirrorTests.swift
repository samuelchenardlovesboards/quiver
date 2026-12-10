import XCTest
@testable import QuiverKit

/// One-way Sync. Helpers in TestHelpers.swift; every test runs in a temp folder.
final class MirrorTests: TempFolderTestCase {
    func makeMirror() -> SessionSync {
        let s = makeSync()
        // Real zips, so Undo is checked end to end.
        s.backup = { folder, zip in
            try FileManager.default.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true)
            let r = Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, zip.path], timeout: 60)
            if r.status != 0 { throw CocoaError(.fileWriteUnknown) }
        }
        return s
    }

    func pair() throws -> (SyncProfile, URL, SyncProfile, URL) {
        let (a, fa) = try dataDir("A", account: "acctA", org: "orgA")
        let (b, fb) = try dataDir("B", account: "acctB", org: "orgB")
        return (SyncProfile(id: UUID(), name: "Personal", dataDir: a, isOpen: false, targetFolder: fa), fa,
                SyncProfile(id: UUID(), name: "Palisade", dataDir: b, isOpen: false, targetFolder: fb), fb)
    }

    func dict(_ folder: URL, _ id: String) -> [String: Any] { readJSONObject(folder.appending(path: "\(id).json")) ?? [:] }

    func testToMatchesFromAndToOnlySessionsAreArchived() throws {
        let (from, fa, to, fb) = try pair()
        try entry("local_shared", in: fa, title: "New name", last: 5000, extra: ["isStarred": true, "titleSetAtMs": 4000])
        try entry("local_shared", in: fb, title: "Old name", last: 3000)
        try entry("local_new", in: fa, title: "Only in From", last: 4000)
        try entry("local_extra", in: fb, title: "Only in To", last: 2000)
        try entry("local_gone", in: fb, title: "Already archived in To", last: 1000, archived: true)

        let sync = makeMirror()
        let plan = try sync.planMirror(from: from, to: to)
        XCTAssertEqual(plan.adds.map(\.id), ["local_new"])
        XCTAssertEqual(plan.updates.map(\.id), ["local_shared"])
        XCTAssertEqual(Set(plan.updates[0].reasons), ["newer activity", "renamed", "starred"])
        XCTAssertEqual(plan.archives.map(\.id), ["local_extra"], "already-archived ones are left alone")

        var state = SyncState()
        let (undo, errors) = try sync.applyMirror(plan, from: from, to: to, state: &state)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(ids(fb), ["local_shared", "local_new", "local_extra", "local_gone"], "nothing is removed")
        XCTAssertEqual(dict(fb, "local_shared")["title"] as? String, "New name")
        XCTAssertEqual(dict(fb, "local_shared")["isStarred"] as? Bool, true)
        XCTAssertEqual(dict(fb, "local_shared")["lastActivityAt"] as? Int, 5000)
        XCTAssertEqual(dict(fb, "local_extra")["isArchived"] as? Bool, true)
        XCTAssertNotNil(dict(fb, "local_extra")["archiveSetAtMs"])
        XCTAssertNil(dict(fb, "local_new")["remoteMcpServersConfig"], "connectors stay with their account")
        XCTAssertEqual(undo.addedIDs, ["local_new"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: undo.backup))
        // From is never written.
        XCTAssertEqual(ids(fa), ["local_shared", "local_new"])
        XCTAssertNil(dict(fa, "local_extra")["sessionId"])

        // A second sync finds nothing.
        XCTAssertTrue(try sync.planMirror(from: from, to: to).isEmpty)
    }

    func testToNewerActivityKeepsItsContentButTakesFromsTitleAndArchive() throws {
        let (from, fa, to, fb) = try pair()
        try entry("local_1", in: fa, title: "From title", last: 1000, archived: true, archiveAt: 900)
        try entry("local_1", in: fb, title: "To title", last: 9000, extra: ["model": "kept-model"])
        let sync = makeMirror()
        let plan = try sync.planMirror(from: from, to: to)
        XCTAssertEqual(Set(plan.updates.first?.reasons ?? []), ["renamed", "archived"])
        var state = SyncState()
        _ = try sync.applyMirror(plan, from: from, to: to, state: &state)
        XCTAssertEqual(dict(fb, "local_1")["title"] as? String, "From title")
        XCTAssertEqual(dict(fb, "local_1")["isArchived"] as? Bool, true)
        XCTAssertEqual(dict(fb, "local_1")["lastActivityAt"] as? Int, 9000, "newer activity in To is kept")
        XCTAssertEqual(dict(fb, "local_1")["model"] as? String, "kept-model")
    }

    func testRefusesEmptyFromOpenToAndSameProfile() throws {
        let (from, _, to, fb) = try pair()
        try entry("local_1", in: fb, last: 1000)
        let sync = makeMirror()
        let plan = try sync.planMirror(from: from, to: to)
        XCTAssertEqual(plan.fromCount, 0)
        var state = SyncState()
        XCTAssertThrowsError(try sync.applyMirror(plan, from: from, to: to, state: &state)) { XCTAssertEqual($0 as? MirrorError, .fromEmpty) }
        var open = to; open.isOpen = true
        XCTAssertThrowsError(try sync.applyMirror(plan, from: from, to: open, state: &state)) { XCTAssertEqual($0 as? MirrorError, .toIsOpen) }
        XCTAssertThrowsError(try sync.planMirror(from: from, to: from)) { XCTAssertEqual($0 as? MirrorError, .sameProfile) }
        var notReady = to; notReady.targetFolder = nil
        XCTAssertThrowsError(try sync.planMirror(from: from, to: notReady)) { XCTAssertEqual($0 as? MirrorError, .toNotReady) }
        XCTAssertEqual(dict(fb, "local_1")["isArchived"] as? Bool, false, "nothing written")
    }

    func testBackupFailureWritesNothing() throws {
        let (from, fa, to, fb) = try pair()
        try entry("local_a", in: fa, last: 1000)
        try entry("local_b", in: fb, last: 1000)
        let sync = makeMirror()
        sync.backup = { _, _ in throw CocoaError(.fileWriteUnknown) }
        let plan = try sync.planMirror(from: from, to: to)
        var state = SyncState()
        XCTAssertThrowsError(try sync.applyMirror(plan, from: from, to: to, state: &state)) { XCTAssertEqual($0 as? MirrorError, .backupFailed) }
        XCTAssertEqual(ids(fb), ["local_b"])
        XCTAssertEqual(dict(fb, "local_b")["isArchived"] as? Bool, false)
    }

    func testUndoPutsTheOldListBack() throws {
        let (from, fa, to, fb) = try pair()
        try entry("local_a", in: fa, title: "A", last: 1000)
        try entry("local_b", in: fb, title: "B", last: 1000)
        let sync = makeMirror()
        var state = SyncState()
        let (undo, _) = try sync.applyMirror(try sync.planMirror(from: from, to: to), from: from, to: to, state: &state)
        XCTAssertEqual(ids(fb), ["local_a", "local_b"])
        XCTAssertEqual(state.copies[to.id.uuidString], ["local_a"])

        XCTAssertThrowsError(try sync.undoMirror(undo, toIsOpen: true, state: &state))
        try sync.undoMirror(undo, toIsOpen: false, state: &state)
        XCTAssertEqual(ids(fb), ["local_b"])
        XCTAssertEqual(dict(fb, "local_b")["isArchived"] as? Bool, false)
        XCTAssertEqual(state.copies[to.id.uuidString], [])
        XCTAssertEqual(trashBox.urls.map(\.lastPathComponent), ["orgB"], "the synced list went to the Trash")
    }

    func testPendingArchiveAndTrashReachAProfileOnceItCloses() throws {
        let (from, fa, to, fb) = try pair()
        try entry("local_1", in: fa, last: 1000)
        try entry("local_1", in: fb, last: 1000)
        try entry("local_2", in: fb, last: 1000)
        let sync = makeMirror()
        var state = SyncState()
        state.archiveOverrides["local_1"] = ArchiveOverride(archived: true, at: 5000)
        state.tombstones["local_2"] = 5000
        var openTo = to; openTo.isOpen = true
        sync.applyPending([from, openTo], state: &state)
        XCTAssertEqual(dict(fa, "local_1")["isArchived"] as? Bool, true)
        XCTAssertEqual(dict(fb, "local_1")["isArchived"] as? Bool, false, "open profile untouched")
        XCTAssertFalse(state.archiveOverrides.isEmpty, "kept for the open one")
        sync.applyPending([from, to], state: &state)
        XCTAssertEqual(dict(fb, "local_1")["isArchived"] as? Bool, true)
        XCTAssertEqual(ids(fb), ["local_1"])
        XCTAssertTrue(state.archiveOverrides.isEmpty)
        XCTAssertEqual(ids(fa), ["local_1"], "nothing copied between accounts")
    }

    func testPendingLeavesAStaleAccountFolderAlone() throws {
        let (from, fa, _, _) = try pair()
        try entry("local_1", in: fa, last: 1000)
        // A folder another account left behind in the same data folder, after a wrong sign-in.
        let stale = fa.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "9e166517-0000-4000-8000-000000000009/org", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let staleFile = try entry("local_1", in: stale, last: 1000)
        let before = try Data(contentsOf: staleFile)
        var state = SyncState()
        state.archiveOverrides["local_1"] = ArchiveOverride(archived: true, at: 5000)
        makeMirror().applyPending([from], state: &state)
        XCTAssertEqual(dict(fa, "local_1")["isArchived"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: staleFile), before, "stale account folder not rewritten")
    }
}
