import Foundation

/// One of the user's Chrome profiles, read from Chrome's `Local State` (names only).
public struct ChromeProfile: Sendable, Hashable, Identifiable {
    public var dir: String          // e.g. "Profile 62"
    public var name: String         // e.g. "Personal"
    public var account: String?     // the Google account shown in Chrome, if any
    public var hasClaudeExtension: Bool
    /// The claude.ai account the Claude extension here is signed in to (nil: signed out or unknown).
    public var claudeAccount: String? = nil
    /// The name Claude shows for this browser in its list of connected browsers.
    public var claudeBrowserName: String? = nil
    /// When Chrome last used this profile (seconds since 1970), for picking between equal matches.
    public var lastActive: Double = 0
    public var id: String { dir }

    public init(dir: String, name: String, account: String?, hasClaudeExtension: Bool,
                claudeAccount: String? = nil, claudeBrowserName: String? = nil, lastActive: Double = 0) {
        self.dir = dir
        self.name = name
        self.account = account
        self.hasClaudeExtension = hasClaudeExtension
        self.claudeAccount = claudeAccount
        self.claudeBrowserName = claudeBrowserName
        self.lastActive = lastActive
    }

    /// Several profiles can share a name, so the label adds the account or folder when needed.
    public func label(among all: [ChromeProfile]) -> String {
        let dupes = all.filter { $0.name == name }.count > 1
        guard dupes else { return name }
        if let account, !account.isEmpty { return "\(name) (\(account))" }
        return "\(name) (\(dir))"
    }
}

/// What Claude in Chrome keeps in its extension storage that Quiver needs. Read-only.
public struct ClaudeExtensionState: Equatable, Sendable {
    public var account: String?
    public var browserName: String?

    /// Reads `<Chrome profile>/Local Extension Settings/<id>` for each known extension id.
    public static func read(chromeProfile: URL) -> ClaudeExtensionState? {
        for id in Chrome.claudeExtensionIDs {
            let folder = chromeProfile.appending(path: "Local Extension Settings").appending(path: id)
            guard FileManager.default.isDirectory(folder) else { continue }
            let kv = LevelDB.read(folder: folder)
            func string(_ key: String) -> String? {
                guard let v = kv[Data(key.utf8)],
                      let s = try? JSONSerialization.jsonObject(with: v, options: .fragmentsAllowed) as? String,
                      !s.isEmpty else { return nil }
                return s
            }
            let account = string("accountUuid").flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil }
            return ClaudeExtensionState(account: account,
                                        browserName: string("bridgeDisplayName") ?? string("bridgeDefaultDisplayName"))
        }
        return nil
    }
}

public enum Chrome {
    /// Claude in Chrome's store id first; the second id is its other published build.
    public static let claudeExtensionIDs = ["fcoeoabgfenejglbffodgkkbkcdhcgfn", "dngcpimnedloihjnnfngkgjoidhnaolf"]
    public static var claudeExtensionID: String { claudeExtensionIDs[0] }

    public static func isInstalled(_ env: QuiverEnvironment) -> Bool {
        FileManager.default.fileExists(atPath: env.chromeAppURL.path)
    }

    public static func profiles(_ env: QuiverEnvironment) -> [ChromeProfile] {
        guard let state = readJSONObject(env.chromeLocalState),
              let profile = state["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        return cache.map { dir, info in
            let folder = env.chromeDataDir.appending(path: dir)
            let installed = claudeExtensionIDs.contains {
                FileManager.default.isDirectory(folder.appending(path: "Extensions").appending(path: $0))
            }
            let state = installed ? ClaudeExtensionState.read(chromeProfile: folder) : nil
            return ChromeProfile(dir: dir,
                                 name: (info["name"] as? String) ?? dir,
                                 account: (info["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                 hasClaudeExtension: installed,
                                 claudeAccount: state?.account,
                                 claudeBrowserName: state?.browserName,
                                 lastActive: (info["active_time"] as? Double) ?? 0)
        }.sorted { ($0.name.localizedLowercase, $0.dir) < ($1.name.localizedLowercase, $1.dir) }
    }

    /// Arguments for `/usr/bin/open` that open or raise a normal window of this Chrome profile.
    /// `-n` makes Chrome read the profile flag even when it's already running; the extra process
    /// hands the request to the running Chrome and exits.
    public static func openArguments(profileDir: String, env: QuiverEnvironment) -> [String] {
        ["-n", "-a", env.chromeAppURL.path, "--args", "--profile-directory=\(profileDir)"]
    }

    @discardableResult
    public static func bringForward(profileDir: String, env: QuiverEnvironment) -> Bool {
        guard isInstalled(env) else { return false }
        return Shell.run("/usr/bin/open", openArguments(profileDir: profileDir, env: env), timeout: 15).status == 0
    }
}

extension Array where Element == ChromeProfile {
    /// Chrome profiles whose Claude extension is signed in to this account, most recently used first.
    public func signedIn(to account: String?) -> [ChromeProfile] {
        guard let account = account?.lowercased() else { return [] }
        return filter { $0.claudeAccount == account }.sorted { $0.lastActive > $1.lastActive }
    }
}
