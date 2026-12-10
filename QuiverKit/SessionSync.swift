import Foundation

/// A profile as the sync engine sees it.
public struct SyncProfile: Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var dataDir: DesktopDataDir
    /// Its Claude is running. We read it but never write into it.
    public var isOpen: Bool
    /// The account/org folder Claude lists for this profile. Nil until it has signed in and
    /// Quiver knows the account and org.
    public var targetFolder: URL?

    public init(id: UUID, name: String, dataDir: DesktopDataDir, isOpen: Bool, targetFolder: URL?) {
        self.id = id
        self.name = name
        self.dataDir = dataDir
        self.isOpen = isOpen
        self.targetFolder = targetFolder
    }
}

public struct ArchiveOverride: Codable, Sendable, Hashable {
    public var archived: Bool
    public var at: Int64
}

/// What Quiver remembers between syncs, in Quiver/sync-state.json.
public struct SyncState: Codable, Sendable {
    public var version = 1
    /// Session ids in each profile's target folder after the last sync, to notice deletions.
    public var present: [String: [String]] = [:]
    /// Session ids Quiver wrote into each profile (copies, not originals).
    public var copies: [String: [String]] = [:]
    /// Sessions removed somewhere; removed everywhere else too.
    public var tombstones: [String: Int64] = [:]
    /// Archive changes made in Quiver that the open profile hasn't received yet.
    public var archiveOverrides: [String: ArchiveOverride] = [:]
    /// Copies that disappeared from a profile (removed there by hand or by Claude). Quiver
    /// doesn't add them back to that profile, and doesn't remove the original anywhere else.
    public var declined: [String: [String]] = [:]
    /// Profiles whose session folder was backed up before Quiver first wrote to it.
    public var backedUp: [String] = []
    /// Starred session ids each profile had after the last sync, to tell which side changed a star.
    public var starredSeen: [String: [String]]? = nil
    /// Star changes an open profile hasn't received yet (profile id -> session id -> starred).
    public var starPending: [String: [String: Bool]]? = nil
    /// Sessions Quiver archived for being idle. Never archived by Quiver again, so unarchiving sticks.
    public var autoArchived: [String: Int64]? = nil
    /// The last one-way sync, so it can be undone.
    public var lastMirror: MirrorUndo? = nil
    public var lastSync: Date?

    public init() {}

    public static func load(_ env: QuiverEnvironment) -> SyncState {
        guard let data = try? Data(contentsOf: env.syncStateFile) else { return SyncState() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(SyncState.self, from: data)) ?? SyncState()
    }

    public func save(_ env: QuiverEnvironment) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: env.quiverDir, withIntermediateDirectories: true)
        try enc.encode(self).write(to: env.syncStateFile, options: .atomic)
    }

    public func copySets() -> [UUID: Set<String>] {
        var out: [UUID: Set<String>] = [:]
        for (k, v) in copies { if let id = UUID(uuidString: k) { out[id] = Set(v) } }
        return out
    }
}

public struct SyncReport: Sendable, CustomStringConvertible {
    public var added: [UUID: Int] = [:]
    public var updated: [UUID: Int] = [:]
    public var removed: [UUID: Int] = [:]
    public var skipped: [UUID: String] = [:]
    public var newTombstones = 0
    public var errors: [String] = []

    public var totalWrites: Int { added.values.reduce(0, +) + updated.values.reduce(0, +) + removed.values.reduce(0, +) }
    public var description: String {
        "added \(added.values.reduce(0, +)), updated \(updated.values.reduce(0, +)), removed \(removed.values.reduce(0, +)), tombstones +\(newTombstones), skipped \(skipped.count), errors \(errors.count)"
    }
}

/// Keeps every Code-tab session listed in every profile. Rules:
/// - Only closed profiles are written. The open one is read, and catches up at the next switch.
/// - Copies carry only plain session fields; account-bound fields (connectors, remote control,
///   bridge ids, Chrome tab groups) stay behind.
/// - The newest `lastActivityAt` wins for content; the newest archive time wins for archived;
///   the newest `titleSetAtMs` wins for the title; a star changed in one profile wins.
/// - A session removed from one profile is removed (to the Trash) from the others.
public final class SessionSync: @unchecked Sendable {
    /// Fields copied into another account's list. Everything else stays with its account.
    public static let copiedKeys: Set<String> = [
        "recordKind", "sessionId", "cliSessionId", "cwd", "originCwd", "createdAt", "lastActivityAt", "lastFocusedAt",
        "isArchived", "archiveSetAtMs", "isStarred", "permissionMode", "title", "titleSource", "titleSetAtMs",
        "previousTitles", "model", "effort", "completedTurns", "lastAssistantUuid", "lastAssistantCliSessionId",
        "gitAnchors", "gitAnchorsFolderRealpath", "folderPlace", "worktreePath", "worktreeName", "branch",
        "sourceBranch", "writtenBranches", "workedBranches", "prs", "prNumber", "prUrl", "prRepository", "prState",
        "forkedFromSessionId", "forkedAtMessageUuid", "planPath", "postTurnSummary", "postTurnSummaryFor",
        "shellFolders", "scheduledTaskId",
    ]
    /// Fields refreshed on an existing entry when another copy is newer.
    static let contentKeys: Set<String> = copiedKeys.subtracting(["recordKind", "sessionId", "createdAt", "isArchived", "archiveSetAtMs"])

    let env: QuiverEnvironment
    let scanner: SessionScanner
    let fm = FileManager.default
    /// Moves a file to the Trash. Replaceable in tests.
    public var trash: @Sendable (URL) throws -> Void = { url in try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    /// Backs up a folder before the first write. Replaceable in tests.
    public var backup: @Sendable (URL, URL) throws -> Void = { folder, zip in
        try FileManager.default.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true)
        let r = Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, zip.path], timeout: 600)
        if r.status != 0 { throw CocoaError(.fileWriteUnknown) }
    }

    /// Unpacks a backup made by `backup` into a folder. Replaceable in tests.
    public var restore: @Sendable (URL, URL) throws -> Void = { zip, dest in
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let r = Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, dest.path], timeout: 600)
        if r.status != 0 { throw CocoaError(.fileReadUnknown) }
    }

    public init(env: QuiverEnvironment, scanner: SessionScanner) {
        self.env = env
        self.scanner = scanner
    }

    // MARK: Sync

    /// Runs one sync. With `dryRun`, nothing is written and the report says what would change.
    public func run(_ profiles: [SyncProfile], state: inout SyncState, dryRun: Bool = false,
                    progress: (@Sendable (String) -> Void)? = nil) -> SyncReport {
        var report = SyncReport()
        let now = Date().milliseconds

        // 1. Read every entry from every profile.
        progress?("Reading sessions")
        var byProfile: [UUID: [SessionInfo]] = [:]
        for p in profiles { byProfile[p.id] = scanner.scan(p.dataDir) }

        func inTarget(_ p: SyncProfile) -> [SessionInfo] {
            guard let t = p.targetFolder?.standardizedFileURL.path else { return [] }
            return (byProfile[p.id] ?? []).filter { URL(fileURLWithPath: $0.filePath).deletingLastPathComponent().standardizedFileURL.path == t }
        }

        // 2. Notice sessions removed from a profile since the last sync. Only a removed original
        //    removes the session everywhere; a removed copy is just not added back there.
        var tombstones = state.tombstones
        var copies = state.copySets()
        var declined: [UUID: Set<String>] = [:]
        for (k, v) in state.declined { if let id = UUID(uuidString: k) { declined[id] = Set(v) } }
        for p in profiles {
            guard let folder = p.targetFolder, fm.isDirectory(folder), let prev = state.present[p.id.uuidString] else { continue }
            let current = Set(inTarget(p).map(\.id))
            let missing = Set(prev).subtracting(current).filter { tombstones[$0] == nil }
            guard !missing.isEmpty else { continue }
            if missing.count > max(25, prev.count / 4) {
                report.errors.append("\(p.name): \(missing.count) sessions are gone at once. Not treating that as deletions.")
                continue
            }
            for id in missing {
                if copies[p.id]?.contains(id) == true {
                    copies[p.id]?.remove(id)
                    declined[p.id, default: []].insert(id)
                } else {
                    tombstones[id] = now
                    report.newTombstones += 1
                }
            }
        }

        // 3. The winning copy of each session.
        var content: [String: SessionInfo] = [:]
        var archive: [String: (Bool, Int64, Int64)] = [:] // archived, stamp, lastActivity
        for infos in byProfile.values {
            for s in infos where tombstones[s.id] == nil {
                if let c = content[s.id] { if s.lastActivityAt > c.lastActivityAt { content[s.id] = s } } else { content[s.id] = s }
                let cand = (s.isArchived, s.archiveStamp, s.lastActivityAt)
                if let a = archive[s.id] {
                    if cand.1 > a.1 || (cand.1 == a.1 && cand.2 > a.2) { archive[s.id] = cand }
                } else { archive[s.id] = cand }
            }
        }
        for (id, o) in state.archiveOverrides where archive[id] != nil {
            if o.at >= archive[id]!.1 { archive[id] = (o.archived, o.at, archive[id]!.2) }
        }
        // Titles: the newest rename wins, even on a session with no newer activity.
        var titleWinner: [String: SessionInfo] = [:]
        for infos in byProfile.values {
            for s in infos where tombstones[s.id] == nil && (s.titleSetAtMs ?? 0) > 0 {
                if (s.titleSetAtMs ?? 0) > (titleWinner[s.id]?.titleSetAtMs ?? 0) { titleWinner[s.id] = s }
            }
        }
        // Stars: a profile whose star differs from what it had after the last sync changed it.
        var seen: [UUID: Set<String>] = [:]
        for (k, v) in state.starredSeen ?? [:] { if let id = UUID(uuidString: k) { seen[id] = Set(v) } }
        var star: [String: Bool] = [:]
        for p in profiles {
            let mine = inTarget(p)
            for s in mine where tombstones[s.id] == nil {
                if let was = seen[p.id] {
                    if s.isStarred != was.contains(s.id) { star[s.id] = s.isStarred }
                } else if s.isStarred {
                    star[s.id] = true          // first sync: a star anywhere is kept
                }
            }
        }
        // Changes that waited for a profile to close, unless someone changed that star since.
        for p in profiles {
            for (id, want) in state.starPending?[p.id.uuidString] ?? [:] where star[id] == nil && tombstones[id] == nil {
                star[id] = want
            }
        }

        // 4. Write into each closed profile.
        for p in profiles {
            guard !p.isOpen else { report.skipped[p.id] = "Claude is open"; continue }
            guard let folder = p.targetFolder else { report.skipped[p.id] = "Not signed in yet"; continue }
            let existing = Dictionary(inTarget(p).map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.lastActivityAt >= b.lastActivityAt ? a : b })
            var adds: [(String, SessionInfo)] = []
            var updates: [(SessionInfo, SessionInfo?, (Bool, Int64))] = []
            for (id, winner) in content {
                let want = archive[id] ?? (winner.isArchived, winner.archiveStamp, winner.lastActivityAt)
                if let have = existing[id] {
                    let newer = winner.lastActivityAt > have.lastActivityAt && winner.filePath != have.filePath
                    let archiveDiffers = have.isArchived != want.0
                    let titleDiffers = (titleWinner[id]?.titleSetAtMs ?? 0) > (have.titleSetAtMs ?? 0)
                    let starDiffers = star[id].map { $0 != have.isStarred } ?? false
                    if newer || archiveDiffers || titleDiffers || starDiffers { updates.append((have, newer ? winner : nil, (want.0, want.1))) }
                } else if declined[p.id]?.contains(id) != true {
                    adds.append((id, winner))
                }
            }
            // Tombstoned entries anywhere in this data folder go to the Trash.
            let doomed = (byProfile[p.id] ?? []).filter { tombstones[$0.id] != nil }

            report.added[p.id] = adds.count
            report.updated[p.id] = updates.count
            report.removed[p.id] = doomed.count
            if dryRun { continue }
            if adds.isEmpty && updates.isEmpty && doomed.isEmpty { continue }

            if !state.backedUp.contains(p.id.uuidString), fm.isDirectory(folder) {
                progress?("Backing up \(p.name)'s session list")
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                do {
                    try backup(folder, env.backupsDir.appending(path: "\(ProfileStore.slug(p.name))-\(stamp).zip"))
                    state.backedUp.append(p.id.uuidString)
                } catch {
                    report.errors.append("\(p.name): backup failed, so nothing was written.")
                    report.added[p.id] = 0; report.updated[p.id] = 0; report.removed[p.id] = 0
                    continue
                }
            } else if !state.backedUp.contains(p.id.uuidString) {
                state.backedUp.append(p.id.uuidString) // empty folder, nothing to back up
            }

            progress?("Adding sessions to \(p.name)")
            var written = copies[p.id] ?? []
            for (id, winner) in adds {
                guard let src = readJSONObject(winner.fileURL) else { report.errors.append("Could not read \(winner.filePath)"); continue }
                var copy = Self.makeCopy(from: src)
                let want = archive[id] ?? (winner.isArchived, winner.archiveStamp, winner.lastActivityAt)
                copy["isArchived"] = want.0
                if want.1 > 0 { copy["archiveSetAtMs"] = want.1 }
                if let st = star[id] { copy["isStarred"] = st }
                Self.applyTitle(from: titleWinner[id], to: &copy)
                do {
                    try writeJSONObject(copy, to: folder.appending(path: "\(id).json"))
                    written.insert(id)
                } catch { report.errors.append("Could not write \(id) to \(p.name)") }
            }
            for (have, newer, want) in updates {
                guard var dict = readJSONObject(have.fileURL) else { continue }
                if let newer, let src = readJSONObject(newer.fileURL) {
                    for k in Self.contentKeys { if let v = src[k] { dict[k] = v } }
                    if written.contains(have.id) { dict.removeValue(forKey: "turnOpenAt") }
                }
                dict["isArchived"] = want.0
                if want.1 > 0 { dict["archiveSetAtMs"] = want.1 }
                if let st = star[have.id] { dict["isStarred"] = st }
                if (titleWinner[have.id]?.titleSetAtMs ?? 0) > (int64(dict["titleSetAtMs"]) ?? 0) { Self.applyTitle(from: titleWinner[have.id], to: &dict) }
                do { try writeJSONObject(dict, to: have.fileURL) } catch { report.errors.append("Could not update \(have.id) in \(p.name)") }
            }
            for s in doomed {
                do { try trash(s.fileURL); written.remove(s.id) } catch { report.errors.append("Could not move \(s.id) to the Trash") }
            }
            copies[p.id] = written
        }
        if dryRun { return report }

        // 5. Remember what each profile holds now.
        var starredNow = state.starredSeen ?? [:]
        var pending = state.starPending ?? [:]
        for p in profiles where p.targetFolder != nil {
            let fresh = p.isOpen ? inTarget(p).map(\.id) : listIDs(in: p.targetFolder!)
            state.present[p.id.uuidString] = fresh.filter { tombstones[$0] == nil }
            // Open profiles keep what they really have; closed ones now have the winners.
            var starred = Set(inTarget(p).filter(\.isStarred).map(\.id))
            if !p.isOpen { for (id, st) in star { if st { starred.insert(id) } else { starred.remove(id) } } }
            starredNow[p.id.uuidString] = starred.sorted()
            if p.isOpen {
                let have = Dictionary(inTarget(p).map { ($0.id, $0.isStarred) }, uniquingKeysWith: { a, _ in a })
                let all = (pending[p.id.uuidString] ?? [:]).merging(star) { _, b in b }
                let waiting = all.filter { have[$0.key] != nil && have[$0.key] != $0.value }
                pending[p.id.uuidString] = waiting.isEmpty ? nil : waiting
            } else {
                pending[p.id.uuidString] = nil
            }
        }
        state.starredSeen = starredNow
        state.starPending = pending.isEmpty ? nil : pending
        state.copies = Dictionary(uniqueKeysWithValues: copies.map { ($0.key.uuidString, Array($0.value).sorted()) })
        state.tombstones = tombstones
        state.declined = Dictionary(uniqueKeysWithValues: declined.map { ($0.key.uuidString, Array($0.value).sorted()) })
        if !profiles.contains(where: \.isOpen) { state.archiveOverrides = [:] }
        state.lastSync = Date()
        scanner.saveCache()
        return report
    }

    func listIDs(in folder: URL) -> [String] {
        fm.children(of: folder).filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
    }

    /// Copies the title and its stamp from the copy with the newest rename.
    static func applyTitle(from winner: SessionInfo?, to dict: inout [String: Any]) {
        guard let winner, let src = readJSONObject(winner.fileURL) else { return }
        for k in ["title", "titleSource", "titleSetAtMs", "previousTitles"] { if let v = src[k] { dict[k] = v } }
    }

    public static func makeCopy(from src: [String: Any]) -> [String: Any] {
        var out = src.filter { copiedKeys.contains($0.key) }
        if out["isArchived"] == nil { out["isArchived"] = false }
        if out["permissionMode"] == nil { out["permissionMode"] = "default" }
        if out["originCwd"] == nil, let cwd = out["cwd"] { out["originCwd"] = cwd }
        return out
    }

    // MARK: Actions from Quiver

    /// Archives or unarchives sessions everywhere. Closed profiles change now; the open one
    /// gets it at the next switch.
    public func setArchived(_ ids: Set<String>, archived: Bool, profiles: [SyncProfile], state: inout SyncState) -> [String] {
        var errors: [String] = []
        let now = Date().milliseconds
        for id in ids { state.archiveOverrides[id] = ArchiveOverride(archived: archived, at: now) }
        for p in profiles where !p.isOpen {
            for s in scanner.scan(p.dataDir) where ids.contains(s.id) {
                guard var dict = readJSONObject(s.fileURL) else { continue }
                dict["isArchived"] = archived
                dict["archiveSetAtMs"] = now
                do { try writeJSONObject(dict, to: s.fileURL) } catch { errors.append("Could not update \(s.title) in \(p.name)") }
            }
        }
        if !profiles.contains(where: \.isOpen) { state.archiveOverrides = state.archiveOverrides.filter { !ids.contains($0.key) } }
        scanner.saveCache()
        return errors
    }

    /// Moves sessions to the Trash everywhere: the transcript, its file history, and every list
    /// entry in closed profiles. The open profile drops them at the next switch.
    public func trashSessions(_ sessions: [SessionInfo], profiles: [SyncProfile], transcripts: TranscriptIndex,
                              state: inout SyncState) -> (moved: Int, errors: [String]) {
        var errors: [String] = []
        var moved = 0
        let now = Date().milliseconds
        let ids = Set(sessions.map(\.id))
        for s in sessions {
            state.tombstones[s.id] = now
            var items = transcripts.transcriptItems(for: s)
            if let cli = s.cliSessionId {
                let fh = env.fileHistoryDir.appending(path: cli, directoryHint: .isDirectory)
                if fm.fileExists(atPath: fh.path) { items.append(fh) }
            }
            for item in items {
                do { try trash(item) } catch { errors.append("Could not move \(item.lastPathComponent) to the Trash") }
            }
            moved += 1
        }
        for p in profiles where !p.isOpen {
            for s in scanner.scan(p.dataDir) where ids.contains(s.id) {
                do { try trash(s.fileURL) } catch { errors.append("Could not remove \(s.title) from \(p.name)") }
            }
            if var present = state.present[p.id.uuidString] {
                present.removeAll { ids.contains($0) }
                state.present[p.id.uuidString] = present
            }
        }
        scanner.saveCache()
        return (moved, errors)
    }
}
