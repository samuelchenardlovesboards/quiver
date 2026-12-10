import Foundation

/// One-way sync (Sam, 2026-12-09): make one profile's session list match another's.
/// Sessions only in To are archived (not removed); From's sessions are added; titles, stars,
/// archived state and newer activity come from From. From is only read. To must be closed.

public struct MirrorChange: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable { case add, update, archive }
    public var kind: Kind
    public var session: SessionInfo
    /// Why an update happens ("renamed", "starred", "newer activity"…); for others, empty.
    public var reasons: [String] = []
    public var id: String { session.id }
}

public struct MirrorPlan: Sendable {
    public var fromName: String
    public var toName: String
    /// How many sessions From lists. Zero means syncing would archive everything in To.
    public var fromCount: Int
    public var changes: [MirrorChange] = []

    public var adds: [MirrorChange] { changes.filter { $0.kind == .add } }
    public var updates: [MirrorChange] { changes.filter { $0.kind == .update } }
    public var archives: [MirrorChange] { changes.filter { $0.kind == .archive } }
    public var isEmpty: Bool { changes.isEmpty }
}

/// What Undo needs: where To's list was backed up before the sync.
public struct MirrorUndo: Codable, Sendable, Hashable {
    public var toProfile: String
    public var toName: String
    public var fromName: String
    public var folder: String
    public var backup: String
    public var at: Date
    public var addedIDs: [String]
}

public enum MirrorError: Error, LocalizedError, Equatable {
    case toIsOpen, toNotReady, fromNotReady, fromEmpty, sameProfile, backupFailed, restoreFailed(String)
    public var errorDescription: String? {
        switch self {
        case .toIsOpen: "Its Claude is open. Quiver never writes into a Claude that's running."
        case .toNotReady: "That profile isn't signed in to its own account yet."
        case .fromNotReady: "The profile to sync from isn't signed in to its own account yet."
        case .fromEmpty: "The profile to sync from has no sessions, so syncing would archive everything."
        case .sameProfile: "Pick two different profiles."
        case .backupFailed: "Quiver couldn't back up the session list, so it didn't change anything."
        case .restoreFailed(let why): "Quiver couldn't put the backup back: \(why)"
        }
    }
}

extension SessionSync {
    /// The sessions a profile's Claude lists: its signed-in account/org folder only.
    func listed(_ p: SyncProfile) -> [SessionInfo] {
        guard let t = p.targetFolder?.standardizedFileURL.path else { return [] }
        let all = scanner.scan(p.dataDir).filter { $0.fileURL.deletingLastPathComponent().standardizedFileURL.path == t }
        // One entry per id; a duplicate file keeps the busier copy.
        return Array(Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.lastActivityAt >= b.lastActivityAt ? a : b }).values)
    }

    /// What a sync from `from` to `to` would change in `to`. Writes nothing.
    public func planMirror(from: SyncProfile, to: SyncProfile) throws -> MirrorPlan {
        guard from.id != to.id else { throw MirrorError.sameProfile }
        guard from.targetFolder != nil else { throw MirrorError.fromNotReady }
        guard to.targetFolder != nil else { throw MirrorError.toNotReady }
        let src = listed(from)
        let dst = Dictionary(listed(to).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var plan = MirrorPlan(fromName: from.name, toName: to.name, fromCount: src.count)
        let srcIDs = Set(src.map(\.id))
        for s in src.sorted(by: { $0.lastActivityAt > $1.lastActivityAt }) {
            guard let have = dst[s.id] else { plan.changes.append(MirrorChange(kind: .add, session: s)); continue }
            let r = Self.differences(from: s, to: have)
            if !r.isEmpty { plan.changes.append(MirrorChange(kind: .update, session: s, reasons: r)) }
        }
        for h in dst.values.sorted(by: { $0.lastActivityAt > $1.lastActivityAt }) where !srcIDs.contains(h.id) && !h.isArchived {
            plan.changes.append(MirrorChange(kind: .archive, session: h))
        }
        return plan
    }

    /// Why To's copy of a session needs updating to match From's.
    static func differences(from s: SessionInfo, to h: SessionInfo) -> [String] {
        var r: [String] = []
        if s.lastActivityAt > h.lastActivityAt { r.append("newer activity") }
        if s.title != h.title { r.append("renamed") }
        if s.isStarred != h.isStarred { r.append(s.isStarred ? "starred" : "unstarred") }
        if s.isArchived != h.isArchived { r.append(s.isArchived ? "archived" : "unarchived") }
        return r
    }

    /// Backs up To's session list, then makes it match From's. Returns what Undo needs.
    public func applyMirror(_ plan: MirrorPlan, from: SyncProfile, to: SyncProfile, state: inout SyncState,
                            progress: (@Sendable (String) -> Void)? = nil) throws -> (undo: MirrorUndo, errors: [String]) {
        guard !to.isOpen else { throw MirrorError.toIsOpen }
        guard let folder = to.targetFolder else { throw MirrorError.toNotReady }
        guard plan.fromCount > 0 else { throw MirrorError.fromEmpty }

        progress?("Backing up \(to.name)'s session list")
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let zip = env.backupsDir.appending(path: "Sync", directoryHint: .isDirectory)
            .appending(path: "\(ProfileStore.slug(to.name))-\(stamp).zip")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try backup(folder, zip) } catch { throw MirrorError.backupFailed }

        var errors: [String] = []
        let now = Date().milliseconds
        var added: [String] = []
        var copies = state.copySets()[to.id] ?? []

        progress?("Updating \(to.name)")
        for c in plan.changes {
            switch c.kind {
            case .add:
                guard let src = readJSONObject(c.session.fileURL) else { errors.append("Could not read “\(c.session.title)”"); continue }
                do {
                    try writeJSONObject(Self.makeCopy(from: src), to: folder.appending(path: "\(c.id).json"))
                    added.append(c.id); copies.insert(c.id)
                } catch { errors.append("Could not add “\(c.session.title)”") }
            case .update:
                let target = folder.appending(path: "\(c.id).json")
                guard let src = readJSONObject(c.session.fileURL), var dict = readJSONObject(target) else {
                    errors.append("Could not update “\(c.session.title)”"); continue
                }
                if c.reasons.contains("newer activity") {
                    for k in Self.contentKeys { if let v = src[k] { dict[k] = v } }
                    if copies.contains(c.id) { dict.removeValue(forKey: "turnOpenAt") }
                }
                for k in ["title", "titleSource", "titleSetAtMs", "previousTitles", "isStarred", "isArchived", "archiveSetAtMs"] {
                    if let v = src[k] { dict[k] = v } else if k != "isArchived" { dict.removeValue(forKey: k) }
                }
                do { try writeJSONObject(dict, to: target) } catch { errors.append("Could not update “\(c.session.title)”") }
            case .archive:
                let target = folder.appending(path: "\(c.id).json")
                guard var dict = readJSONObject(target) else { errors.append("Could not archive “\(c.session.title)”"); continue }
                dict["isArchived"] = true
                dict["archiveSetAtMs"] = now
                do { try writeJSONObject(dict, to: target) } catch { errors.append("Could not archive “\(c.session.title)”") }
            }
        }
        state.copies[to.id.uuidString] = copies.sorted()
        scanner.saveCache()
        let undo = MirrorUndo(toProfile: to.id.uuidString, toName: to.name, fromName: from.name,
                              folder: folder.path, backup: zip.path, at: Date(), addedIDs: added)
        return (undo, errors)
    }

    /// Puts To's session list back the way it was before the sync. To must be closed.
    public func undoMirror(_ undo: MirrorUndo, toIsOpen: Bool, state: inout SyncState) throws {
        guard !toIsOpen else { throw MirrorError.toIsOpen }
        let folder = URL(fileURLWithPath: undo.folder, isDirectory: true)
        let zip = URL(fileURLWithPath: undo.backup)
        guard fm.fileExists(atPath: zip.path) else { throw MirrorError.restoreFailed("the backup is gone") }
        let scratch = env.backupsDir.appending(path: "Sync/restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: scratch) }
        try restore(zip, scratch)
        let restored = scratch.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        guard fm.isDirectory(restored) else { throw MirrorError.restoreFailed("the backup doesn't hold that folder") }
        // Swap the folders: the synced one goes to the Trash, so even Undo can be undone by hand.
        if fm.fileExists(atPath: folder.path) {
            do { try trash(folder) } catch { throw MirrorError.restoreFailed("the current list couldn't go to the Trash") }
        }
        do { try fm.moveItem(at: restored, to: folder) } catch { throw MirrorError.restoreFailed(error.localizedDescription) }
        let added = Set(undo.addedIDs)
        if var c = state.copies[undo.toProfile] { c.removeAll { added.contains($0) }; state.copies[undo.toProfile] = c }
        scanner.saveCache()
    }

    /// With automatic sync off, the only cross-profile writes are Quiver's own actions (archive,
    /// Trash, auto-archive). Closed profiles got them at once; this hands the open one's share
    /// over once it has closed. Nothing is copied between accounts.
    @discardableResult
    public func applyPending(_ profiles: [SyncProfile], state: inout SyncState) -> [String] {
        var errors: [String] = []
        for p in profiles where !p.isOpen {
            // Only the profile's own account folder: a stale folder left by another account's
            // sign-in is never written (it once made a sync rewrite thousands of files).
            guard let t = p.targetFolder?.standardizedFileURL.path else { continue }
            for s in scanner.scan(p.dataDir) where s.fileURL.deletingLastPathComponent().standardizedFileURL.path == t {
                if state.tombstones[s.id] != nil {
                    do { try trash(s.fileURL) } catch { errors.append("Could not remove “\(s.title)” from \(p.name)") }
                } else if let o = state.archiveOverrides[s.id], o.archived != s.isArchived {
                    guard var dict = readJSONObject(s.fileURL) else { continue }
                    dict["isArchived"] = o.archived
                    dict["archiveSetAtMs"] = o.at
                    do { try writeJSONObject(dict, to: s.fileURL) } catch { errors.append("Could not update “\(s.title)” in \(p.name)") }
                }
            }
        }
        if !profiles.contains(where: \.isOpen) { state.archiveOverrides = [:] }
        scanner.saveCache()
        return errors
    }
}
