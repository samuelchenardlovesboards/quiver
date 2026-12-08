import AppKit
import Foundation

/// Checks a small JSON feed we host for a newer Quiver. No tracking: one GET, no identifiers.
/// Feed format: {"version": "1.1", "build": 2, "url": "https://…/Quiver.zip", "notes": "…"}.
/// The feed address comes from the `updateFeedURL` default; it's empty until we pick a host.
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()

    struct Feed: Decodable {
        var version: String
        var build: Int
        var url: URL
        var notes: String?
    }

    var checking = false
    var statusText = "Quiver \(UpdateChecker.currentVersion) (\(UpdateChecker.currentBuild))"
    var available: Feed?

    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }
    static var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1") ?? 1 }

    var feedURL: URL? {
        guard let s = UserDefaults.standard.string(forKey: "updateFeedURL"), !s.isEmpty else { return nil }
        return URL(string: s)
    }

    func checkOnLaunchIfWanted() {
        guard UserDefaults.standard.bool(forKey: Prefs.checkUpdatesKey), feedURL != nil else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        let base = "Quiver \(Self.currentVersion) (\(Self.currentBuild))"
        guard let url = feedURL else {
            statusText = "\(base) · no update feed set up yet"
            return
        }
        checking = true
        defer { checking = false }
        do {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("Quiver", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: req)
            let feed = try JSONDecoder().decode(Feed.self, from: data)
            if feed.build > Self.currentBuild {
                available = feed
                statusText = "\(base) · version \(feed.version) is available"
                offer(feed)
            } else {
                available = nil
                statusText = "\(base) · up to date"
            }
        } catch {
            statusText = "\(base) · couldn't check (\(error.localizedDescription))"
        }
    }

    private func offer(_ feed: Feed) {
        let a = NSAlert()
        a.messageText = "Quiver \(feed.version) is available"
        a.informativeText = feed.notes ?? "A newer version of Quiver is ready."
        a.addButton(withTitle: "Download")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(feed.url) }
    }
}
