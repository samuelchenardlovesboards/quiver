import Foundation
import Darwin

// MARK: Worktrees

/// A git worktree Claude Desktop made for a session, from each profile's `git-worktrees.json`.
public struct WorktreeInfo: Sendable, Identifiable, Hashable {
    public var name: String
    public var path: String
    public var repo: String
    public var branch: String
    public var createdAt: Date?
    public var leasedBy: String?
    public var sessionTitle: String?
    public var profileID: UUID?
    public var bytes: Int64 = 0
    public var changedFiles = 0
    public var commitsOnlyHere = 0
    public var processesInside = 0
    public var checked = false
    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Safe = nothing changed, every commit exists elsewhere, nothing runs in it, no open session uses it.
    public var isSafe: Bool { checked && changedFiles == 0 && commitsOnlyHere == 0 && processesInside == 0 && leasedBy == nil }

    public var problem: String? {
        if !checked { return "Not checked" }
        if changedFiles > 0 { return "\(changedFiles) changed file\(changedFiles == 1 ? "" : "s")" }
        if commitsOnlyHere > 0 { return "\(commitsOnlyHere) commit\(commitsOnlyHere == 1 ? "" : "s") only here" }
        if processesInside > 0 { return "Something is running in it" }
        if leasedBy != nil { return "Used by an open session" }
        return nil
    }
}

public enum WorktreeScanner {
    /// Lists worktrees from every data folder, without checking them yet.
    public static func list(dataDirs: [(UUID, DesktopDataDir)], sessions: [String: SessionInfo]) -> [WorktreeInfo] {
        var out: [String: WorktreeInfo] = [:]
        for (pid, dir) in dataDirs {
            guard let obj = readJSONObject(dir.worktreesURL), let wts = obj["worktrees"] as? [String: [String: Any]] else { continue }
            for (name, w) in wts {
                guard let path = w["path"] as? String, FileManager.default.isDirectory(URL(fileURLWithPath: path)) else { continue }
                var lease = w["leasedBy"] as? String
                // A lease from a session that's archived or gone doesn't count as in use.
                if let l = lease, let s = sessions[l], s.isArchived { lease = nil }
                if let l = lease, sessions[l] == nil { lease = nil }
                let title = (w["leasedBy"] as? String).flatMap { sessions[$0]?.title } ?? (w["lastLessee"] as? String).flatMap { sessions[$0]?.title }
                let info = WorktreeInfo(name: name, path: path, repo: (w["baseRepo"] as? String) ?? "",
                                        branch: (w["branch"] as? String) ?? "",
                                        createdAt: int64(w["createdAt"]).map { Date(milliseconds: $0) },
                                        leasedBy: lease, sessionTitle: title, profileID: pid)
                if out[path] == nil || lease != nil { out[path] = info }
            }
        }
        return out.values.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }

    /// Runs git and du on one worktree.
    public static func check(_ w: WorktreeInfo, processes: [ProcessRecord]) -> WorktreeInfo {
        var w = w
        let dir = w.url
        let status = Shell.git(["status", "--porcelain"], in: dir)
        w.changedFiles = status.status == 0 ? status.out.split(separator: "\n").count : 1
        var revArgs = ["rev-list", "--count", "HEAD", "--not"]
        if !w.branch.isEmpty { revArgs.append("--exclude=refs/heads/\(w.branch)") }
        revArgs += ["--branches", "--remotes", "--tags"]
        let rev = Shell.git(revArgs, in: dir)
        w.commitsOnlyHere = rev.status == 0 ? (Int(rev.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1) : 1
        let prefix = dir.standardizedFileURL.path + "/"
        w.processesInside = processes.filter { ($0.cwd.map { ($0 + "/").hasPrefix(prefix) } ?? false) }.count
        w.bytes = Shell.diskSize(dir)
        w.checked = true
        return w
    }

    /// Moves the worktree folder to the Trash, then tells git it's gone. The branch stays.
    public static func trash(_ w: WorktreeInfo) throws {
        try FileManager.default.trashItem(at: w.url, resultingItemURL: nil)
        if !w.repo.isEmpty { _ = Shell.git(["worktree", "prune"], in: URL(fileURLWithPath: w.repo, isDirectory: true)) }
    }
}

// MARK: Storage

public struct StorageItem: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case oldSessions, fileHistory, logs, cache, codeVersion
    }
    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String
    public var urls: [URL]
    public var bytes: Int64
    public var profileID: UUID?
    /// Set when the item can't be cleared right now (for example, that Claude is open).
    public var blockedReason: String?
    /// For old sessions: which sessions.
    public var sessions: [SessionInfo] = []
}

public enum StorageScanner {
    static let cacheFolders = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache", "GPUPersistentCache"]

    static func olderThan(_ days: Int, in dir: URL, now: Date) -> [URL] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return FileManager.default.children(of: dir).filter { (FileManager.default.modificationDate($0) ?? now) < cutoff }
    }

    static func size(_ urls: [URL]) -> Int64 { urls.reduce(0) { $0 + Shell.diskSize($1) } }

    public static func oldSessions(_ merged: [MergedSession], days: Int, transcripts: TranscriptIndex, now: Date = Date()) -> StorageItem {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400).milliseconds
        let old = merged.map(\.info).filter { $0.lastActivityAt < cutoff && $0.turnOpenAt == nil }
        let bytes = old.reduce(Int64(0)) { $0 + transcripts.size(for: $1) }
        return StorageItem(id: "oldSessions", kind: .oldSessions, title: "Sessions older than \(days) days",
                           detail: "\(old.count) session\(old.count == 1 ? "" : "s"). Removed from every profile; they can't be continued after.",
                           urls: [], bytes: bytes, sessions: old)
    }

    public static func logs(env: QuiverEnvironment, days: Int, now: Date = Date()) -> StorageItem {
        let urls = olderThan(days, in: env.fileHistoryDir, now: now) + olderThan(days, in: env.debugDir, now: now)
            + olderThan(days, in: env.shellSnapshotsDir, now: now) + olderThan(days, in: env.claudeLogsDir, now: now)
        return StorageItem(id: "logs", kind: .fileHistory, title: "File history, logs and debug files",
                           detail: "\(urls.count) item\(urls.count == 1 ? "" : "s") older than \(days) days.", urls: urls, bytes: size(urls))
    }

    public static func caches(profile: Profile, isOpen: Bool) -> StorageItem {
        let urls = cacheFolders.map { profile.dataDir.appending(path: $0, directoryHint: .isDirectory) }.filter { FileManager.default.isDirectory($0) }
        return StorageItem(id: "cache-\(profile.id)", kind: .cache, title: "Claude caches · \(profile.name)",
                           detail: "Claude rebuilds these when it needs them.", urls: urls, bytes: size(urls),
                           profileID: profile.id, blockedReason: isOpen ? "Skipped while this Claude is open" : nil)
    }

    /// Old Claude Code builds. Keeps the newest two and any that are running.
    public static func codeVersions(env: QuiverEnvironment, profiles: [Profile], processes: [ProcessRecord]) -> StorageItem {
        let running = Set(processes.map(\.path))
        func isRunning(_ dir: URL) -> Bool { running.contains { $0.hasPrefix(dir.path + "/") || $0 == dir.path } }
        var old: [URL] = []
        let cli = FileManager.default.children(of: env.cliVersionsDir).sorted { compareVersions($0.lastPathComponent, $1.lastPathComponent) }
        old += cli.dropLast(2).filter { !isRunning($0) }
        for p in profiles {
            let builds = FileManager.default.children(of: p.dataDir.appending(path: "claude-code", directoryHint: .isDirectory))
                .filter { FileManager.default.isDirectory($0) }
                .sorted { compareVersions($0.lastPathComponent, $1.lastPathComponent) }
            old += builds.dropLast(1).filter { !isRunning($0) }
        }
        return StorageItem(id: "versions", kind: .codeVersion, title: "Old Claude Code versions",
                           detail: old.isEmpty ? "Nothing old. Keeps the running one and the newest two."
                                               : old.map(\.lastPathComponent).joined(separator: ", "),
                           urls: old, bytes: size(old))
    }

    /// True when version a is older than b ("2.1.251" < "2.1.332").
    public static func compareVersions(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y }
        }
        return a < b
    }
}

// MARK: Leftover processes

public struct LeftoverProcess: Sendable, Identifiable, Hashable {
    public var record: ProcessRecord
    public var ports: [Int]
    public var hostSessionID: String?
    public var id: Int32 { record.pid }
}

public struct LeftoverGroup: Sendable, Identifiable, Hashable {
    public var folder: String
    public var folderExists: Bool
    public var hostSessionID: String?
    public var processes: [LeftoverProcess]
    public var id: String { (hostSessionID ?? "") + "|" + folder }
    public var memory: UInt64 { processes.reduce(0) { $0 + $1.record.residentBytes } }
}

public enum LeftoverScanner {
    /// Processes started by a Claude Code session whose session has ended: they carry
    /// `CLAUDECODE=1` and their `CLAUDE_PID` is gone. Apps in /Applications (like Google Chrome)
    /// and processes of sessions that are running again are never listed.
    public static func scan(processes: [ProcessRecord]) -> [LeftoverGroup] {
        let myPID = getpid()
        func sessionAlive(_ r: ProcessRecord) -> Bool {
            guard let s = r.environment["CLAUDE_PID"], let pid = Int32(s) else { return false }
            guard ProcessTable.isAlive(pid) else { return false }
            return (ProcessTable.path(pid) ?? "").lowercased().contains("claude")
        }
        let liveHostSessions = Set(processes.filter { $0.environment["CLAUDECODE"] == "1" && sessionAlive($0) }
            .compactMap { $0.environment["CLAUDE_CODE_HOST_SESSION_ID"] })
        let candidates = processes.filter { r in
            guard r.pid != myPID, r.environment["CLAUDECODE"] == "1", r.environment["CLAUDE_PID"] != nil else { return false }
            if r.path.hasPrefix("/Applications/") || r.path.hasPrefix("/System/") { return false }
            if r.path.lowercased().contains("/claude.app/") { return false }
            if sessionAlive(r) { return false }
            if let host = r.environment["CLAUDE_CODE_HOST_SESSION_ID"], liveHostSessions.contains(host) { return false }
            return true
        }
        let ports = listeningPorts(candidates.map(\.pid))
        var groups: [String: LeftoverGroup] = [:]
        for r in candidates {
            let folder = r.cwd ?? r.environment["PWD"] ?? "Unknown folder"
            let host = r.environment["CLAUDE_CODE_HOST_SESSION_ID"]
            let key = (host ?? "") + "|" + folder
            let lp = LeftoverProcess(record: r, ports: ports[r.pid] ?? [], hostSessionID: host)
            if groups[key] == nil {
                groups[key] = LeftoverGroup(folder: folder, folderExists: FileManager.default.isDirectory(URL(fileURLWithPath: folder)),
                                            hostSessionID: host, processes: [])
            }
            groups[key]!.processes.append(lp)
        }
        return groups.values.sorted { $0.memory > $1.memory }
    }

    static func listeningPorts(_ pids: [Int32]) -> [Int32: [Int]] {
        guard !pids.isEmpty else { return [:] }
        let r = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-Fpn", "-p", pids.map(String.init).joined(separator: ",")], timeout: 20)
        var out: [Int32: [Int]] = [:]
        var current: Int32?
        for line in r.out.split(separator: "\n") {
            if line.hasPrefix("p") { current = Int32(line.dropFirst()) }
            if line.hasPrefix("n"), let c = current, let port = Int(line.split(separator: ":").last ?? "") {
                if !(out[c]?.contains(port) ?? false) { out[c, default: []].append(port) }
            }
        }
        return out
    }

    /// Asks a process to stop (SIGTERM).
    @discardableResult
    public static func end(_ pid: Int32) -> Bool { kill(pid, SIGTERM) == 0 }
}

public extension Int64 {
    var byteString: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

public extension UInt64 {
    var byteString: String { ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .memory) }
}
