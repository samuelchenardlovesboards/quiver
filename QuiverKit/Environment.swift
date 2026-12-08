import Foundation

/// Every path Quiver reads or writes, in one place. Tests point `home` at a temp folder.
public struct QuiverEnvironment: Sendable {
    public var home: URL
    public var claudeAppURL: URL
    public var claudeBundleID: String
    public var chromeAppURL: URL
    /// True when launched with test overrides (a fake home and a stand-in Claude).
    public var isTestMode: Bool

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                claudeAppURL: URL = URL(fileURLWithPath: "/Applications/Claude.app"),
                claudeBundleID: String = "com.anthropic.claudefordesktop",
                chromeAppURL: URL = URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                isTestMode: Bool = false) {
        self.home = home
        self.claudeAppURL = claudeAppURL
        self.claudeBundleID = claudeBundleID
        self.chromeAppURL = chromeAppURL
        self.isTestMode = isTestMode
    }

    /// The real environment, unless launched with `-QuiverTestHome <folder>` (plus
    /// `-QuiverTestClaudeApp` and `-QuiverTestClaudeBundleID`) to try Quiver against fake data.
    public static func fromDefaults(_ d: UserDefaults = .standard) -> QuiverEnvironment {
        guard let home = d.string(forKey: "QuiverTestHome"), !home.isEmpty else { return QuiverEnvironment() }
        var env = QuiverEnvironment(home: URL(fileURLWithPath: home, isDirectory: true), isTestMode: true)
        if let app = d.string(forKey: "QuiverTestClaudeApp") { env.claudeAppURL = URL(fileURLWithPath: app) }
        if let bid = d.string(forKey: "QuiverTestClaudeBundleID") { env.claudeBundleID = bid }
        // Never open the real Chrome from test mode.
        env.chromeAppURL = env.home.appending(path: "Applications/Google Chrome.app")
        return env
    }

    public var appSupport: URL { home.appending(path: "Library/Application Support", directoryHint: .isDirectory) }
    /// Claude's normal data folder, used by the main profile.
    public var mainClaudeDataDir: URL { appSupport.appending(path: "Claude", directoryHint: .isDirectory) }
    public var quiverDir: URL { appSupport.appending(path: "Quiver", directoryHint: .isDirectory) }
    public var profilesRoot: URL { quiverDir.appending(path: "Profiles", directoryHint: .isDirectory) }
    public var profilesFile: URL { quiverDir.appending(path: "profiles.json") }
    public var syncStateFile: URL { quiverDir.appending(path: "sync-state.json") }
    public var sessionCacheFile: URL { quiverDir.appending(path: "session-cache.json") }
    public var backupsDir: URL { quiverDir.appending(path: "Backups", directoryHint: .isDirectory) }
    public var usageHistoryFile: URL { quiverDir.appending(path: "usage-history.jsonl") }

    /// Claude Code's shared folder. Every profile shares it, so transcripts live in one place.
    public var claudeCodeDir: URL { home.appending(path: ".claude", directoryHint: .isDirectory) }
    public var projectsDir: URL { claudeCodeDir.appending(path: "projects", directoryHint: .isDirectory) }
    public var fileHistoryDir: URL { claudeCodeDir.appending(path: "file-history", directoryHint: .isDirectory) }
    public var debugDir: URL { claudeCodeDir.appending(path: "debug", directoryHint: .isDirectory) }
    public var shellSnapshotsDir: URL { claudeCodeDir.appending(path: "shell-snapshots", directoryHint: .isDirectory) }
    public var cliVersionsDir: URL { home.appending(path: ".local/share/claude/versions", directoryHint: .isDirectory) }
    public var claudeLogsDir: URL { home.appending(path: "Library/Logs/Claude", directoryHint: .isDirectory) }

    public var chromeDataDir: URL { appSupport.appending(path: "Google/Chrome", directoryHint: .isDirectory) }
    public var chromeLocalState: URL { chromeDataDir.appending(path: "Local State") }
}

public extension FileManager {
    func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    func children(of url: URL) -> [URL] {
        (try? contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
                                  options: [.skipsHiddenFiles])) ?? []
    }

    func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// Reads a JSON file as a loose dictionary. Claude's files have no published schema, so we keep
/// every field we don't understand untouched.
public func readJSONObject(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return obj
}

public func writeJSONObject(_ obj: [String: Any], to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

public extension Date {
    init(milliseconds: Int64) { self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000) }
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

func int64(_ any: Any?) -> Int64? {
    switch any {
    case let n as NSNumber: return n.int64Value
    case let i as Int: return Int64(i)
    case let d as Double: return Int64(d)
    default: return nil
    }
}
