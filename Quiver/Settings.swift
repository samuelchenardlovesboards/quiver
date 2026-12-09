import ServiceManagement
import SwiftUI
import QuiverKit

/// Settings keys and defaults, read from anywhere.
enum Prefs {
    static let showFloatingBarKey = "showFloatingBar"
    static let menuBarShowsPercentKey = "menuBarShowsPercent"
    static let askBeforeSwitchingKey = "askBeforeSwitching"
    static let warnWhenReplyingKey = "warnWhenReplying"
    static let keepInSyncKey = "keepSessionsInSync"
    static let keepLayoutKey = "keepLayoutTheSame"
    static let autoArchiveKey = "autoArchiveIdleSessions"
    static let autoArchiveDaysKey = "autoArchiveDays"
    static let autoArchiveConfirmedKey = "autoArchiveConfirmed"
    static let autoArchiveLastRunKey = "autoArchiveLastRun"
    static let oldSessionDaysKey = "oldSessionDays"
    static let logDaysKey = "logDays"
    static let checkUpdatesKey = "checkForUpdates"

    static func register() {
        UserDefaults.standard.register(defaults: [
            showFloatingBarKey: false,
            menuBarShowsPercentKey: true,
            askBeforeSwitchingKey: false,
            warnWhenReplyingKey: true,
            keepInSyncKey: true,
            keepLayoutKey: true,
            autoArchiveKey: true,
            autoArchiveDaysKey: 14,
            autoArchiveConfirmedKey: false,
            oldSessionDaysKey: 30,
            logDaysKey: 30,
            checkUpdatesKey: true,
        ])
    }

    static var askBeforeSwitching: Bool { UserDefaults.standard.bool(forKey: askBeforeSwitchingKey) }
    static var warnWhenReplying: Bool { UserDefaults.standard.bool(forKey: warnWhenReplyingKey) }
    static var keepInSync: Bool { UserDefaults.standard.bool(forKey: keepInSyncKey) }
    static var keepLayout: Bool { UserDefaults.standard.bool(forKey: keepLayoutKey) }
    static var autoArchive: Bool { UserDefaults.standard.bool(forKey: autoArchiveKey) }
    static var autoArchiveDays: Int { max(1, UserDefaults.standard.integer(forKey: autoArchiveDaysKey)) }
    static var oldSessionDays: Int { max(7, UserDefaults.standard.integer(forKey: oldSessionDaysKey)) }
    static var logDays: Int { max(7, UserDefaults.standard.integer(forKey: logDaysKey)) }
}

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.showFloatingBarKey) private var showFloatingBar = false
    @AppStorage(Prefs.menuBarShowsPercentKey) private var menuBarShowsPercent = true
    @AppStorage(Prefs.askBeforeSwitchingKey) private var askBeforeSwitching = false
    @AppStorage(Prefs.warnWhenReplyingKey) private var warnWhenReplying = true
    @AppStorage(Prefs.keepInSyncKey) private var keepInSync = true
    @AppStorage(Prefs.keepLayoutKey) private var keepLayout = true
    @AppStorage(Prefs.autoArchiveKey) private var autoArchive = true
    @AppStorage(Prefs.autoArchiveDaysKey) private var autoArchiveDays = 14
    @AppStorage(Prefs.oldSessionDaysKey) private var oldSessionDays = 30
    @AppStorage(Prefs.logDaysKey) private var logDays = 30
    @AppStorage(Prefs.checkUpdatesKey) private var checkUpdates = true
    @State private var openAtLogin = LoginItem.isOn
    @State private var loginError: String?
    @State private var updates = UpdateChecker.shared

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open Quiver at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        loginError = LoginItem.set(on)
                        openAtLogin = LoginItem.isOn
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show the floating bar", isOn: $showFloatingBar)
                Picker("Menu bar shows", selection: $menuBarShowsPercent) {
                    Text("Active profile's weekly %").tag(true)
                    Text("Icon only").tag(false)
                }
            }
            Section("Switching") {
                Toggle("Ask before switching", isOn: $askBeforeSwitching)
                Toggle("Warn when a session is replying", isOn: $warnWhenReplying)
                Toggle("Keep sessions in sync across profiles", isOn: $keepInSync)
                Text("Every profile lists every Code-tab session. Transcripts are shared already; Quiver copies the list entries when a profile's Claude is closed.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep tabs and layout the same", isOn: $keepLayout)
                Text("When you switch, the Claude you open shows what you had open: the same session, split and side panes, terminal tabs, pins, groups, unsent drafts and window size.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Clean Up") {
                Toggle("Archive idle sessions", isOn: $autoArchive)
                Picker("No activity for", selection: $autoArchiveDays) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                    Text("60 days").tag(60)
                    Text("90 days").tag(90)
                }
                .disabled(!autoArchive)
                Text("Archives Code-tab sessions in every profile at each switch and once a day. Starred, pinned, scheduled and running sessions are left alone. Archived sessions can be unarchived in Claude, and Quiver won't archive them again.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Old sessions", selection: $oldSessionDays) {
                    Text("Older than 30 days").tag(30)
                    Text("Older than 90 days").tag(90)
                    Text("Older than 180 days").tag(180)
                }
                Picker("Logs and file history", selection: $logDays) {
                    Text("Older than 30 days").tag(30)
                    Text("Older than 90 days").tag(90)
                }
            }
            Section("Usage") {
                LabeledContent("Source", value: "Live from Anthropic, every 3 minutes")
                Text("Quiver uses each profile's own Claude sign-in to ask Anthropic for its limits. The sign-in stays in memory for one request and is never saved. The first time, macOS asks to let Quiver use “Claude Safe Storage” from your Keychain: choose Always Allow. When a live check fails, Quiver shows the last saved reading and greys it out after 3 hours.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.keychainBlocked {
                    KeychainNote()
                }
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $checkUpdates)
                HStack {
                    Text(updates.statusText).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await updates.check(userInitiated: true) } }
                        .disabled(updates.checking)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { openAtLogin = LoginItem.isOn }
    }
}
