import Foundation

/// One Claude account = one Claude Desktop data folder, so every account stays signed in.
public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var colorHex: String
    /// The main profile uses Claude's normal data folder and launches without a flag.
    public var isMain: Bool
    public var dataDirPath: String
    public var chromeProfileDir: String?
    /// Optional, typed by the user. Claude doesn't keep the account email in a file we read.
    public var email: String?
    public var hideFromFloatingBar: Bool
    public var createdAt: Date
    /// The claude.ai account this profile is for, known before its first sign-in when it came
    /// from onboarding. Its own config's account wins once it has one.
    public var expectedAccount: String? = nil
    /// True once the Chrome link was set, by the user or by Quiver's one-time match, so Quiver
    /// never overrides a choice (including "None").
    public var chromeLinkSettled: Bool? = nil

    public init(id: UUID = UUID(), name: String, colorHex: String, isMain: Bool, dataDirPath: String,
                chromeProfileDir: String? = nil, email: String? = nil, hideFromFloatingBar: Bool = false,
                createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isMain = isMain
        self.dataDirPath = dataDirPath
        self.chromeProfileDir = chromeProfileDir
        self.email = email
        self.hideFromFloatingBar = hideFromFloatingBar
        self.createdAt = createdAt
    }

    public var dataDir: URL { URL(fileURLWithPath: dataDirPath, isDirectory: true) }
    public var desktop: DesktopDataDir { DesktopDataDir(url: dataDir) }
    public var initial: String { String(name.trimmingCharacters(in: .whitespaces).first ?? "?").uppercased() }
}

public struct ProfileFile: Codable, Sendable {
    public var version: Int = 1
    public var profiles: [Profile] = []
    /// The profile Quiver last opened. Used when no Claude is running.
    public var activeProfileID: UUID?
    /// claude.ai accounts whose profile was removed. Setup never offers them again; their
    /// folders and sessions stay on disk.
    public var dismissedAccounts: [String]? = nil

    public init(profiles: [Profile] = [], activeProfileID: UUID? = nil, dismissedAccounts: [String]? = nil) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.dismissedAccounts = dismissedAccounts
    }

    /// Accounts setup may offer: found on this Mac, not dismissed, not already a profile.
    public static func offerable(_ found: [String], dismissed: [String], existing: [String]) -> [String] {
        let skip = Set((dismissed + existing).map { $0.lowercased() })
        return found.filter { !skip.contains($0.lowercased()) }
    }
}

public enum ProfileStore {
    public static let palette = ["#C2410C", "#1D63C9", "#2F855A", "#7B3FB8", "#B7791F", "#0E7C86", "#B83280", "#4A5568"]

    public static func load(_ env: QuiverEnvironment) -> ProfileFile {
        guard let data = try? Data(contentsOf: env.profilesFile) else { return ProfileFile() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(ProfileFile.self, from: data)) ?? ProfileFile()
    }

    public static func save(_ file: ProfileFile, _ env: QuiverEnvironment) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: env.quiverDir, withIntermediateDirectories: true)
        try enc.encode(file).write(to: env.profilesFile, options: .atomic)
    }

    /// A folder name made from the profile name, unique under Profiles/.
    public static func newDataDir(for name: String, env: QuiverEnvironment) -> URL {
        let base = slug(name)
        var candidate = base
        var n = 2
        while FileManager.default.fileExists(atPath: env.profilesRoot.appending(path: candidate).path) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return env.profilesRoot.appending(path: candidate, directoryHint: .isDirectory).appending(path: "Desktop", directoryHint: .isDirectory)
    }

    public static func slug(_ name: String) -> String {
        let lowered = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var out = ""
        var lastDash = false
        for ch in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) && ch.isASCII {
                out.unicodeScalars.append(ch)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "profile" : out
    }

    public static func nextColor(_ used: [String]) -> String {
        palette.first { !used.contains($0) } ?? palette[used.count % palette.count]
    }
}

/// Reading one Claude Desktop data folder. Only keys we need are taken from Claude's config.
/// The sign-in is read only by LiveUsage.swift, in memory, for one usage request at a time.
public struct DesktopDataDir: Sendable, Hashable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public var configURL: URL { url.appending(path: "config.json") }
    public var sessionsRoot: URL { url.appending(path: "claude-code-sessions", directoryHint: .isDirectory) }
    public var usageURL: URL { url.appending(path: "plan-usage-history.json") }
    public var worktreesURL: URL { url.appending(path: "git-worktrees.json") }
    public var exists: Bool { FileManager.default.isDirectory(url) }

    public struct ConfigFacts: Sendable, Equatable {
        public var accountUUID: String?
        public var signedIn: Bool
    }

    public func configFacts() -> ConfigFacts {
        guard let cfg = readJSONObject(configURL) else { return ConfigFacts(accountUUID: nil, signedIn: false) }
        let signedIn = cfg.keys.contains { $0.hasPrefix("oauth:tokenCache") }
        return ConfigFacts(accountUUID: cfg["lastKnownAccountUuid"] as? String, signedIn: signedIn)
    }

    /// account UUID -> org UUIDs, as folders under claude-code-sessions.
    public func accountFolders() -> [String: [String]] {
        let fm = FileManager.default
        var out: [String: [String]] = [:]
        for acct in fm.children(of: sessionsRoot) where fm.isDirectory(acct) {
            out[acct.lastPathComponent] = fm.children(of: acct).filter { fm.isDirectory($0) }.map(\.lastPathComponent).sorted()
        }
        return out
    }

    /// The org Claude shows for this account: the folder with the newest entry, else the newest
    /// usage sample's org.
    public func currentOrg(account: String) -> String? {
        let fm = FileManager.default
        let acctURL = sessionsRoot.appending(path: account, directoryHint: .isDirectory)
        var best: (String, Date)?
        for org in fm.children(of: acctURL) where fm.isDirectory(org) {
            let newest = fm.children(of: org).compactMap { fm.modificationDate($0) }.max() ?? fm.modificationDate(org) ?? .distantPast
            if best == nil || newest > best!.1 { best = (org.lastPathComponent, newest) }
        }
        if let best { return best.0 }
        if let org = UsageReader.samples(in: self).last?.org { return org }
        // A fresh profile has no sessions yet. Claude keys a per-org setting in its config; if
        // exactly one org appears there, that's the one.
        let orgs = Set((readJSONObject(configURL) ?? [:]).keys.compactMap { k -> String? in
            let prefix = "dxt:allowlistLastUpdated:"
            return k.hasPrefix(prefix) ? String(k.dropFirst(prefix.count)) : nil
        })
        return orgs.count == 1 ? orgs.first : nil
    }

    /// Where Claude lists Code-tab sessions for the signed-in account, if known.
    public func currentSessionFolder() -> URL? {
        guard let acct = configFacts().accountUUID, let org = currentOrg(account: acct) else { return nil }
        return sessionsRoot.appending(path: acct, directoryHint: .isDirectory).appending(path: org, directoryHint: .isDirectory)
    }
}

/// Whether a profile's Claude is signed in to the account the profile is for.
public enum AccountStatus: Sendable, Equatable {
    case notSignedIn
    case ok
    /// Signed in, but to another account (for example, someone logged out and signed in as the
    /// account another profile uses).
    case wrongAccount(signedIn: String)

    public static func check(expected: String?, signedIn: String?) -> AccountStatus {
        guard let signedIn = signedIn?.lowercased() else { return .notSignedIn }
        guard let expected = expected?.lowercased() else { return .ok }
        return expected == signedIn ? .ok : .wrongAccount(signedIn: signedIn)
    }

    /// A profile with no account yet takes the first one its Claude signs in to, unless another
    /// profile already has that account: then it's a mistake to flag, not to remember.
    public static func accountToPin(expected: String?, signedIn: String?, otherProfiles: [String]) -> String? {
        guard expected == nil, let s = signedIn?.lowercased() else { return nil }
        return otherProfiles.map { $0.lowercased() }.contains(s) ? nil : s
    }
}
