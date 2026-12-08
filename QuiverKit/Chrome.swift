import Foundation

/// One of the user's Chrome profiles, read from Chrome's `Local State` (names only).
public struct ChromeProfile: Sendable, Hashable, Identifiable {
    public var dir: String          // e.g. "Profile 62"
    public var name: String         // e.g. "Personal"
    public var account: String?     // the Google account shown in Chrome, if any
    public var hasClaudeExtension: Bool
    public var id: String { dir }

    /// Several profiles can share a name, so the label adds the account or folder when needed.
    public func label(among all: [ChromeProfile]) -> String {
        let dupes = all.filter { $0.name == name }.count > 1
        guard dupes else { return name }
        if let account, !account.isEmpty { return "\(name) (\(account))" }
        return "\(name) (\(dir))"
    }
}

public enum Chrome {
    public static let claudeExtensionID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    public static func isInstalled(_ env: QuiverEnvironment) -> Bool {
        FileManager.default.fileExists(atPath: env.chromeAppURL.path)
    }

    public static func profiles(_ env: QuiverEnvironment) -> [ChromeProfile] {
        guard let state = readJSONObject(env.chromeLocalState),
              let profile = state["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        return cache.map { dir, info in
            let ext = env.chromeDataDir.appending(path: dir).appending(path: "Extensions").appending(path: claudeExtensionID)
            return ChromeProfile(dir: dir,
                                 name: (info["name"] as? String) ?? dir,
                                 account: (info["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                 hasClaudeExtension: FileManager.default.isDirectory(ext))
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
