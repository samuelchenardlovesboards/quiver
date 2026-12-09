import Foundation

/// One reading from Claude Desktop's own usage log (`plan-usage-history.json`).
/// `sd` is the weekly limit in percent, `xu` is extra usage. Any other key is another limit
/// window, shown as-is so a new window appears without a code change.
public struct UsageSample: Sendable, Hashable {
    public var time: Date
    public var org: String
    public var values: [String: Double]
    /// When the weekly limit resets, if the reading says (Quiver's own live readings do).
    public var weeklyResetsAt: Date? = nil

    public var weekly: Double? { values["sd"] }
    public var extra: Double? { values["xu"] }
    public var otherWindows: [(String, Double)] {
        values.filter { $0.key != "sd" && $0.key != "xu" && $0.key != "fh" }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

public enum UsageReader {
    public static func samples(in dir: DesktopDataDir) -> [UsageSample] {
        guard let obj = readJSONObject(dir.usageURL), let raw = obj["samples"] as? [[String: Any]] else { return [] }
        return parse(raw)
    }

    public static func parse(_ raw: [[String: Any]]) -> [UsageSample] {
        raw.compactMap { s -> UsageSample? in
            guard let t = int64(s["t"]), let org = s["org"] as? String else { return nil }
            var values: [String: Double] = [:]
            for (k, v) in (s["u"] as? [String: Any]) ?? [:] {
                if let n = v as? NSNumber { values[k] = n.doubleValue }
            }
            return UsageSample(time: Date(milliseconds: t), org: org, values: values,
                               weeklyResetsAt: int64(s["sdReset"]).map { Date(milliseconds: $0) })
        }.sorted { $0.time < $1.time }
    }
}

public struct UsagePoint: Sendable, Hashable, Identifiable {
    public var time: Date
    public var percent: Double
    public var id: Date { time }
}

public struct UsageSummary: Sendable {
    public var org: String?
    public var latest: UsageSample?
    /// Readings for this org, oldest first.
    public var samples: [UsageSample]
    /// When the weekly limit last dropped back (a reset), as a window: between these two readings.
    public var lastResetWindow: ClosedRange<Date>?

    public var weekly: Double? { latest?.weekly }
    public var extra: Double? { latest?.extra }
    public var recordedAt: Date? { latest?.time }

    /// The weekly reset the newest reading reported, while it's still ahead.
    public func latestWeeklyReset(now: Date = Date()) -> Date? {
        guard let r = latest?.weeklyResetsAt, r > now else { return nil }
        return r
    }

    /// Next reset, estimated one week after the last reset seen. Nil when the last reset isn't
    /// pinned down to within 12 hours.
    public var estimatedNextReset: Date? {
        guard let w = lastResetWindow, w.upperBound.timeIntervalSince(w.lowerBound) <= 12 * 3600 else { return nil }
        var next = w.upperBound.addingTimeInterval(7 * 86400)
        let now = Date()
        while next < now { next = next.addingTimeInterval(7 * 86400) }
        return next
    }

    public func series(days: Int, now: Date = Date()) -> [UsagePoint] {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        return samples.filter { $0.time >= start }.compactMap { s in s.weekly.map { UsagePoint(time: s.time, percent: $0) } }
    }

    /// Separate times the weekly limit reached 100% in the last `days` days.
    public func limitHits(days: Int, now: Date = Date()) -> Int {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        var hits = 0
        var atLimit = false
        for s in samples where s.time >= start {
            guard let w = s.weekly else { continue }
            if w >= 100 && !atLimit { hits += 1 }
            atLimit = w >= 100
        }
        return hits
    }

    /// The highest weekly % reached in each week, newest last.
    public var weeklyPeaks: [Double] {
        var peaks: [Double] = []
        var current: Double = 0
        var last: Double?
        for s in samples {
            guard let w = s.weekly else { continue }
            if let l = last, w + 10 < l { peaks.append(current); current = 0 }
            current = max(current, w)
            last = w
        }
        if last != nil { peaks.append(current) }
        return peaks
    }

    /// A plain-language read on whether the plan fits.
    public var planFit: String {
        let peaks = weeklyPeaks.suffix(4)
        guard !peaks.isEmpty else { return "Not enough readings yet." }
        let hits = limitHits(days: 30)
        if hits > 0 { return "You reached the weekly limit \(hits == 1 ? "once" : "\(hits) times") in 30 days. Another account or a bigger plan would give you room." }
        let avg = peaks.reduce(0, +) / Double(peaks.count)
        if avg < 40 { return "You use under half of your weekly limit. This plan has plenty of room." }
        if avg < 80 { return "You use about \(Int(avg.rounded()))% of your weekly limit at the peak. This plan fits." }
        return "You come close to the weekly limit most weeks."
    }

    public static func make(samples all: [UsageSample], preferredOrg: String? = nil) -> UsageSummary {
        let org = preferredOrg.flatMap { o in all.contains { $0.org == o } ? o : nil } ?? all.last?.org
        let mine = all.filter { $0.org == org }
        var window: ClosedRange<Date>?
        var prev: UsageSample?
        for s in mine {
            if let p = prev, let pw = p.weekly, let w = s.weekly, w + 10 < pw { window = p.time...s.time }
            prev = s
        }
        return UsageSummary(org: org, latest: mine.last, samples: mine, lastResetWindow: window)
    }
}

public enum UsageOrgs {
    /// The org an account uses, from Claude's session folders in every profile: the org folder with
    /// the most sessions for that account (ties: the newest). Sessions copied over by sync stay in
    /// their own account's folder, so the busiest one is the account's real org.
    public static func org(forAccount account: String, in dirs: [DesktopDataDir]) -> String? {
        let fm = FileManager.default
        var counts: [String: (Int, Date)] = [:]
        for dir in dirs {
            let acctURL = dir.sessionsRoot.appending(path: account.lowercased(), directoryHint: .isDirectory)
            for org in fm.children(of: acctURL) where fm.isDirectory(org) {
                let files = fm.children(of: org)
                let newest = files.compactMap { fm.modificationDate($0) }.max() ?? .distantPast
                let old = counts[org.lastPathComponent] ?? (0, .distantPast)
                counts[org.lastPathComponent] = (max(old.0, files.count), max(old.1, newest))
            }
        }
        return counts.max { a, b in a.value.0 != b.value.0 ? a.value.0 < b.value.0 : a.value.1 < b.value.1 }?.key
    }

    /// Every reading in every profile's Claude file plus Quiver's own, once each, oldest first.
    public static func pooled(_ lists: [[UsageSample]]) -> [UsageSample] {
        var seen = Set<String>()
        var out: [UsageSample] = []
        for s in lists.joined() where seen.insert("\(s.org)|\(s.time.milliseconds)").inserted { out.append(s) }
        return out.sorted { $0.time < $1.time }
    }
}
