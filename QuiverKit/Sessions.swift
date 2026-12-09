import Foundation

/// What Quiver needs to know about one Code-tab session entry in one data folder.
public struct SessionInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String              // sessionId, e.g. local_…
    public var cliSessionId: String?
    public var title: String
    public var cwd: String
    public var createdAt: Int64
    public var lastActivityAt: Int64
    public var isArchived: Bool
    public var archiveSetAtMs: Int64?
    public var scheduled: Bool
    public var worktreeName: String?
    public var worktreePath: String?
    public var turnOpenAt: Int64?
    public var account: String
    public var org: String
    public var filePath: String
    /// Pinned with a star in Claude's sidebar.
    public var isStarred: Bool = false
    /// When the title was last set (renames win by this, not by activity).
    public var titleSetAtMs: Int64?
    /// Claude's own "don't auto-archive this one".
    public var autoArchiveExempt: Bool = false

    public var fileURL: URL { URL(fileURLWithPath: filePath) }
    public var lastActivity: Date { Date(milliseconds: lastActivityAt) }
    public var created: Date { Date(milliseconds: createdAt) }
    public var project: String { (cwd as NSString).lastPathComponent }
    /// Stamp used to decide which copy of the archived flag wins.
    public var archiveStamp: Int64 { archiveSetAtMs ?? 0 }

    public init(id: String, cliSessionId: String?, title: String, cwd: String, createdAt: Int64, lastActivityAt: Int64,
                isArchived: Bool, archiveSetAtMs: Int64?, scheduled: Bool, worktreeName: String?, worktreePath: String?,
                turnOpenAt: Int64?, account: String, org: String, filePath: String,
                isStarred: Bool = false, titleSetAtMs: Int64? = nil, autoArchiveExempt: Bool = false) {
        self.id = id
        self.cliSessionId = cliSessionId
        self.title = title
        self.cwd = cwd
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.isArchived = isArchived
        self.archiveSetAtMs = archiveSetAtMs
        self.scheduled = scheduled
        self.worktreeName = worktreeName
        self.worktreePath = worktreePath
        self.turnOpenAt = turnOpenAt
        self.account = account
        self.org = org
        self.filePath = filePath
        self.isStarred = isStarred
        self.titleSetAtMs = titleSetAtMs
        self.autoArchiveExempt = autoArchiveExempt
    }

    init?(dict d: [String: Any], account: String, org: String, file: URL) {
        guard let sid = d["sessionId"] as? String else { return nil }
        let created = int64(d["createdAt"]) ?? 0
        self.init(id: sid,
                  cliSessionId: d["cliSessionId"] as? String,
                  title: (d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled session",
                  cwd: (d["cwd"] as? String) ?? (d["originCwd"] as? String) ?? "",
                  createdAt: created,
                  lastActivityAt: int64(d["lastActivityAt"]) ?? created,
                  isArchived: (d["isArchived"] as? Bool) ?? false,
                  archiveSetAtMs: int64(d["archiveSetAtMs"]),
                  scheduled: d["scheduledTaskId"] is String,
                  worktreeName: d["worktreeName"] as? String,
                  worktreePath: d["worktreePath"] as? String,
                  turnOpenAt: int64(d["turnOpenAt"]),
                  account: account, org: org, filePath: file.path,
                  isStarred: (d["isStarred"] as? Bool) ?? false,
                  titleSetAtMs: int64(d["titleSetAtMs"]),
                  autoArchiveExempt: (d["autoArchiveExempt"] as? Bool) ?? false)
    }
}

/// Reads session entries, re-reading only files that changed since the last scan.
/// Claude's entries average a few hundred KB each, so a full read of thousands takes a while.
public final class SessionScanner: @unchecked Sendable {
    private struct CacheEntry: Codable {
        var mtime: Double
        var size: Int64
        var info: SessionInfo?
        /// Entries from older Quiver versions lack newer fields and are read again.
        var v: Int?
    }
    static let cacheVersion = 2

    private let env: QuiverEnvironment
    private var cache: [String: CacheEntry] = [:]
    private let lock = NSLock()
    private var loaded = false

    public init(env: QuiverEnvironment) { self.env = env }

    private func loadCache() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: env.sessionCacheFile),
           let c = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            cache = c
        }
    }

    public func saveCache() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: env.quiverDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: env.sessionCacheFile, options: .atomic) }
    }

    /// Every entry in every account/org folder of this data folder.
    public func scan(_ dir: DesktopDataDir, progress: (@Sendable (Int, Int) -> Void)? = nil) -> [SessionInfo] {
        lock.lock(); loadCache(); lock.unlock()
        let fm = FileManager.default
        var files: [(URL, String, String)] = []
        for acct in fm.children(of: dir.sessionsRoot) where fm.isDirectory(acct) {
            for org in fm.children(of: acct) where fm.isDirectory(org) {
                for f in fm.children(of: org) where f.lastPathComponent.hasPrefix("local_") && f.pathExtension == "json" {
                    files.append((f, acct.lastPathComponent, org.lastPathComponent))
                }
            }
        }
        var out: [SessionInfo] = []
        out.reserveCapacity(files.count)
        for (i, (f, acct, org)) in files.enumerated() {
            let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let size = Int64(vals?.fileSize ?? 0)
            lock.lock()
            let hit = cache[f.path]
            lock.unlock()
            if let hit, hit.mtime == mtime, hit.size == size, hit.v == Self.cacheVersion {
                if let info = hit.info { out.append(info) }
            } else {
                let info = readJSONObject(f).flatMap { SessionInfo(dict: $0, account: acct, org: org, file: f) }
                lock.lock()
                // A file that fails to parse may be mid-write; don't cache the failure.
                if info != nil { cache[f.path] = CacheEntry(mtime: mtime, size: size, info: info, v: Self.cacheVersion) }
                lock.unlock()
                if let info { out.append(info) }
            }
            if i % 200 == 0 { progress?(i, files.count) }
        }
        progress?(files.count, files.count)
        return out
    }
}

/// Maps transcript ids to their files in ~/.claude/projects.
public struct TranscriptIndex: Sendable {
    public var files: [String: URL] = [:]

    public init(env: QuiverEnvironment) {
        let fm = FileManager.default
        for proj in fm.children(of: env.projectsDir) where fm.isDirectory(proj) {
            for f in fm.children(of: proj) where f.pathExtension == "jsonl" {
                files[f.deletingPathExtension().lastPathComponent] = f
            }
        }
    }

    public init(files: [String: URL]) { self.files = files }

    public func transcript(for s: SessionInfo) -> URL? { s.cliSessionId.flatMap { files[$0] } }

    /// The transcript plus its sibling folder (subagents, tool results), if any.
    public func transcriptItems(for s: SessionInfo) -> [URL] {
        guard let t = transcript(for: s) else { return [] }
        var items = [t]
        let dir = t.deletingPathExtension()
        if FileManager.default.isDirectory(dir) { items.append(dir) }
        return items
    }

    public func size(for s: SessionInfo) -> Int64 {
        guard let t = transcript(for: s) else { return 0 }
        return Int64((try? t.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// One row in Quiver's merged session list.
public struct MergedSession: Sendable, Identifiable, Hashable {
    public var info: SessionInfo            // the newest copy
    public var startedIn: UUID?             // profile whose folder holds the original
    public var inProfiles: Set<UUID>
    public var id: String { info.id }
}

public enum SessionMerge {
    /// Groups copies by session id, keeps the newest, and works out where each one started.
    public static func merge(_ byProfile: [UUID: [SessionInfo]], copies: [UUID: Set<String>],
                             accountOwner: [String: UUID]) -> [MergedSession] {
        var rows: [String: MergedSession] = [:]
        let profileAccount = Dictionary(accountOwner.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        for (pid, infos) in byProfile {
            for info in infos {
                // Quiver's copies sit in the profile's own account folder; the same id in another
                // account's folder is an original.
                let isCopy = (copies[pid]?.contains(info.id) ?? false) && profileAccount[pid] == info.account
                if var row = rows[info.id] {
                    row.inProfiles.insert(pid)
                    if info.lastActivityAt > row.info.lastActivityAt { row.info = info }
                    if info.archiveStamp > row.info.archiveStamp {
                        row.info.isArchived = info.isArchived
                        row.info.archiveSetAtMs = info.archiveSetAtMs
                    }
                    if !isCopy && row.startedIn == nil { row.startedIn = accountOwner[info.account] ?? pid }
                    rows[info.id] = row
                } else {
                    rows[info.id] = MergedSession(info: info, startedIn: isCopy ? nil : (accountOwner[info.account] ?? pid), inProfiles: [pid])
                }
            }
        }
        return Array(rows.values)
    }

    /// Sessions that look mid-reply: a turn is open and the transcript changed in the last 90 seconds.
    public static func replying(_ sessions: [SessionInfo], transcripts: TranscriptIndex, now: Date = Date()) -> [SessionInfo] {
        sessions.filter { s in
            guard s.turnOpenAt != nil, !s.isArchived else { return false }
            if let t = transcripts.transcript(for: s), let m = FileManager.default.modificationDate(t) {
                return now.timeIntervalSince(m) < 90
            }
            return now.timeIntervalSince(s.lastActivity) < 90
        }
    }
}
