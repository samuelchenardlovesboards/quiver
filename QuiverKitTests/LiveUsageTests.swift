import XCTest
@testable import QuiverKit

final class LiveUsageTests: XCTestCase {
    // Shaped like the real response on 2026-12-09, trimmed. No real sign-in data anywhere here.
    let sample = #"""
    {"five_hour": null,
     "seven_day": {"utilization": 93.0, "utilization_precise": 92.9, "resets_at": "2026-12-13T16:59:59.551335+00:00"},
     "seven_day_opus": null, "some_new_window": null,
     "extra_usage": {"is_enabled": false, "monthly_limit": 4000, "used_credits": 0.0, "utilization": 0.0},
     "limits": [
      {"kind": "weekly_all", "group": "weekly", "percent": 93, "percent_precise": 92.9,
       "resets_at": "2026-12-13T16:59:59.551335+00:00", "scope": null, "is_active": true},
      {"kind": "weekly_scoped", "group": "weekly", "percent": 44, "percent_precise": 43.7,
       "resets_at": "2026-12-13T16:59:59.551555+00:00",
       "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null}, "is_active": false}
     ]}
    """#

    func testParsesWeeklyModelLimitAndExtra() throws {
        let u = try LiveUsage.parse(Data(sample.utf8), fetchedAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(u.weekly?.percent, 92.9)
        XCTAssertEqual(u.weekly?.resetsAt, ISO8601DateFormatter().date(from: "2026-12-13T16:59:59Z"))
        XCTAssertNil(u.fiveHour)
        XCTAssertEqual(u.others.map(\.label), ["Weekly · Fable"])
        XCTAssertEqual(u.others.first?.percent, 43.7)
        XCTAssertEqual(u.extraEnabled, false)
        XCTAssertEqual(u.extraPercent, 0)
    }

    func testParsesFiveHourWindow() throws {
        let json = #"{"five_hour": {"utilization": 12, "resets_at": "2026-12-09T20:00:00+00:00"}, "seven_day": {"utilization": 40, "resets_at": null}}"#
        let u = try LiveUsage.parse(Data(json.utf8))
        XCTAssertEqual(u.fiveHour?.percent, 12)
        XCTAssertEqual(u.fiveHour?.resetsAt, ISO8601DateFormatter().date(from: "2026-12-09T20:00:00Z"))
        XCTAssertEqual(u.weekly?.percent, 40)
        XCTAssertNil(u.weekly?.resetsAt)
    }

    func testWeeklyFromLimitsWhenSevenDayMissing() throws {
        let json = #"{"limits": [{"kind": "weekly_all", "percent": 61, "resets_at": "2026-12-13T17:00:00+00:00"}]}"#
        XCTAssertEqual(try LiveUsage.parse(Data(json.utf8)).weekly?.percent, 61)
    }

    func testRejectsAnswerWithNoLimits() {
        XCTAssertThrowsError(try LiveUsage.parse(Data(#"{"error": "nope"}"#.utf8)))
        XCTAssertThrowsError(try LiveUsage.parse(Data("not json".utf8)))
    }

    // MARK: Stored sign-in

    func testElectronDecryptMatchesKnownVector() throws {
        // Made with Python's cryptography package the way Electron does it.
        let key = ElectronSafeStorage.deriveKey(password: Data("test-password".utf8))
        XCTAssertEqual(key.map { String(format: "%02x", $0) }.joined(), "c0ffe4c25f07f62bfc6ab011d9efa54e")
        let blob = Data(base64Encoded: "djEwvA3EpugYEWJ0ygn0JjtIDl8D1w2wzoTx48hQNW7HscA=")!
        XCTAssertEqual(String(decoding: try ElectronSafeStorage.decrypt(blob, key: key), as: UTF8.self), #"{"hello":"world"}"#)
        XCTAssertThrowsError(try ElectronSafeStorage.decrypt(Data("v11xxxx".utf8), key: key))
        let wrongKey = ElectronSafeStorage.deriveKey(password: Data("other".utf8))
        XCTAssertNotEqual(try? ElectronSafeStorage.decrypt(blob, key: wrongKey), Data(#"{"hello":"world"}"#.utf8))
    }

    let acct = "11111111-2222-3333-4444-555555555555"
    let org = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func cache(_ entries: [(String, String, Int64)]) -> Data {
        var obj: [String: Any] = [:]
        for (i, (account, scopes, expires)) in entries.enumerated() {
            obj["acct:\(account)|client-\(i):\(org):https://api.anthropic.com:\(scopes)"] = ["token": "fake-\(i)", "expiresAt": expires]
        }
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    func testPicksUnexpiredProfileScopedSignInsForTheAccount() {
        let ms = now.milliseconds
        let data = cache([
            (acct, "user:inference", ms + 9_000_000),                       // no profile scope
            (acct, "user:inference user:profile", ms + 1_000_000),          // ok, sooner
            (acct, "user:profile", ms + 5_000_000),                         // ok, later: first
            (acct, "user:profile", ms - 1_000),                             // expired
            ("99999999-0000-0000-0000-000000000000", "user:profile", ms + 9_000_000), // other account
        ])
        let found = StoredSignIns.parse(data, account: acct.uppercased(), fromNewCache: true, now: now)
        XCTAssertEqual(found.map(\.token), ["fake-2", "fake-1"])
        XCTAssertEqual(found.first?.org, org)
        XCTAssertEqual(found.first?.account, acct)
        XCTAssertEqual(StoredSignIns.parse(data, account: nil, fromNewCache: true, now: now).count, 3)
    }

    func testReadsConfigAndTellsExpiredFromSignedOut() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quiver-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = ElectronSafeStorage.deriveKey(password: Data("pw".utf8))
        let desktop = DesktopDataDir(url: dir)
        func write(_ c: Data?) throws {
            var cfg: [String: Any] = ["lastKnownAccountUuid": acct]
            if let c { cfg["oauth:tokenCacheV2"] = try ElectronSafeStorage.encrypt(c, key: key).base64EncodedString() }
            try writeJSONObject(cfg, to: desktop.configURL)
        }
        try write(cache([(acct, "user:profile", now.milliseconds + 1_000_000)]))
        XCTAssertEqual(try StoredSignIns.read(desktop, account: acct, key: key, now: now).map(\.token), ["fake-0"])

        try write(cache([(acct, "user:profile", now.milliseconds - 1_000)]))
        XCTAssertThrowsError(try StoredSignIns.read(desktop, account: acct, key: key, now: now)) {
            XCTAssertEqual($0 as? LiveUsageError, .signInExpired)
        }
        try write(nil)
        XCTAssertThrowsError(try StoredSignIns.read(desktop, account: acct, key: key, now: now)) {
            XCTAssertEqual($0 as? LiveUsageError, .notSignedIn)
        }
    }

    // MARK: History and fallback

    func testHistoryLogRoundTripAndSpacing() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "quiver-hist-\(UUID().uuidString)/usage-history.jsonl")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let log = UsageHistoryLog(url: url)
        let reset = now.addingTimeInterval(86400)
        let a = UsageHistoryLog.Entry(time: now, org: org, account: acct, weekly: 92.9, fiveHour: nil, weeklyResetsAt: reset)
        try log.append(a)
        try log.append(.init(time: now.addingTimeInterval(180), org: org, account: acct, weekly: 93.4, fiveHour: 5, weeklyResetsAt: reset))
        try "garbage line\n".data(using: .utf8).map { d in let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: d); try h.close() }
        let samples = log.samples(now: now)
        XCTAssertEqual(samples.map(\.weekly), [92.9, 93.4])
        XCTAssertEqual(samples.last?.values["fh"], 5)
        XCTAssertEqual(samples.first?.weeklyResetsAt, reset)
        XCTAssertEqual(samples.first?.otherWindows.count, 0)

        XCTAssertTrue(UsageHistoryLog.shouldAppend(a, after: nil))
        var same = a; same.time = now.addingTimeInterval(600)
        XCTAssertFalse(UsageHistoryLog.shouldAppend(same, after: a))
        same.time = now.addingTimeInterval(UsageHistoryLog.keepEvery)
        XCTAssertTrue(UsageHistoryLog.shouldAppend(same, after: a))
        var changed = a; changed.time = now.addingTimeInterval(60); changed.weekly = 93
        XCTAssertTrue(UsageHistoryLog.shouldAppend(changed, after: a))
    }

    func summary(_ readings: [(Date, Double)]) -> UsageSummary {
        UsageSummary.make(samples: readings.map { UsageSample(time: $0.0, org: org, values: ["sd": $0.1]) })
    }

    func testFreshLiveReadingWins() throws {
        let live = try LiveUsage.parse(Data(sample.utf8), fetchedAt: now.addingTimeInterval(-120))
        let d = UsageDisplay.make(live: live, saved: summary([(now.addingTimeInterval(-60), 57)]), now: now)
        XCTAssertEqual(d.source, .live)
        XCTAssertEqual(d.weekly, 92.9)
        XCTAssertFalse(d.isStale)
        XCTAssertEqual(d.others.count, 1)
    }

    func testOldLiveReadingBecomesSavedThenStale() throws {
        let live = try LiveUsage.parse(Data(sample.utf8), fetchedAt: now.addingTimeInterval(-20 * 60))
        var d = UsageDisplay.make(live: live, saved: summary([(now.addingTimeInterval(-86400), 57)]), now: now)
        XCTAssertEqual(d.source, .saved)
        XCTAssertEqual(d.weekly, 92.9)
        XCTAssertFalse(d.isStale)
        d = UsageDisplay.make(live: live, saved: nil, now: now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(d.source, .saved)
        XCTAssertTrue(d.isStale)
    }

    func testFileFallbackIsGreyedWhenOld() {
        // The case Sam hit: newest reading almost a day old.
        let d = UsageDisplay.make(live: nil, saved: summary([(now.addingTimeInterval(-90000), 6), (now.addingTimeInterval(-82800), 57)]), now: now)
        XCTAssertEqual(d.source, .saved)
        XCTAssertEqual(d.weekly, 57)
        XCTAssertTrue(d.isStale)
        XCTAssertEqual(d.readingTime, now.addingTimeInterval(-82800))

        let fresh = UsageDisplay.make(live: nil, saved: summary([(now.addingTimeInterval(-3600), 60)]), now: now)
        XCTAssertFalse(fresh.isStale)
        XCTAssertEqual(UsageDisplay.make(live: nil, saved: nil, now: now).source, .none)
    }

    func testSavedReadingUsesItsOwnResetTime() {
        let reset = now.addingTimeInterval(3 * 86400)
        let s = UsageSummary.make(samples: [UsageSample(time: now.addingTimeInterval(-600), org: org, values: ["sd": 50], weeklyResetsAt: reset)])
        XCTAssertEqual(UsageDisplay.make(live: nil, saved: s, now: now).weeklyResetsAt, reset)
    }

    func testSummaryPrefersTheSignInsOrg() {
        let other = "ffffffff-0000-0000-0000-000000000000"
        let samples = [UsageSample(time: now.addingTimeInterval(-100), org: org, values: ["sd": 57]),
                       UsageSample(time: now, org: other, values: ["sd": 100])]
        XCTAssertEqual(UsageSummary.make(samples: samples).weekly, 100)
        XCTAssertEqual(UsageSummary.make(samples: samples, preferredOrg: org).weekly, 57)
    }
}

final class UsageOrgTests: XCTestCase {
    func testEachAccountGetsItsBusiestOrg() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "quiver-orgs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let main = DesktopDataDir(url: root.appending(path: "Claude"))
        let other = DesktopDataDir(url: root.appending(path: "Other"))
        func sessions(_ dir: DesktopDataDir, _ acct: String, _ org: String, _ n: Int) throws {
            let f = dir.sessionsRoot.appending(path: acct).appending(path: org)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            for i in 0..<n { try Data("{}".utf8).write(to: f.appending(path: "local_\(i).json")) }
        }
        // Like Sam's Mac: each account has one stray session in the other's org.
        try sessions(main, "hello-acct", "org-d3", 40)
        try sessions(main, "hello-acct", "org-6c", 1)
        try sessions(main, "sam-acct", "org-6c", 70)
        try sessions(main, "sam-acct", "org-d3", 1)
        try sessions(other, "sam-acct", "org-d3", 2)
        XCTAssertEqual(UsageOrgs.org(forAccount: "hello-acct", in: [main, other]), "org-d3")
        XCTAssertEqual(UsageOrgs.org(forAccount: "SAM-ACCT", in: [main, other]), "org-6c")
        XCTAssertNil(UsageOrgs.org(forAccount: "nobody", in: [main, other]))
    }

    func testPooledReadingsAreKeptOnce() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let a = UsageSample(time: t, org: "o1", values: ["sd": 10])
        let b = UsageSample(time: t.addingTimeInterval(60), org: "o2", values: ["sd": 20])
        let pooled = UsageOrgs.pooled([[b, a], [a]])
        XCTAssertEqual(pooled.map(\.org), ["o1", "o2"])
    }
}

final class ProfileListTests: XCTestCase {
    func testDismissedAccountsAreNotOfferedAgain() {
        let found = ["AAAA0001-a", "bbbb0002-b", "cccc0003-c", "dddd0004-d"]
        XCTAssertEqual(ProfileFile.offerable(found, dismissed: ["cccc0003-c", "DDDD0004-D"], existing: []),
                       ["AAAA0001-a", "bbbb0002-b"])
        XCTAssertEqual(ProfileFile.offerable(found, dismissed: ["cccc0003-c"], existing: ["aaaa0001-a", "bbbb0002-b", "dddd0004-d"]), [])
    }

    func testDismissedAccountsSurviveSaveAndOldFilesLoad() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "quiver-dismiss-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let env = QuiverEnvironment(home: home)
        try ProfileStore.save(ProfileFile(profiles: [Profile(name: "sam", colorHex: "#000000", isMain: true, dataDirPath: "/x")],
                                          dismissedAccounts: ["cccc0003-c"]), env)
        XCTAssertEqual(ProfileStore.load(env).dismissedAccounts, ["cccc0003-c"])
        // A file from before this field still loads.
        try #"{"version":1,"profiles":[]}"#.data(using: .utf8)!.write(to: env.profilesFile)
        XCTAssertNil(ProfileStore.load(env).dismissedAccounts)
    }
}

final class AccountAndLaunchTests: XCTestCase {
    let hello = "aaaa0001-0000-4000-8000-000000000001"
    let sam = "bbbb0002-0000-4000-8000-000000000002"

    func testWrongAccountIsFlagged() {
        // What happened on Dec 9: sam's profile logged out and signed in as hello.
        XCTAssertEqual(AccountStatus.check(expected: sam, signedIn: hello), .wrongAccount(signedIn: hello))
        XCTAssertEqual(AccountStatus.check(expected: sam, signedIn: sam.uppercased()), .ok)
        XCTAssertEqual(AccountStatus.check(expected: sam, signedIn: nil), .notSignedIn)
        XCTAssertEqual(AccountStatus.check(expected: nil, signedIn: hello), .ok)
    }

    func testFirstSignInIsRememberedUnlessAnotherProfileHasIt() {
        XCTAssertEqual(AccountStatus.accountToPin(expected: nil, signedIn: hello.uppercased(), otherProfiles: [sam]), hello)
        XCTAssertNil(AccountStatus.accountToPin(expected: nil, signedIn: hello, otherProfiles: [hello]))
        XCTAssertNil(AccountStatus.accountToPin(expected: sam, signedIn: hello, otherProfiles: []))
        XCTAssertNil(AccountStatus.accountToPin(expected: nil, signedIn: nil, otherProfiles: []))
    }

    func testLaunchCheckReadsTheRealFolder() {
        let main = URL(fileURLWithPath: "/Users/x/Library/Application Support/Claude", isDirectory: true)
        let acct2 = URL(fileURLWithPath: "/Users/x/Library/Application Support/Quiver/Profiles/account-2/Desktop", isDirectory: true)
        let target = Profile(name: "sam", colorHex: "#000000", isMain: false, dataDirPath: acct2.path)
        XCTAssertEqual(ClaudeApp.checkLaunch(of: target, running: []), .notRunning)
        XCTAssertEqual(ClaudeApp.checkLaunch(of: target, running: [ClaudeInstance(pid: 7, dataDir: main, launchedAt: nil)]),
                       .wrongFolder(main))
        XCTAssertEqual(ClaudeApp.checkLaunch(of: target, running: [ClaudeInstance(pid: 7, dataDir: main, launchedAt: nil),
                                                                   ClaudeInstance(pid: 9, dataDir: acct2.appending(path: "."), launchedAt: nil)]),
                       .ok(pid: 9))
        let env = QuiverEnvironment(home: URL(fileURLWithPath: "/Users/x"))
        XCTAssertEqual(ClaudeApp.dataDir(fromArguments: ["/Applications/Claude.app/Contents/MacOS/Claude"], env: env).path, main.path)
        XCTAssertEqual(ClaudeApp.dataDir(fromArguments: ["Claude", "--user-data-dir=\(acct2.path)"], env: env).path, acct2.path)
    }
}
