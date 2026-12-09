import Foundation

/// Archives Code-tab sessions that have had no activity for a while (Sam, 2026-12-09: "Archive
/// older than X days", default 14). Archiving only sets Claude's archived flag through the normal
/// archive sync, so a session can be unarchived any time, and Quiver never archives it again.
public enum AutoArchive {
    public struct Skip: Sendable, Equatable {
        /// Sessions with a running process or an open turn, or shown in an open Claude window.
        public var busy: Set<String> = []
        /// Pinned in Claude's sidebar.
        public var pinned: Set<String> = []
        /// Archived by Quiver before (and maybe unarchived since).
        public var archivedBefore: Set<String> = []
        public init(busy: Set<String> = [], pinned: Set<String> = [], archivedBefore: Set<String> = []) {
            self.busy = busy; self.pinned = pinned; self.archivedBefore = archivedBefore
        }
    }

    /// The sessions to archive now, oldest first.
    public static func candidates(_ sessions: [MergedSession], days: Int, now: Date = Date(), skip: Skip) -> [MergedSession] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return sessions.filter { m in
            let s = m.info
            return !s.isArchived
                && s.lastActivity < cutoff
                && s.turnOpenAt == nil
                && !s.scheduled                 // scheduled tasks run again later
                && !s.isStarred
                && !s.autoArchiveExempt
                && !skip.busy.contains(s.id)
                && !skip.pinned.contains(s.id)
                && !skip.archivedBefore.contains(s.id)
        }.sorted { $0.info.lastActivityAt < $1.info.lastActivityAt }
    }

    /// Session ids shown in a Claude window, from its Local Storage (open session, split panes).
    public static func shownSessions(layout kv: [Data: Data]) -> Set<String> {
        guard let raw = kv[ClaudeLayout.key("desktop-frame.paneStore.v1")], let text = ClaudeLayout.decode(raw) else { return [] }
        return ids(in: text)
    }

    /// Session ids pinned in Claude's sidebar (`dframe-store` pinnedOrder, `code:local_…`).
    public static func pinnedSessions(layout kv: [Data: Data]) -> Set<String> {
        var out: Set<String> = []
        for name in ["dframe-store", "LSS-persisted.dframe-local-slice", "LSS-persisted.starred-local-code-sessions"] {
            guard let raw = kv[ClaudeLayout.key(name)], let text = ClaudeLayout.decode(raw),
                  let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            let body = (obj["state"] as? [String: Any]) ?? (obj["value"] as? [String: Any]) ?? obj
            if let order = body["pinnedOrder"] as? [String] { out.formUnion(order.flatMap { ids(in: $0) }) }
            if let list = obj["value"] as? [String] { out.formUnion(list.flatMap { ids(in: $0) }) }
        }
        return out
    }

    static func ids(in text: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "local_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        let ns = text as NSString
        return Set(pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) })
    }

    /// Session ids that own a running process (Claude Code sets CLAUDE_CODE_HOST_SESSION_ID).
    public static func sessionsWithProcesses(_ processes: [ProcessRecord]) -> Set<String> {
        Set(processes.compactMap { $0.environment["CLAUDE_CODE_HOST_SESSION_ID"] })
    }
}
