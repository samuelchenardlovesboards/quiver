import XCTest
@testable import QuiverKit

/// A temp folder per test, and helpers to fill fake Claude data folders. Never touches real data.
class TempFolderTestCase: XCTestCase {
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

}
