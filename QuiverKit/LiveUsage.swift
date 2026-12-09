import CommonCrypto
import Foundation
import Security

// Live usage, approved by Sam on 2026-12-09 ("Switch to live").
//
// Quiver asks Anthropic for each profile's plan usage with that profile's own Claude Desktop
// sign-in. The endpoint is undocumented and may change or break; the file reading in Usage.swift
// stays as the fallback.
//
// The sign-in token is read from the profile's Claude config, decrypted in memory for one request,
// and dropped. It is never logged, printed, cached on disk or kept between requests. Quiver never
// refreshes a token (that would rotate the sign-in under Claude): an expired one means "open this
// profile's Claude once".

// MARK: - Live reading

/// One limit window from the live response.
public struct LiveLimit: Sendable, Hashable, Identifiable {
    public var kind: String
    public var label: String
    public var percent: Double
    public var resetsAt: Date?
    public var id: String { kind + "|" + label }

    public init(kind: String, label: String, percent: Double, resetsAt: Date?) {
        self.kind = kind
        self.label = label
        self.percent = percent
        self.resetsAt = resetsAt
    }
}

public struct LiveUsage: Sendable, Hashable {
    public var fetchedAt: Date
    public var weekly: LiveLimit?
    public var fiveHour: LiveLimit?
    /// Other windows the response reports, such as a weekly limit for one model.
    public var others: [LiveLimit]
    public var extraEnabled: Bool?
    public var extraPercent: Double?

    public init(fetchedAt: Date, weekly: LiveLimit? = nil, fiveHour: LiveLimit? = nil, others: [LiveLimit] = [],
                extraEnabled: Bool? = nil, extraPercent: Double? = nil) {
        self.fetchedAt = fetchedAt
        self.weekly = weekly
        self.fiveHour = fiveHour
        self.others = others
        self.extraEnabled = extraEnabled
        self.extraPercent = extraPercent
    }

    /// Parses the usage response. Unknown fields are ignored, so new windows don't break it.
    public static func parse(_ data: Data, fetchedAt: Date = Date()) throws -> LiveUsage {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LiveUsageError.badResponse }
        var out = LiveUsage(fetchedAt: fetchedAt)

        func window(_ key: String, kind: String, label: String) -> LiveLimit? {
            guard let w = obj[key] as? [String: Any], let pct = number(w["utilization_precise"]) ?? number(w["utilization"]) else { return nil }
            return LiveLimit(kind: kind, label: label, percent: pct, resetsAt: isoDate(w["resets_at"]))
        }
        out.weekly = window("seven_day", kind: "weekly_all", label: "Weekly limit")
        out.fiveHour = window("five_hour", kind: "five_hour", label: "5-hour limit")

        var others: [LiveLimit] = []
        for l in (obj["limits"] as? [[String: Any]]) ?? [] {
            guard let kind = l["kind"] as? String, let pct = number(l["percent_precise"]) ?? number(l["percent"]) else { continue }
            let reset = isoDate(l["resets_at"])
            let scope = l["scope"] as? [String: Any]
            let model = (scope?["model"] as? [String: Any])?["display_name"] as? String
            let surface = (scope?["surface"] as? [String: Any])?["display_name"] as? String
            let unscoped = model == nil && surface == nil
            if unscoped && kind == "weekly_all" {
                if out.weekly == nil { out.weekly = LiveLimit(kind: kind, label: "Weekly limit", percent: pct, resetsAt: reset) }
            } else if unscoped && (kind == "five_hour" || kind == "session") {
                if out.fiveHour == nil { out.fiveHour = LiveLimit(kind: kind, label: "5-hour limit", percent: pct, resetsAt: reset) }
            } else {
                let group = (l["group"] as? String) ?? ""
                let base = group == "weekly" || kind.hasPrefix("weekly") ? "Weekly" : prettify(group.isEmpty ? kind : group)
                let detail = model ?? surface
                others.append(LiveLimit(kind: kind, label: detail.map { "\(base) · \($0)" } ?? base, percent: pct, resetsAt: reset))
            }
        }
        // Older per-model windows, kept in case the response still uses them.
        for (key, name) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] {
            if let w = window(key, kind: key, label: "Weekly · \(name)"), !others.contains(where: { $0.label == w.label }) { others.append(w) }
        }
        out.others = others

        if let x = obj["extra_usage"] as? [String: Any] {
            out.extraEnabled = x["is_enabled"] as? Bool
            out.extraPercent = number(x["utilization"])
        }
        guard out.weekly != nil || out.fiveHour != nil || !out.others.isEmpty else { throw LiveUsageError.badResponse }
        return out
    }

    private static func prettify(_ s: String) -> String {
        let words = s.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

func number(_ any: Any?) -> Double? {
    // JSON true/false also arrive as NSNumber; skip those (an `is Bool` check would catch 0 and 1 too).
    guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    return n.doubleValue
}

/// "2026-12-13T16:59:59.551335+00:00": the fraction has six digits, more than the stock parser takes.
func isoDate(_ any: Any?) -> Date? {
    guard var s = any as? String else { return nil }
    if let r = s.range(of: #"\.\d+"#, options: .regularExpression) { s.removeSubrange(r) }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

public enum LiveUsageError: Error, Equatable, Sendable {
    case notSignedIn
    case wrongAccount
    case keychainDenied
    case keychainMissing
    case keychain(Int32)
    case cannotDecrypt
    case signInExpired
    case signInRejected
    case http(Int)
    case network(String)
    case badResponse

    /// Plain words for the profile page.
    public var message: String {
        switch self {
        case .notSignedIn: return "This profile's Claude isn't signed in."
        case .wrongAccount: return "This profile's Claude is signed in to another account."
        case .keychainDenied: return "macOS didn't let Quiver read Claude's sign-in from the Keychain."
        case .keychainMissing: return "Claude's Keychain item wasn't found. Open Claude once."
        case .keychain(let code): return "Keychain error \(code)."
        case .cannotDecrypt: return "Couldn't read Claude's saved sign-in."
        case .signInExpired: return "The sign-in has expired. Open this profile's Claude once to renew it."
        case .signInRejected: return "Anthropic refused the sign-in. Open this profile's Claude once to renew it."
        case .http(let code): return "Anthropic answered with error \(code)."
        case .network(let why): return "Couldn't reach Anthropic (\(why))."
        case .badResponse: return "Anthropic's answer wasn't in a form Quiver knows."
        }
    }
}

// MARK: - Claude's stored sign-in

/// Claude Desktop keeps its sign-ins in `config.json` under `oauth:tokenCacheV2` (and the older
/// `oauth:tokenCache`), encrypted the Electron way: "v10" + AES-128-CBC, with a key made from the
/// Keychain item "Claude Safe Storage". Every profile uses the same Keychain item.
public enum ElectronSafeStorage {
    public static let keychainService = "Claude Safe Storage"
    public static let keychainAccount = "Claude Key"

    /// The AES key Electron derives from the Keychain password.
    public static func deriveKey(password: Data) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        _ = key.withUnsafeMutableBytes { k in
            password.withUnsafeBytes { p in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                     salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                     k.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
        return key
    }

    public static func decrypt(_ blob: Data, key: Data) throws -> Data {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { throw LiveUsageError.cannotDecrypt }
        return try crypt(CCOperation(kCCDecrypt), Data(blob.dropFirst(3)), key: key)
    }

    /// For tests: the reverse of `decrypt`.
    public static func encrypt(_ plain: Data, key: Data) throws -> Data {
        Data("v10".utf8) + (try crypt(CCOperation(kCCEncrypt), plain, key: key))
    }

    private static func crypt(_ op: CCOperation, _ input: Data, key: Data) throws -> Data {
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: input.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { o in
            input.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, iv, i.baseAddress, input.count, o.baseAddress, outCapacity, &moved)
                }
            }
        }
        guard status == kCCSuccess else { throw LiveUsageError.cannotDecrypt }
        return out.prefix(moved)
    }

    /// Reads the Keychain password and derives the key. macOS may ask Sam first.
    public static func loadKey() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, !data.isEmpty else { throw LiveUsageError.keychainMissing }
            return deriveKey(password: data)
        case errSecItemNotFound: throw LiveUsageError.keychainMissing
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed: throw LiveUsageError.keychainDenied
        default: throw LiveUsageError.keychain(status)
        }
    }
}

/// One stored sign-in, held only for the length of one request.
public struct StoredSignIn: Sendable {
    public var account: String
    public var org: String?
    public var expiresAt: Date?
    public var fromNewCache: Bool
    let token: String
}

public enum StoredSignIns {
    static let cacheKeys = ["oauth:tokenCacheV2", "oauth:tokenCache"]

    /// Sign-ins in a decrypted cache that can read usage, best first. Cache keys look like
    /// `acct:<account>|<client>:<org>:<api base>:<scopes>`.
    public static func parse(_ decrypted: Data, account: String?, fromNewCache: Bool, now: Date = Date()) -> [StoredSignIn] {
        guard let obj = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any] else { return [] }
        var out: [StoredSignIn] = []
        for (key, value) in obj {
            guard key.hasPrefix("acct:"), let entry = value as? [String: Any],
                  let token = entry["token"] as? String, !token.isEmpty else { continue }
            let head = key.dropFirst("acct:".count)
            guard let bar = head.firstIndex(of: "|") else { continue }
            let acct = head[..<bar].lowercased()
            if let account, acct != account.lowercased() { continue }
            let rest = head[head.index(after: bar)...]
            guard let api = rest.range(of: ":https://") else { continue }
            let scopes = rest[api.upperBound...].split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            guard scopes.split(separator: " ").contains("user:profile") else { continue }
            let ids = rest[..<api.lowerBound].split(separator: ":")
            let expires = int64(entry["expiresAt"]).map { Date(milliseconds: $0) }
            if let expires, expires <= now.addingTimeInterval(60) { continue }
            out.append(StoredSignIn(account: acct, org: ids.count > 1 ? String(ids[1]) : nil, expiresAt: expires,
                                    fromNewCache: fromNewCache, token: token))
        }
        return out.sorted { ($0.expiresAt ?? .distantFuture) > ($1.expiresAt ?? .distantFuture) }
    }

    /// Whether the config has any sign-in for this account, expired or not.
    static func hasAny(_ decrypted: Data, account: String?) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any] else { return false }
        let prefix = account.map { "acct:\($0.lowercased())|" } ?? "acct:"
        return obj.keys.contains { $0.lowercased().hasPrefix(prefix) }
    }

    /// Every usable sign-in in one Claude data folder: newer cache first.
    public static func read(_ dir: DesktopDataDir, account: String?, key: Data, now: Date = Date()) throws -> [StoredSignIn] {
        guard let cfg = readJSONObject(dir.configURL) else { throw LiveUsageError.notSignedIn }
        var found: [StoredSignIn] = []
        var anyStored = false
        for (i, name) in cacheKeys.enumerated() {
            guard let b64 = cfg[name] as? String, let blob = Data(base64Encoded: b64) else { continue }
            let plain = try ElectronSafeStorage.decrypt(blob, key: key)
            anyStored = anyStored || hasAny(plain, account: account)
            found += parse(plain, account: account, fromNewCache: i == 0, now: now)
        }
        if found.isEmpty { throw anyStored ? LiveUsageError.signInExpired : LiveUsageError.notSignedIn }
        return found
    }
}

// MARK: - Fetching

/// Fetches live usage. One request at a time, so macOS shows at most one Keychain prompt.
public actor LiveUsageService {
    public static let shared = LiveUsageService()

    public static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// The derived AES key, kept in memory so macOS doesn't ask on every poll. Never the token.
    private var key: Data?
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    public struct Result: Sendable {
        public var usage: LiveUsage
        public var account: String
        public var org: String?
    }

    public func fetch(_ dir: DesktopDataDir, account: String?) async throws -> Result {
        let key = try self.key ?? ElectronSafeStorage.loadKey()
        self.key = key
        let signIns: [StoredSignIn]
        do { signIns = try StoredSignIns.read(dir, account: account, key: key) } catch LiveUsageError.cannotDecrypt {
            // The Keychain password may have changed: forget the key and try once more.
            self.key = nil
            let fresh = try ElectronSafeStorage.loadKey()
            self.key = fresh
            signIns = try StoredSignIns.read(dir, account: account, key: fresh)
        }
        var lastError = LiveUsageError.signInRejected
        for s in signIns.prefix(3) {
            var req = URLRequest(url: Self.usageURL)
            req.setValue("Bearer " + s.token, forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("Quiver", forHTTPHeaderField: "User-Agent")
            let data: Data
            let response: URLResponse
            do { (data, response) = try await session.data(for: req) } catch {
                throw LiveUsageError.network((error as? URLError)?.code.description ?? "no connection")
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { lastError = .signInRejected; continue }
            guard code == 200 else { throw LiveUsageError.http(code) }
            return Result(usage: try LiveUsage.parse(data), account: s.account, org: s.org)
        }
        throw lastError
    }

    /// After Sam says no to the Keychain prompt, the next try asks again.
    public func forgetKey() { key = nil }
}

extension URLError.Code: @retroactive CustomStringConvertible {
    public var description: String {
        switch self {
        case .notConnectedToInternet: return "offline"
        case .timedOut: return "timed out"
        case .cannotFindHost, .dnsLookupFailed: return "can't find the server"
        default: return "error \(rawValue)"
        }
    }
}

// MARK: - Quiver's own history

/// Quiver's own usage log, one JSON object per line, in the same shape as Claude's samples
/// (`t`, `org`, `u`) so the chart reads both. Written when a live reading changes, and at least
/// every 15 minutes while it holds.
public struct UsageHistoryLog: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public static let keepEvery: TimeInterval = 15 * 60

    public struct Entry: Sendable, Equatable {
        public var time: Date
        public var org: String
        public var account: String?
        public var weekly: Double?
        public var fiveHour: Double?
        public var weeklyResetsAt: Date?

        public init(time: Date, org: String, account: String?, weekly: Double?, fiveHour: Double?, weeklyResetsAt: Date?) {
            self.time = time
            self.org = org
            self.account = account
            self.weekly = weekly
            self.fiveHour = fiveHour
            self.weeklyResetsAt = weeklyResetsAt
        }
    }

    /// Whether `entry` is worth a new line after `last`.
    public static func shouldAppend(_ entry: Entry, after last: Entry?) -> Bool {
        guard let last else { return true }
        if entry.weekly != last.weekly || entry.fiveHour != last.fiveHour { return true }
        return entry.time.timeIntervalSince(last.time) >= keepEvery
    }

    public func append(_ e: Entry) throws {
        var u: [String: Any] = [:]
        if let w = e.weekly { u["sd"] = w }
        if let f = e.fiveHour { u["fh"] = f }
        var obj: [String: Any] = ["t": e.time.milliseconds, "org": e.org, "u": u, "source": "live"]
        if let a = e.account { obj["account"] = a }
        if let r = e.weeklyResetsAt { obj["sdReset"] = r.milliseconds }
        var line = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        line.append(0x0A)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { try line.write(to: url); return }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: line)
    }

    /// Readings from the last `days` days, oldest first. Bad lines are skipped.
    public func samples(days: Int = 120, now: Date = Date()) -> [UsageSample] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400).milliseconds
        var raw: [[String: Any]] = []
        for line in text.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let t = int64(obj["t"]), t >= cutoff else { continue }
            raw.append(obj)
        }
        return UsageReader.parse(raw)
    }
}

// MARK: - What to show

/// The numbers a profile shows, and where they came from.
public struct UsageDisplay: Sendable {
    public enum Source: Sendable, Equatable { case live, saved, none }

    /// A live reading counts as live for this long; after that it's a saved reading.
    public static let liveFor: TimeInterval = 15 * 60
    /// A saved reading older than this is greyed out.
    public static let staleAfter: TimeInterval = 3 * 3600

    public var source: Source
    public var weekly: Double?
    public var weeklyResetsAt: Date?
    public var fiveHour: Double?
    public var fiveHourResetsAt: Date?
    public var others: [LiveLimit]
    public var extraEnabled: Bool?
    public var extraPercent: Double?
    public var readingTime: Date?
    public var isStale: Bool

    public static func make(live: LiveUsage?, saved: UsageSummary?, now: Date = Date()) -> UsageDisplay {
        if let live, now.timeIntervalSince(live.fetchedAt) <= liveFor {
            return UsageDisplay(source: .live, weekly: live.weekly?.percent, weeklyResetsAt: live.weekly?.resetsAt,
                                fiveHour: live.fiveHour?.percent, fiveHourResetsAt: live.fiveHour?.resetsAt,
                                others: live.others, extraEnabled: live.extraEnabled, extraPercent: live.extraPercent,
                                readingTime: live.fetchedAt, isStale: false)
        }
        // The newest of: an older live reading, or the saved file (Claude's and Quiver's own log).
        let savedTime = saved?.recordedAt
        if let live, savedTime == nil || live.fetchedAt >= savedTime! {
            return UsageDisplay(source: .saved, weekly: live.weekly?.percent, weeklyResetsAt: live.weekly?.resetsAt,
                                fiveHour: live.fiveHour?.percent, fiveHourResetsAt: live.fiveHour?.resetsAt,
                                others: live.others, extraEnabled: live.extraEnabled, extraPercent: live.extraPercent,
                                readingTime: live.fetchedAt, isStale: now.timeIntervalSince(live.fetchedAt) > staleAfter)
        }
        guard let saved, let t = savedTime, saved.latest != nil else {
            return UsageDisplay(source: .none, others: [], readingTime: nil, isStale: false)
        }
        let fh = saved.latest?.values["fh"]
        return UsageDisplay(source: .saved, weekly: saved.weekly, weeklyResetsAt: saved.latestWeeklyReset(now: now) ?? saved.estimatedNextReset,
                            fiveHour: fh, fiveHourResetsAt: nil, others: [],
                            extraEnabled: nil, extraPercent: saved.extra, readingTime: t,
                            isStale: now.timeIntervalSince(t) > staleAfter)
    }

    init(source: Source, weekly: Double? = nil, weeklyResetsAt: Date? = nil, fiveHour: Double? = nil, fiveHourResetsAt: Date? = nil,
         others: [LiveLimit], extraEnabled: Bool? = nil, extraPercent: Double? = nil, readingTime: Date?, isStale: Bool) {
        self.source = source
        self.weekly = weekly
        self.weeklyResetsAt = weeklyResetsAt
        self.fiveHour = fiveHour
        self.fiveHourResetsAt = fiveHourResetsAt
        self.others = others
        self.extraEnabled = extraEnabled
        self.extraPercent = extraPercent
        self.readingTime = readingTime
        self.isStale = isStale
    }
}
