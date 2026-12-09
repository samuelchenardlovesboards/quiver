import Foundation

/// Keeps Claude's window looking the same across profiles: the open session, split and side
/// panes, terminal tabs, pinned and grouped sessions, folded sections, sidebar, filters, unsent
/// drafts, where each session was scrolled to, and the window's size.
///
/// Claude keeps these in its Local Storage (a LevelDB under `<data folder>/Local Storage/leveldb`,
/// origin `https://claude.ai`) and in `window-state.json`. On a switch, Quiver copies a fixed list
/// of these entries from the Claude you're leaving into the one you're opening, while both are
/// closed. Nothing about the account, sign-in, chats or caches is copied.
public enum ClaudeLayout {
    /// Copied as they are; removed from the target when the source doesn't have them.
    public static let exactKeys: [String] = [
        "desktop-frame.paneStore.v1",                    // open session and split panes
        "epitaxy.sidePaneStore.v1",                      // side panes per session
        "epitaxy.terminalTabs.v1",                       // terminal tabs per session
        "epitaxy.sessionRailSections",
        "persisted.epitaxy.sessionRailShown",
        "dframe-store",                                  // sidebar: width, pins, folded groups, mode
        "LSS-persisted.dframe-local-slice",
        "LSS-sidebar-selected-mode",
        "LSS-persisted.starred-local-code-sessions",
        "LSS-persisted.starred-session-groups",
        "LSS-persisted.starred-local-routines",
        "dframe-starred-routine-ids",
        "dframe-code-pinned-project-ids",               // pinned project folders
        "dframe-code-project-choice-ids",
        "epitaxy-starred-environment-ids",
        "epitaxy.leftOff.v1",                            // scroll position per session
        "epitaxy-unread-v1",
        "code-session-pills",                            // model and effort per session
        "LSS-persisted.code-sessions-status-filter",
        "LSS-persisted.code-sessions-activity-days-filter",
        "LSS-persisted.code-sessions-state-activity-days",
        "LSS-persisted.code-sessions-show-empty-projects",
        "LSS-persisted.code-sessions-selected-environments",
    ]

    /// Every key with this prefix is copied, and the target's extras removed (unsent drafts).
    public static let prefixKeys: [String] = ["composer-draft:epitaxy-local_"]

    /// JSON whose `value` is a map keyed `<account>/<org>`: the source account's entry is copied
    /// to the target account's entry (sidebar sections, session groups).
    public static let accountScopedKeys: [String] = [
        "LSS-persisted.dframe-code-sections",
        "LSS-persisted.dframe-group-scopes",
    ]

    /// Keys that end in the account UUID: copied from the source account's name to the target's.
    public static let accountNamedPrefixes: [String] = ["LSS-persisted.code-projects-order."]

    public static let windowStateFile = "window-state.json"

    public struct Who: Sendable, Equatable {
        public var account: String?
        public var org: String?
        public init(account: String?, org: String?) { self.account = account?.lowercased(); self.org = org?.lowercased() }
        var scope: String? { account.flatMap { a in org.map { "\(a)/\($0)" } } }
    }

    public struct Plan: Equatable {
        public var puts: [Data: Data] = [:]
        public var deletes: Set<Data> = []
        public var isEmpty: Bool { puts.isEmpty && deletes.isEmpty }
    }

    // MARK: Keys and values as Chromium stores them

    static let originPrefix = Data("_https://claude.ai".utf8) + Data([0])

    /// A Local Storage key: origin, NUL, then 0x01 and the Latin-1 name (all our names are ASCII).
    public static func key(_ name: String) -> Data { originPrefix + Data([1]) + Data(name.utf8) }

    /// The name of a claude.ai key, or nil for another origin.
    static func name(of key: Data) -> String? {
        guard key.starts(with: originPrefix) else { return nil }
        return decode(key.dropFirst(originPrefix.count))
    }

    /// Values (and key names) start with 0x01 for Latin-1 or 0x00 for UTF-16LE.
    static func decode(_ d: Data) -> String? {
        guard let first = d.first else { return nil }
        let body = d.dropFirst()
        switch first {
        case 1: return String(data: body, encoding: .isoLatin1)
        case 0: return String(data: body, encoding: .utf16LittleEndian)
        default: return nil
        }
    }

    static func encode(_ s: String) -> Data {
        if let latin = s.data(using: .isoLatin1, allowLossyConversion: false) { return Data([1]) + latin }
        return Data([0]) + (s.data(using: .utf16LittleEndian) ?? Data())
    }

    // MARK: The plan

    /// What to write into `target` so it matches `source`. Pure: no files.
    public static func plan(source: [Data: Data], target: [Data: Data], from: Who, to: Who) -> Plan {
        var p = Plan()
        func put(_ k: Data, _ v: Data) { if target[k] != v { p.puts[k] = v } }
        func drop(_ k: Data) { if target[k] != nil { p.deletes.insert(k) } }

        for name in exactKeys {
            let k = key(name)
            if let v = source[k] { put(k, v) } else { drop(k) }
        }

        for prefix in prefixKeys {
            let pk = key(prefix)
            let src = source.filter { $0.key.starts(with: pk) }
            for (k, v) in src { put(k, v) }
            for k in target.keys where k.starts(with: pk) && src[k] == nil { drop(k) }
        }

        if let fromAcct = from.account, let toAcct = to.account {
            for prefix in accountNamedPrefixes {
                if let v = source[key(prefix + fromAcct)] { put(key(prefix + toAcct), v) }
            }
        }

        if let fromScope = from.scope, let toScope = to.scope {
            for name in accountScopedKeys {
                let k = key(name)
                guard let merged = mergeScoped(source: source[k], target: target[k], from: fromScope, to: toScope) else { continue }
                put(k, merged)
            }
        }
        return p
    }

    /// Copies `value[from]` of the source's JSON into `value[to]` of the target's JSON.
    static func mergeScoped(source: Data?, target: Data?, from: String, to: String) -> Data? {
        guard let srcText = source.flatMap(decode),
              let src = (try? JSONSerialization.jsonObject(with: Data(srcText.utf8))) as? [String: Any],
              let srcMap = src["value"] as? [String: Any],
              let entry = srcMap[from] else { return nil }
        var out = src
        if let dstText = target.flatMap(decode),
           let dst = (try? JSONSerialization.jsonObject(with: Data(dstText.utf8))) as? [String: Any] {
            out = dst
            if let t = src["timestamp"] { out["timestamp"] = t }
        }
        var map = out["value"] as? [String: Any] ?? [:]
        map[to] = entry
        out["value"] = map
        guard let json = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]),
              let text = String(data: json, encoding: .utf8) else { return nil }
        return encode(text)
    }

    // MARK: Doing it

    public struct Result: Sendable, Equatable {
        public var changed = 0
        public var windowCopied = false
        public var error: String?
    }

    /// When Claude last wrote its Local Storage: the profile used most recently has the newest.
    public static func lastUsed(_ dataDir: URL) -> Date? {
        FileManager.default.children(of: leveldb(dataDir)).filter { $0.pathExtension == "log" }
            .compactMap { FileManager.default.modificationDate($0) }.max()
    }

    static func leveldb(_ dataDir: URL) -> URL {
        dataDir.appending(path: "Local Storage", directoryHint: .isDirectory).appending(path: "leveldb", directoryHint: .isDirectory)
    }

    /// Copies the layout from one closed Claude data folder into another. Backs up the target's
    /// Local Storage first and puts it back if the result doesn't read back right.
    public static func carry(from source: URL, who fromWho: Who, to target: URL, who toWho: Who,
                             backupTo backup: URL) -> Result {
        var r = Result()
        let fm = FileManager.default
        let srcDB = leveldb(source), dstDB = leveldb(target)

        let srcWindow = source.appending(path: windowStateFile)
        let dstWindow = target.appending(path: windowStateFile)
        if let w = try? Data(contentsOf: srcWindow), (try? Data(contentsOf: dstWindow)) != w {
            try? w.write(to: dstWindow, options: .atomic)
            r.windowCopied = true
        }

        guard fm.isDirectory(srcDB), fm.isDirectory(dstDB) else { return r }   // a fresh profile: nothing yet
        let plan = plan(source: LevelDB.read(folder: srcDB), target: LevelDB.read(folder: dstDB), from: fromWho, to: toWho)
        guard !plan.isEmpty else { return r }

        do {
            try? fm.removeItem(at: backup)
            try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: dstDB, to: backup)
        } catch {
            r.error = "Couldn't back up the layout, so nothing was changed."
            return r
        }

        do {
            try LevelDB.append(folder: dstDB, puts: plan.puts.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map { ($0.key, $0.value) },
                               deletes: plan.deletes.sorted { $0.lexicographicallyPrecedes($1) })
        } catch {
            r.error = "Couldn't write the layout (\(error)), so nothing was changed."
            return r
        }

        let after = LevelDB.read(folder: dstDB)
        let ok = plan.puts.allSatisfy { after[$0.key] == $0.value } && plan.deletes.allSatisfy { after[$0] == nil }
        if !ok {
            try? fm.removeItem(at: dstDB)
            try? fm.copyItem(at: backup, to: dstDB)
            r.error = "The layout didn't read back right, so the old one was put back."
            return r
        }
        r.changed = plan.puts.count + plan.deletes.count
        return r
    }
}
