import AppKit
import SwiftUI
import QuiverKit

enum SidebarItem: Hashable {
    case profile(UUID)
    case cleanup
}

enum CleanTab: String, CaseIterable, Identifiable {
    case storage = "Storage"
    case sessions = "Sessions"
    case running = "Still Running"
    var id: String { rawValue }
}

struct SyncRequest: Identifiable {
    let id = UUID()
    var from: UUID?
    var to: UUID?
}

struct SyncFailure: LocalizedError {
    var text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

enum HUDState: Equatable {
    case working(String)
    case switching(name: String, detail: String)
    case done(name: String)
}

/// Everything the windows, menu bar and floating bar show, and every action they take.
@Observable
final class AppModel {
    static let shared = AppModel()

    let env = QuiverEnvironment.fromDefaults()
    let scanner: SessionScanner

    var profiles: [Profile] = []
    var dismissedAccounts: [String] = []
    var activeProfileID: UUID?
    var running: [ClaudeInstance] = []
    var facts: [UUID: DesktopDataDir.ConfigFacts] = [:]
    var usage: [UUID: UsageSummary] = [:]
    /// Live usage per profile (Sam approved the live endpoint on 2026-12-09).
    var live: [UUID: LiveState] = [:]
    /// Set when Sam says no to the Keychain prompt: live checks stop until he clicks Try Again.
    var keychainBlocked = false
    var chromeProfiles: [ChromeProfile] = []

    var selection: SidebarItem?
    var cleanTab: CleanTab = .storage
    var hud: HUDState?
    var isSwitching = false
    var needsOnboarding = false

    // Sessions
    var sessions: [MergedSession] = []
    var sessionsByProfile: [UUID: [SessionInfo]] = [:]
    var sessionsLoading = false
    var sessionsProgress = 0.0
    var transcripts = TranscriptIndex(files: [:])
    var syncState: SyncState
    var syncRequest: SyncRequest?
    var isMirroring = false

    // Clean Up
    var worktrees: [WorktreeInfo] = []
    var worktreesChecking = false
    var storageItems: [StorageItem] = []
    var storageScanning = false
    var cleanupResult: String?
    var leftovers: [LeftoverGroup] = []
    var leftoversScanning = false

    private var timers: [Timer] = []

    init() {
        scanner = SessionScanner(env: env)
        syncState = SyncState.load(env)
        let file = ProfileStore.load(env)
        profiles = file.profiles
        dismissedAccounts = file.dismissedAccounts ?? []
        activeProfileID = file.activeProfileID
        needsOnboarding = profiles.isEmpty
        selection = profiles.first.map { .profile($0.id) }
        refresh()
    }

    // MARK: Refresh

    func start() {
        guard timers.isEmpty else { return }
        timers.append(Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.refreshRunning() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.refresh() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { if AppModel.shared.autoArchiveDue { AppModel.shared.loadSessions() } }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: Self.livePollEvery, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.pollLiveUsage() }
        })
        pollLiveUsage()
        let nc = NSWorkspace.shared.notificationCenter
        let claudeID = env.claudeBundleID
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == claudeID else { return }
                MainActor.assumeIsolated {
                    AppModel.shared.refreshRunning()
                    if name == NSWorkspace.didTerminateApplicationNotification { AppModel.shared.claudeQuitOnItsOwn() }
                }
            }
        }
        loadSessions()
    }

    func refresh() {
        refreshRunning()
        for p in profiles {
            facts[p.id] = p.desktop.configFacts()
        }
        pinAccounts()
        refreshSavedUsage()
        chromeProfiles = Chrome.profiles(env)
        linkMatchingChrome()
    }

    /// A profile with no account yet takes the first one its Claude signs in to (see AccountStatus).
    func pinAccounts() {
        var changed = false
        for i in profiles.indices {
            let others = profiles.indices.filter { $0 != i }.compactMap { account(of: profiles[$0]) }
            if let a = AccountStatus.accountToPin(expected: profiles[i].expectedAccount,
                                                  signedIn: facts[profiles[i].id]?.accountUUID, otherProfiles: others) {
                profiles[i].expectedAccount = a
                changed = true
            }
        }
        if changed { saveProfiles() }
    }

    /// Once per profile: if it has no Chrome link yet and a Chrome profile's Claude extension is
    /// signed in to its account, link that one. After that the user's choice stands, even "None".
    func linkMatchingChrome() {
        var changed = false
        for i in profiles.indices where profiles[i].chromeLinkSettled != true {
            if profiles[i].chromeProfileDir != nil { profiles[i].chromeLinkSettled = true; changed = true; continue }
            guard let match = chromeProfiles.signedIn(to: account(of: profiles[i])).first else { continue }
            profiles[i].chromeProfileDir = match.dir
            profiles[i].chromeLinkSettled = true
            changed = true
        }
        if changed { saveProfiles() }
    }

    // MARK: Usage

    struct LiveState {
        var usage: LiveUsage?
        var org: String?
        var lastAttempt: Date?
        var error: LiveUsageError?
        var checking = false
    }

    static let livePollEvery: TimeInterval = 180

    private var historyLog: UsageHistoryLog { UsageHistoryLog(url: env.usageHistoryFile) }

    /// Saved readings for each profile's own org: every profile's Claude file (a Claude signed in
    /// to another account earlier wrote that account's readings there) plus Quiver's own log.
    func refreshSavedUsage() {
        let dirs = profiles.map(\.desktop)
        let all = UsageOrgs.pooled(dirs.map { UsageReader.samples(in: $0) } + [historyLog.samples()])
        for p in profiles {
            let liveOrg = accountStatus(p) == .ok ? live[p.id]?.org : nil
            let org = liveOrg ?? account(of: p).flatMap { UsageOrgs.org(forAccount: $0, in: dirs) }
            guard let org else { usage[p.id] = nil; continue }
            usage[p.id] = UsageSummary.make(samples: all.filter { $0.org == org }, preferredOrg: org)
        }
    }

    /// Asks Anthropic for each signed-in profile's usage. `force` skips the one-minute spacing.
    func pollLiveUsage(force: Bool = false) {
        if env.isTestMode { return }
        if keychainBlocked && !force { return }
        if force { keychainBlocked = false }
        for p in profiles {
            guard facts[p.id]?.signedIn == true else {
                live[p.id] = LiveState(usage: live[p.id]?.usage, org: live[p.id]?.org, lastAttempt: Date(), error: .notSignedIn)
                continue
            }
            if case .wrongAccount = accountStatus(p) {
                // Never show another account's numbers on this profile.
                live[p.id] = LiveState(usage: nil, org: nil, lastAttempt: Date(), error: .wrongAccount)
                continue
            }
            var state = live[p.id] ?? LiveState()
            if state.checking { continue }
            if !force, let last = state.lastAttempt, Date().timeIntervalSince(last) < 60 { continue }
            state.checking = true
            state.lastAttempt = Date()
            live[p.id] = state
            let id = p.id, dir = p.desktop, account = account(of: p)
            Task {
                do {
                    let r = try await LiveUsageService.shared.fetch(dir, account: account)
                    self.finishLive(id, result: r)
                } catch {
                    let e = (error as? LiveUsageError) ?? .network(error.localizedDescription)
                    if e == .keychainDenied {
                        self.keychainBlocked = true
                        await LiveUsageService.shared.forgetKey()
                    }
                    self.live[id]?.error = e
                    self.live[id]?.checking = false
                }
            }
        }
    }

    private func finishLive(_ id: UUID, result r: LiveUsageService.Result) {
        let previous = live[id]
        live[id] = LiveState(usage: r.usage, org: r.org ?? previous?.org, lastAttempt: Date(), error: nil, checking: false)
        if let org = r.org ?? previous?.org {
            let entry = UsageHistoryLog.Entry(time: r.usage.fetchedAt, org: org, account: r.account,
                                              weekly: r.usage.weekly?.percent, fiveHour: r.usage.fiveHour?.percent,
                                              weeklyResetsAt: r.usage.weekly?.resetsAt)
            if UsageHistoryLog.shouldAppend(entry, after: lastLogged[org]) {
                do {
                    try historyLog.append(entry)
                    lastLogged[org] = entry
                } catch {
                    NSLog("Quiver: couldn't write usage history: %@", error.localizedDescription)
                }
            }
        }
        refreshSavedUsage()
    }

    private var lastLogged: [String: UsageHistoryLog.Entry] = [:]

    /// What a profile shows: live when fresh, else the last saved reading.
    func display(_ p: Profile) -> UsageDisplay {
        UsageDisplay.make(live: live[p.id]?.usage, saved: usage[p.id])
    }

    func refreshRunning() {
        let now = ClaudeApp.runningInstances(env: env)
        if now != running { running = now }
    }

    // MARK: Lookups

    func profile(_ id: UUID?) -> Profile? { profiles.first { $0.id == id } }

    func profile(for instance: ClaudeInstance) -> Profile? {
        let path = instance.dataDir.standardizedFileURL.path
        return profiles.first { $0.dataDir.standardizedFileURL.path == path }
    }

    func instance(for p: Profile) -> ClaudeInstance? {
        let path = p.dataDir.standardizedFileURL.path
        return running.first { $0.dataDir.standardizedFileURL.path == path }
    }

    func isOpen(_ p: Profile) -> Bool { instance(for: p) != nil }

    /// The profile in use: the one whose Claude is open, else the one Quiver opened last.
    var activeProfile: Profile? {
        let open = profiles.filter(isOpen)
        if open.count == 1 { return open[0] }
        if let a = profile(activeProfileID), open.isEmpty || open.contains(a) { return a }
        return open.first
    }

    /// The claude.ai account a profile is for: the one it was set up with (or first signed in to),
    /// else whatever its Claude is signed in to now.
    func account(of p: Profile) -> String? {
        (p.expectedAccount ?? facts[p.id]?.accountUUID)?.lowercased()
    }

    /// Whether the profile's Claude is signed in to the profile's own account.
    func accountStatus(_ p: Profile) -> AccountStatus {
        AccountStatus.check(expected: p.expectedAccount, signedIn: facts[p.id]?.accountUUID)
    }

    /// "hello@palisade" when another profile has that account, else "account aaaa0001".
    func accountName(_ account: String) -> String {
        profiles.first { $0.expectedAccount?.lowercased() == account.lowercased() }?.name ?? "account \(account.prefix(8))"
    }

    /// One line for a profile signed in to the wrong account, else nil.
    func wrongAccountText(_ p: Profile) -> String? {
        guard case .wrongAccount(let who) = accountStatus(p) else { return nil }
        return "\(p.name)'s Claude is signed in as \(accountName(who)), not \(p.name)."
    }

    /// The Quiver profile for a claude.ai account, if any.
    func profile(forAccount account: String?) -> Profile? {
        guard let account = account?.lowercased() else { return nil }
        return profiles.first { self.account(of: $0) == account }
    }

    func linkedChrome(_ p: Profile) -> ChromeProfile? {
        chromeProfiles.first { $0.dir == p.chromeProfileDir }
    }

    /// How a profile's linked Chrome profile lines up with Claude in Chrome.
    enum ChromeMatch: Equatable {
        case none                       // no link
        case noExtension                // linked profile has no Claude extension
        case signedOut                  // extension there isn't signed in
        case matches                    // signed in to this profile's account
        case otherAccount(String)       // signed in to another account (its profile name, if known)
        case unknownAccount             // this profile hasn't signed in to Claude yet
    }

    func chromeMatch(_ p: Profile) -> ChromeMatch {
        guard let cp = linkedChrome(p) else { return .none }
        guard cp.hasClaudeExtension else { return .noExtension }
        guard let ext = cp.claudeAccount else { return .signedOut }
        guard let mine = account(of: p) else { return .unknownAccount }
        if ext == mine { return .matches }
        return .otherAccount(profile(forAccount: ext)?.name ?? "another account")
    }

    /// A Chrome profile's name for pickers, with whose Claude in Chrome it holds.
    func chromePickerLabel(_ cp: ChromeProfile) -> String {
        let name = cp.label(among: chromeProfiles)
        guard cp.hasClaudeExtension else { return name }
        guard let acct = cp.claudeAccount else { return name + "  ·  Claude extension, signed out" }
        return name + "  ·  Claude: " + (profile(forAccount: acct)?.name ?? "another account")
    }

    func weekly(_ p: Profile) -> Double? { display(p).weekly }

    /// "93%", or "57% · 1 day ago" for an old saved reading.
    func weeklyText(_ p: Profile, withAge: Bool = false) -> String {
        let d = display(p)
        guard let w = d.weekly else { return "–" }
        let pct = "\(Int(w.rounded()))%"
        guard withAge, d.source == .saved, d.isStale, let t = d.readingTime else { return pct }
        return pct + " · " + t.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    var totalSessionCount: Int { sessions.filter { !$0.info.isArchived }.count }

    // MARK: Profiles

    func saveProfiles() {
        do { try ProfileStore.save(ProfileFile(profiles: profiles, activeProfileID: activeProfileID,
                                          dismissedAccounts: dismissedAccounts.isEmpty ? nil : dismissedAccounts), env) } catch {
            showAlert("Couldn't save your profiles", error.localizedDescription)
        }
    }

    func setChromeLink(_ p: Profile, dir: String?) {
        update(p.id) {
            $0.chromeProfileDir = dir
            $0.chromeLinkSettled = true
        }
    }

    func update(_ id: UUID, _ change: (inout Profile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        change(&profiles[i])
        saveProfiles()
    }

    @discardableResult
    func addProfile(name: String, colorHex: String, chromeDir: String?) -> Profile {
        let dir = ProfileStore.newDataDir(for: name, env: env)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var p = Profile(name: name, colorHex: colorHex, isMain: false, dataDirPath: dir.path, chromeProfileDir: chromeDir)
        p.chromeLinkSettled = chromeDir != nil ? true : nil
        profiles.append(p)
        saveProfiles()
        refresh()
        return p
    }

    func deleteProfile(_ p: Profile, trashFolder: Bool) {
        guard !p.isMain else { return }
        if isOpen(p) {
            showAlert("Quit \(p.name)'s Claude first", "Quiver can't delete a profile while its Claude is open.")
            return
        }
        if trashFolder {
            // Profiles/<slug>/Desktop -> move Profiles/<slug>, and only if it's ours.
            let folder = p.dataDir.deletingLastPathComponent().standardizedFileURL
            if folder.deletingLastPathComponent().path == env.profilesRoot.standardizedFileURL.path {
                try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            }
        }
        // Remember the account so setup doesn't offer it again (unless another profile still has it).
        if let acct = account(of: p), !dismissedAccounts.contains(acct),
           !profiles.contains(where: { $0.id != p.id && account(of: $0) == acct }) {
            dismissedAccounts.append(acct)
        }
        profiles.removeAll { $0.id == p.id }
        if activeProfileID == p.id { activeProfileID = nil }
        syncState.present.removeValue(forKey: p.id.uuidString)
        syncState.copies.removeValue(forKey: p.id.uuidString)
        try? syncState.save(env)
        saveProfiles()
        selection = profiles.first.map { .profile($0.id) }
    }

    /// First run: the signed-in account becomes the main profile; each other account Claude has
    /// used on this Mac can get its own profile.
    func onboard(mainName: String, others: [(name: String, account: String)]) {
        var list: [Profile] = [Profile(name: mainName, colorHex: ProfileStore.palette[0], isMain: true,
                                       dataDirPath: env.mainClaudeDataDir.path)]
        for (i, o) in others.enumerated() {
            let dir = ProfileStore.newDataDir(for: o.name, env: env)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var p = Profile(name: o.name, colorHex: ProfileStore.palette[(i + 1) % ProfileStore.palette.count],
                            isMain: false, dataDirPath: dir.path)
            p.expectedAccount = o.account.lowercased()
            list.append(p)
        }
        profiles = list
        activeProfileID = list.first?.id
        needsOnboarding = false
        selection = list.first.map { .profile($0.id) }
        saveProfiles()
        refresh()
        loadSessions()
    }

    /// Accounts with sessions in the main Claude folder, signed-in one first. Dismissed accounts
    /// are left out, except the one Claude is signed in to now.
    func discoveredAccounts() -> [(account: String, sessions: Int, isSignedIn: Bool)] {
        let main = DesktopDataDir(url: env.mainClaudeDataDir)
        let signed = main.configFacts().accountUUID
        let fm = FileManager.default
        let folders = main.accountFolders()
        let keep = Set(ProfileFile.offerable(Array(folders.keys), dismissed: dismissedAccounts, existing: []))
        return folders.filter { keep.contains($0.key) || $0.key == signed }.map { acct, orgs in
            let n = orgs.reduce(0) { sum, org in
                sum + fm.children(of: main.sessionsRoot.appending(path: acct).appending(path: org)).filter { $0.pathExtension == "json" }.count
            }
            return (acct, n, acct == signed)
        }.sorted { ($0.isSignedIn ? 1 : 0, $0.sessions) > ($1.isSignedIn ? 1 : 0, $1.sessions) }
    }

    // MARK: Sessions

    func syncProfiles(assumeAllClosed: Bool = false) -> [SyncProfile] {
        profiles.map { p in
            // A profile signed in to the wrong account gets no sessions until that's fixed.
            SyncProfile(id: p.id, name: p.name, dataDir: p.desktop, isOpen: assumeAllClosed ? false : isOpen(p),
                        targetFolder: accountStatus(p) == .ok ? p.desktop.currentSessionFolder() : nil)
        }
    }

    func loadSessions() {
        guard !sessionsLoading, !profiles.isEmpty else { return }
        sessionsLoading = true
        sessionsProgress = 0
        let list = profiles
        let scanner = self.scanner
        let env = self.env
        let copies = syncState.copySets()
        Task.detached(priority: .utility) {
            var by: [UUID: [SessionInfo]] = [:]
            var owner: [String: UUID] = [:]
            for (i, p) in list.enumerated() {
                by[p.id] = scanner.scan(p.desktop) { done, total in
                    let frac = (Double(i) + Double(done) / Double(max(total, 1))) / Double(list.count)
                    Task { @MainActor in AppModel.shared.sessionsProgress = frac }
                }
                if let acct = p.desktop.configFacts().accountUUID { owner[acct] = p.id }
            }
            scanner.saveCache()
            let merged = SessionMerge.merge(by, copies: copies, accountOwner: owner)
            let index = TranscriptIndex(env: env)
            await MainActor.run {
                let m = AppModel.shared
                m.sessionsByProfile = by
                m.sessions = merged
                m.transcripts = index
                m.sessionsLoading = false
                if m.autoArchiveRequested || m.autoArchiveDue { Task { await m.runAutoArchive() } }
            }
        }
    }

    func setArchived(_ ids: Set<String>, archived: Bool) {
        let sync = SessionSync(env: env, scanner: scanner)
        var state = syncState
        let errors = sync.setArchived(ids, archived: archived, profiles: syncProfiles(), state: &state)
        syncState = state
        try? syncState.save(env)
        if !errors.isEmpty { showAlert("Some sessions didn't change", errors.prefix(5).joined(separator: "\n")) }
        loadSessions()
    }

    // MARK: Auto-archive

    var autoArchiveRequested = false
    private var autoArchiveRunning = false

    var autoArchiveDue: Bool {
        guard Prefs.autoArchive else { return false }
        let last = UserDefaults.standard.object(forKey: Prefs.autoArchiveLastRunKey) as? Date ?? .distantPast
        return Date().timeIntervalSince(last) > 86_400
    }

    /// What auto-archive would archive now, and why others are left alone.
    func autoArchiveCandidates() async -> [MergedSession] {
        let list = sessions
        let profilesNow = profiles
        let openIDs = Set(profiles.filter(isOpen).map(\.id))
        let before = Set((syncState.autoArchived ?? [:]).keys)
        let days = Prefs.autoArchiveDays
        let shownFolders = syncProfiles().compactMap(\.targetFolder)
        return await Task.detached(priority: .utility) {
            // Only sessions a sidebar lists (not old entries from accounts no profile uses).
            let fm = FileManager.default
            let listed = Set(shownFolders.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
                .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
                .map { $0.deletingPathExtension().lastPathComponent })
            var skip = AutoArchive.Skip(archivedBefore: before)
            skip.busy = AutoArchive.sessionsWithProcesses(ProcessTable.snapshot(withEnvironment: true))
            for p in profilesNow {
                let kv = LevelDB.read(folder: p.dataDir.appending(path: "Local Storage/leveldb", directoryHint: .isDirectory))
                skip.pinned.formUnion(AutoArchive.pinnedSessions(layout: kv))
                if openIDs.contains(p.id) { skip.busy.formUnion(AutoArchive.shownSessions(layout: kv)) }
            }
            return AutoArchive.candidates(list.filter { listed.contains($0.id) }, days: days, skip: skip)
        }.value
    }

    /// Archives idle sessions everywhere. The first time, shows how many and asks.
    func runAutoArchive() async {
        autoArchiveRequested = false
        guard Prefs.autoArchive, !autoArchiveRunning, !sessions.isEmpty else { return }
        autoArchiveRunning = true
        defer { autoArchiveRunning = false }
        let found = await autoArchiveCandidates()
        UserDefaults.standard.set(Date(), forKey: Prefs.autoArchiveLastRunKey)
        guard !found.isEmpty else { return }
        if !UserDefaults.standard.bool(forKey: Prefs.autoArchiveConfirmedKey) {
            let days = Prefs.autoArchiveDays
            let examples = found.suffix(5).reversed().map { m -> String in
                let idle = max(days, Int(Date().timeIntervalSince(m.info.lastActivity) / 86_400))
                return "• \(m.info.title) (\(m.info.project), \(idle) days)"
            }.joined(separator: "\n")
            let text = "\(found.count) Code-tab session\(found.count == 1 ? " has" : "s have") had no activity for \(days) days or more. Quiver will archive them in every profile, and then do this on its own at each switch and once a day.\n\nFor example:\n\(examples)\n\nStarred, pinned, scheduled and running sessions are left alone. Nothing is deleted: you can unarchive any of them in Claude, and Quiver won't archive it again. You can change the number of days in Settings."
            switch threeWay("Archive \(found.count) idle session\(found.count == 1 ? "" : "s")?", text,
                            first: "Archive \(found.count)", second: "Not Now", third: "Turn Off") {
            case 0: UserDefaults.standard.set(true, forKey: Prefs.autoArchiveConfirmedKey)
            case 2: UserDefaults.standard.set(false, forKey: Prefs.autoArchiveKey); return
            default: return
            }
        }
        let ids = Set(found.map(\.id))
        setArchived(ids, archived: true)
        var marks = syncState.autoArchived ?? [:]
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for id in ids { marks[id] = now }
        syncState.autoArchived = marks
        try? syncState.save(env)
    }

    /// Sessions in open profiles that look like they're replying right now.
    func replyingSessions() -> [SessionInfo] {
        let open = profiles.filter(isOpen)
        guard !open.isEmpty else { return [] }
        let index = TranscriptIndex(env: env)
        var out: [SessionInfo] = []
        for p in open {
            guard let folder = p.desktop.currentSessionFolder()?.standardizedFileURL.path else { continue }
            let mine = scanner.scan(p.desktop).filter { $0.fileURL.deletingLastPathComponent().standardizedFileURL.path == folder }
            out += SessionMerge.replying(mine, transcripts: index)
        }
        return out
    }

    /// A Claude quit outside a switch (for example, two were open and one was closed by hand).
    /// Its folder is closed now, so it gets the archive and Trash changes it missed while open.
    func claudeQuitOnItsOwn() {
        guard !isSwitching, !isMirroring, profiles.count > 1 else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard !isSwitching, !isMirroring else { return }
            await applyPending()
            loadSessions()
        }
    }

    /// Hands archive and Trash changes made in Quiver to profiles that were open at the time.
    /// Sessions themselves move only with Sync (Sam, 2026-12-09: automatic two-way sync is off).
    func applyPending() async {
        let profiles = syncProfiles()
        let state = syncState
        let env = self.env, scanner = self.scanner
        let (errors, newState) = await Task.detached(priority: .userInitiated) { () -> ([String], SyncState) in
            var st = state
            let e = SessionSync(env: env, scanner: scanner).applyPending(profiles, state: &st)
            return (e, st)
        }.value
        syncState = newState
        try? syncState.save(env)
        if !errors.isEmpty { NSLog("Quiver pending changes: %@", errors.joined(separator: "; ")) }
    }

    // MARK: Sync (one-way, Sam 2026-12-09)

    /// Sessions a profile's Claude lists now (its own account folder), not archived.
    func sessionCount(_ p: Profile) -> Int? {
        guard let folder = p.desktop.currentSessionFolder()?.standardizedFileURL.path, let list = sessionsByProfile[p.id] else { return nil }
        return list.filter { !$0.isArchived && $0.fileURL.deletingLastPathComponent().standardizedFileURL.path == folder }.count
    }

    /// Opens the Sync sheet. With no `to`, the first other profile.
    func requestSync(from: Profile? = nil, to: Profile? = nil) {
        let f = from ?? profile(activeProfileID) ?? profiles.first
        let t = to ?? profiles.first { $0.id != f?.id }
        syncRequest = SyncRequest(from: f?.id, to: t?.id)
        WindowOpener.openMain()
    }

    private func syncProfile(_ p: Profile, assumeClosed: Bool = false) -> SyncProfile {
        SyncProfile(id: p.id, name: p.name, dataDir: p.desktop, isOpen: assumeClosed ? false : isOpen(p),
                    targetFolder: accountStatus(p) == .ok ? p.desktop.currentSessionFolder() : nil)
    }

    func planSync(from: Profile, to: Profile) async throws -> MirrorPlan {
        let f = syncProfile(from), t = syncProfile(to, assumeClosed: true)
        let env = self.env, scanner = self.scanner
        return try await Task.detached(priority: .userInitiated) {
            try SessionSync(env: env, scanner: scanner).planMirror(from: f, to: t)
        }.value
    }

    struct SyncOutcome { var plan: MirrorPlan; var errors: [String] }

    /// Quits To's Claude if it's open, makes To's list match From's, and opens To's Claude again
    /// if it was open. Throws without writing anything if the backup fails.
    func performSync(from: Profile, to: Profile) async throws -> SyncOutcome {
        isMirroring = true
        defer { isMirroring = false }
        refreshRunning()
        let reopen = instance(for: to)
        if let inst = reopen {
            guard await ClaudeApp.quit(pid: inst.pid) else {
                refreshRunning()
                ClaudeApp.bringForward(pid: inst.pid)
                throw SyncFailure("\(to.name)'s Claude didn't quit. It may be asking you something. Answer it, then try again.")
            }
            refreshRunning()
        }
        defer { if reopen != nil { Task { try? await ClaudeApp.launch(to, env: env) } } }
        let f = syncProfile(from), t = syncProfile(to)
        let state = syncState
        let env = self.env, scanner = self.scanner
        let (outcome, newState) = try await Task.detached(priority: .userInitiated) { () throws -> (SyncOutcome, SyncState) in
            let sync = SessionSync(env: env, scanner: scanner)
            var st = state
            // Plan again now that To is closed, so nothing it wrote at the last moment is missed.
            let plan = try sync.planMirror(from: f, to: t)
            if plan.isEmpty { return (SyncOutcome(plan: plan, errors: []), st) }
            let (undo, errors) = try sync.applyMirror(plan, from: f, to: t, state: &st)
            st.lastMirror = undo
            return (SyncOutcome(plan: plan, errors: errors), st)
        }.value
        syncState = newState
        try? syncState.save(env)
        loadSessions()
        return outcome
    }

    /// Puts To's list back as it was before the last sync, quitting and reopening its Claude if needed.
    func undoLastSync() async throws {
        guard let undo = syncState.lastMirror, let to = profiles.first(where: { $0.id.uuidString == undo.toProfile }) else {
            throw SyncFailure("There's no sync to undo.")
        }
        isMirroring = true
        defer { isMirroring = false }
        refreshRunning()
        let reopen = instance(for: to)
        if let inst = reopen {
            guard await ClaudeApp.quit(pid: inst.pid) else {
                throw SyncFailure("\(to.name)'s Claude didn't quit. Answer what it's asking, then try again.")
            }
            refreshRunning()
        }
        defer { if reopen != nil { Task { try? await ClaudeApp.launch(to, env: env) } } }
        let state = syncState
        let env = self.env, scanner = self.scanner
        let newState = try await Task.detached(priority: .userInitiated) { () throws -> SyncState in
            var st = state
            try SessionSync(env: env, scanner: scanner).undoMirror(undo, toIsOpen: false, state: &st)
            st.lastMirror = nil
            return st
        }.value
        syncState = newState
        try? syncState.save(env)
        loadSessions()
    }

    /// Sessions replying right now in this profile's open Claude.
    func replying(in p: Profile) -> [SessionInfo] {
        guard isOpen(p), let folder = p.desktop.currentSessionFolder()?.standardizedFileURL.path else { return [] }
        let mine = scanner.scan(p.desktop).filter { $0.fileURL.deletingLastPathComponent().standardizedFileURL.path == folder }
        return SessionMerge.replying(mine, transcripts: TranscriptIndex(env: env))
    }

    // MARK: Switching

    func detailLine(for target: Profile) -> String {
        var parts: [String] = []
        if Prefs.keepLayout { parts.append("Same tabs") }
        if let cp = linkedChrome(target) {
            switch chromeMatch(target) {
            case .matches: parts.append("Claude in Chrome: “\(cp.label(among: chromeProfiles))”")
            case .otherAccount(let who): parts.append("“\(cp.label(among: chromeProfiles))” is signed in to \(who) in Claude in Chrome")
            case .signedOut: parts.append("Claude in Chrome isn't signed in in “\(cp.label(among: chromeProfiles))”")
            default: parts.append("Bringing “\(cp.label(among: chromeProfiles))” forward")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Opens a profile's Claude: brings it forward if it's open, opens it if nothing else is,
    /// and otherwise switches to it.
    func open(_ p: Profile) {
        if let inst = instance(for: p) { ClaudeApp.bringForward(pid: inst.pid); return }
        Task { await switchTo(p) }
    }

    /// One Claude at a time: quit the open one, sync sessions, open the target, bring its Chrome
    /// profile forward. Every account stays signed in because each has its own data folder.
    func switchTo(_ target: Profile) async {
        guard !isSwitching else { return }
        refreshRunning()
        let openNow = running
        if openNow.count == 1, profile(for: openNow[0])?.id == target.id {
            ClaudeApp.bringForward(pid: openNow[0].pid)
            return
        }
        guard ClaudeApp.isInstalled(env) else {
            showAlert("Claude isn't in Applications", "Quiver opens /Applications/Claude.app. Install Claude there, then try again.")
            return
        }
        let fromNames = openNow.map { profile(for: $0)?.name ?? "another Claude" }

        if Prefs.warnWhenReplying, !openNow.isEmpty {
            let busy = replyingSessions()
            if let first = busy.first {
                let more = busy.count > 1 ? " and \(busy.count - 1) more" : ""
                let ok = confirm("Switch from \(fromNames.joined(separator: ", ")) to \(target.name)?",
                                 "“\(first.title)”\(more) is replying right now. Switching stops that reply.",
                                 ok: "Switch Anyway", cancel: "Wait")
                if !ok { return }
            } else if Prefs.askBeforeSwitching {
                if !confirm("Switch to \(target.name)?", "Quiver quits \(fromNames.joined(separator: ", ")) and opens \(target.name). Everyone stays signed in.", ok: "Switch", cancel: "Cancel") { return }
            }
        } else if Prefs.askBeforeSwitching, !openNow.isEmpty {
            if !confirm("Switch to \(target.name)?", "Quiver quits \(fromNames.joined(separator: ", ")) and opens \(target.name). Everyone stays signed in.", ok: "Switch", cancel: "Cancel") { return }
        }

        isSwitching = true
        defer { isSwitching = false }
        hud = .switching(name: target.name, detail: detailLine(for: target))

        for inst in openNow {
            let ok = await ClaudeApp.quit(pid: inst.pid)
            if !ok {
                hud = nil
                refreshRunning()
                ClaudeApp.bringForward(pid: inst.pid)
                showAlert("\(profile(for: inst)?.name ?? "Claude") didn't quit",
                          "Claude may be asking you something. Answer it, then switch again.")
                return
            }
        }
        refreshRunning()

        await applyPending()

        if Prefs.keepLayout {
            await carryLayout(to: target, leaving: openNow)
        }

        if let dir = target.chromeProfileDir {
            let env = self.env
            await Task.detached { _ = Chrome.bringForward(profileDir: dir, env: env) }.value
        }
        do {
            try await ClaudeApp.launch(target, env: env)
        } catch {
            hud = nil
            showAlert("Couldn't open Claude for \(target.name)", error.localizedDescription)
            return
        }
        // Check the Claude that is really running uses this profile's folder before saying it worked.
        let check = await waitForLaunch(of: target)
        guard case .ok = check else {
            hud = nil
            refresh()
            switch check {
            case .wrongFolder(let dir):
                showAlert("Claude didn't open as \(target.name)",
                          "The Claude that's running uses \(abbreviatedPath(dir.path)), not \(target.name)'s folder (\(abbreviatedPath(target.dataDirPath))). Quiver didn't switch. Quit Claude, then try again.")
            default:
                showAlert("Claude didn't open for \(target.name)", "Quiver started Claude, but no Claude is running with \(target.name)'s folder. Try again.")
            }
            return
        }
        activeProfileID = target.id
        saveProfiles()
        refresh()
        autoArchiveRequested = true
        hud = .done(name: target.name)
        try? await Task.sleep(for: .seconds(1.3))
        if case .done = hud { hud = nil }
        if let wrong = wrongAccountText(target) {
            showAlert("\(target.name) is signed in to the wrong account",
                      wrong + " In the Claude window, open the account menu, choose Log out, then sign in as \(target.name).")
        } else if accountStatus(target) == .notSignedIn {
            showAlert("Sign in as \(target.name)", "This is \(target.name)'s own Claude. Sign in there once as \(target.name). After that it stays signed in.")
        }
        loadSessions()
    }

    /// Copies the open session, panes, tabs, pins and window size from the Claude being left into
    /// the one being opened. Both are closed at this point. Skipped for a profile signed in to the
    /// wrong account, like session sync.
    private func carryLayout(to target: Profile, leaving openNow: [ClaudeInstance]) async {
        if case .wrongAccount = accountStatus(target) { return }
        // The Claude being left; with several open, the one used last (newest Local Storage write).
        let openProfiles = openNow.compactMap { profile(for: $0) }
        let source = openProfiles.count == 1 ? openProfiles[0]
            : openProfiles.isEmpty ? profile(activeProfileID)
            : openProfiles.filter { $0.id != target.id }.max { (ClaudeLayout.lastUsed($0.dataDir) ?? .distantPast) < (ClaudeLayout.lastUsed($1.dataDir) ?? .distantPast) }
        guard let source, source.id != target.id else { return }
        let fromDir = source.desktop, toDir = target.desktop
        let fromAcct = fromDir.configFacts().accountUUID
        let toAcct = account(of: target)
        let from = ClaudeLayout.Who(account: fromAcct, org: fromAcct.flatMap { fromDir.currentOrg(account: $0) })
        let to = ClaudeLayout.Who(account: toAcct, org: toAcct.flatMap { toDir.currentOrg(account: $0) })
        let backup = env.backupsDir.appending(path: "Layout", directoryHint: .isDirectory)
            .appending(path: "\(ProfileStore.slug(target.name))-leveldb", directoryHint: .isDirectory)
        let result = await Task.detached(priority: .userInitiated) {
            ClaudeLayout.carry(from: fromDir.url, who: from, to: toDir.url, who: to, backupTo: backup)
        }.value
        if let e = result.error { NSLog("Quiver layout: %@", e) }
    }

    /// Waits up to 15 seconds for a Claude running with the profile's folder.
    private func waitForLaunch(of target: Profile) async -> ClaudeApp.LaunchCheck {
        var check = ClaudeApp.LaunchCheck.notRunning
        for _ in 0..<60 {
            refreshRunning()
            check = ClaudeApp.checkLaunch(of: target, running: running)
            if case .ok = check { return check }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return check
    }

    // MARK: Clean Up

    func scanStorage() {
        guard !storageScanning else { return }
        storageScanning = true
        cleanupResult = nil
        let env = self.env
        let list = profiles
        let openIDs = Set(profiles.filter(isOpen).map(\.id))
        let merged = sessions
        let index = transcripts
        let days = Prefs.oldSessionDays
        let logDays = Prefs.logDays
        let sessionsByID = Dictionary(merged.map { ($0.id, $0.info) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .utility) {
            let procs = ProcessTable.snapshot(withEnvironment: false)
            var items: [StorageItem] = [StorageScanner.oldSessions(merged, days: days, transcripts: index),
                                        StorageScanner.logs(env: env, days: logDays)]
            for p in list { items.append(StorageScanner.caches(profile: p, isOpen: openIDs.contains(p.id))) }
            items.append(StorageScanner.codeVersions(env: env, profiles: list, processes: procs))
            let wts = WorktreeScanner.list(dataDirs: list.map { ($0.id, $0.desktop) }, sessions: sessionsByID)
            await MainActor.run {
                AppModel.shared.storageItems = items
                AppModel.shared.worktrees = wts
                AppModel.shared.storageScanning = false
                AppModel.shared.checkWorktrees()
            }
        }
    }

    func checkWorktrees() {
        guard !worktreesChecking else { return }
        worktreesChecking = true
        let wts = worktrees
        Task.detached(priority: .utility) {
            let procs = ProcessTable.snapshot(withEnvironment: false)
            await withTaskGroup(of: WorktreeInfo.self) { group in
                var it = wts.makeIterator()
                for _ in 0..<4 { if let w = it.next() { group.addTask { WorktreeScanner.check(w, processes: procs) } } }
                for await done in group {
                    await MainActor.run {
                        if let i = AppModel.shared.worktrees.firstIndex(where: { $0.path == done.path }) { AppModel.shared.worktrees[i] = done }
                    }
                    if let w = it.next() { group.addTask { WorktreeScanner.check(w, processes: procs) } }
                }
            }
            await MainActor.run { AppModel.shared.worktreesChecking = false }
        }
    }

    /// Moves the reviewed items to the Trash.
    func performCleanup(worktrees wts: [WorktreeInfo], items: [StorageItem]) async {
        hud = .working("Moving to the Trash…")
        var errors: [String] = []
        var freed: Int64 = 0
        for w in wts where w.isSafe {
            do { try WorktreeScanner.trash(w); freed += w.bytes } catch { errors.append("\(w.name): \(error.localizedDescription)") }
        }
        for item in items where item.blockedReason == nil {
            if item.kind == .oldSessions {
                let sync = SessionSync(env: env, scanner: scanner)
                let state = syncState
                let profiles = syncProfiles()
                let index = transcripts
                let sessions = item.sessions
                let (res, newState) = await Task.detached { () -> ((moved: Int, errors: [String]), SyncState) in
                    var st = state
                    let r = sync.trashSessions(sessions, profiles: profiles, transcripts: index, state: &st)
                    return (r, st)
                }.value
                syncState = newState
                try? syncState.save(env)
                errors += res.errors
                freed += item.bytes
            } else {
                for u in item.urls {
                    do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) } catch { errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
                }
                freed += item.bytes
            }
        }
        hud = nil
        cleanupResult = "Moved \(freed.byteString) to the Trash." + (errors.isEmpty ? "" : " \(errors.count) item\(errors.count == 1 ? "" : "s") couldn't be moved.")
        if !errors.isEmpty { showAlert("Some items stayed", errors.prefix(8).joined(separator: "\n")) }
        loadSessions()
        scanStorage()
    }

    func scanLeftovers() {
        guard !leftoversScanning else { return }
        leftoversScanning = true
        Task.detached(priority: .utility) {
            let groups = LeftoverScanner.scan(processes: ProcessTable.snapshot())
            await MainActor.run {
                AppModel.shared.leftovers = groups
                AppModel.shared.leftoversScanning = false
            }
        }
    }

    func end(_ pids: [Int32]) {
        for pid in pids { LeftoverScanner.end(pid) }
        Task {
            try? await Task.sleep(for: .seconds(1))
            scanLeftovers()
        }
    }

    func sessionTitle(_ id: String?) -> String? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }?.info.title
    }

    // MARK: Alerts

    func showAlert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    func confirm(_ title: String, _ text: String, ok: String, cancel: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: cancel)
        NSApp.activate()
        return a.runModal() == .alertFirstButtonReturn
    }

    func threeWay(_ title: String, _ text: String, first: String, second: String, third: String) -> Int {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: first)
        a.addButton(withTitle: second)
        a.addButton(withTitle: third)
        NSApp.activate()
        switch a.runModal() {
        case .alertFirstButtonReturn: return 0
        case .alertSecondButtonReturn: return 1
        default: return 2
        }
    }
}
