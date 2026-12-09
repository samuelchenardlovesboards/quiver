import AppKit
import Foundation

/// A running Claude Desktop instance and the data folder it uses.
public struct ClaudeInstance: Sendable, Hashable {
    public var pid: Int32
    public var dataDir: URL
    public var launchedAt: Date?
}

public enum ClaudeApp {
    public static let bundleID = "com.anthropic.claudefordesktop"

    /// Every running Claude Desktop main process. The main profile runs without `--user-data-dir`.
    public static func runningInstances(env: QuiverEnvironment) -> [ClaudeInstance] {
        NSRunningApplication.runningApplications(withBundleIdentifier: env.claudeBundleID).compactMap { app in
            guard !app.isTerminated else { return nil }
            let pid = app.processIdentifier
            let args = ProcessTable.argsAndEnv(pid)?.args ?? []
            return ClaudeInstance(pid: pid, dataDir: dataDir(fromArguments: args, env: env), launchedAt: app.launchDate)
        }
    }

    public static func dataDir(fromArguments args: [String], env: QuiverEnvironment) -> URL {
        for (i, a) in args.enumerated() {
            if a.hasPrefix("--user-data-dir=") {
                return URL(fileURLWithPath: String(a.dropFirst("--user-data-dir=".count)), isDirectory: true).standardizedFileURL
            }
            if a == "--user-data-dir", i + 1 < args.count {
                return URL(fileURLWithPath: args[i + 1], isDirectory: true).standardizedFileURL
            }
        }
        return env.mainClaudeDataDir.standardizedFileURL
    }

    public enum LaunchCheck: Equatable, Sendable {
        case ok(pid: Int32)
        case notRunning
        case wrongFolder(URL)
    }

    /// After a launch: is a Claude running with the profile's own data folder? Read from the
    /// running processes' real arguments, not from what Quiver asked for.
    public static func checkLaunch(of profile: Profile, running: [ClaudeInstance]) -> LaunchCheck {
        let want = profile.dataDir.standardizedFileURL.path
        if let hit = running.first(where: { $0.dataDir.standardizedFileURL.path == want }) { return .ok(pid: hit.pid) }
        if let other = running.max(by: { ($0.launchedAt ?? .distantPast) < ($1.launchedAt ?? .distantPast) }) {
            return .wrongFolder(other.dataDir)
        }
        return .notRunning
    }

    public static func launchArguments(for profile: Profile) -> [String] {
        profile.isMain ? [] : ["--user-data-dir=\(profile.dataDir.path)"]
    }

    /// Opens a new Claude instance for this profile.
    @MainActor
    public static func launch(_ profile: Profile, env: QuiverEnvironment) async throws {
        if !profile.isMain {
            try FileManager.default.createDirectory(at: profile.dataDir, withIntermediateDirectories: true)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = launchArguments(for: profile)
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: env.claudeAppURL, configuration: config)
    }

    /// Asks one Claude instance to quit the normal way, then waits. Returns false if it is still
    /// running after the timeout (for example, Claude is showing a question).
    @MainActor
    public static func quit(pid: Int32, timeout: TimeInterval = 20) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
        app.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.isTerminated || !ProcessTable.isAlive(pid) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return app.isTerminated
    }

    @MainActor
    public static func bringForward(pid: Int32) {
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    public static func isInstalled(_ env: QuiverEnvironment) -> Bool {
        FileManager.default.fileExists(atPath: env.claudeAppURL.path)
    }
}
