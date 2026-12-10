import AppKit
import SwiftUI
import QuiverKit

@main
struct QuiverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @AppStorage(Prefs.menuBarShowsPercentKey) private var menuBarShowsPercent = true

    init() { Prefs.register() }

    var body: some Scene {
        Window("Quiver", id: "main") {
            MainWindow()
                .environment(model)
                .frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 980, height: 680)
        .defaultLaunchBehavior(.suppressed)   // menu bar app: the window opens from the menu
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel(showPercent: menuBarShowsPercent).environment(model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView().environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
        FloatingBarController.shared.start()
        HUDController.shared.start()
        UpdateChecker.shared.checkOnLaunchIfWanted()
        // Quiver lives in the menu bar (LSUIElement). The window opens by itself only for
        // first-run setup; otherwise it waits for the menu.
        if AppModel.shared.needsOnboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { WindowOpener.openMain() }
        }
        // Test mode only (fake home, stand-in Claude): `-QuiverTestSwitchTo <profile name>` runs one
        // switch after launch, so switching can be checked without clicking.
        let model = AppModel.shared
        if model.env.isTestMode, let name = UserDefaults.standard.string(forKey: "QuiverTestSwitchTo"),
           let target = model.profiles.first(where: { $0.name == name }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { await model.switchTo(target) } }
        }
        // Test mode only: `-QuiverTestSync "From>To"` opens Sync; `-QuiverTestSyncStep review|run|undo`
        // walks it that far, so the sheet can be checked and captured without clicking.
        if model.env.isTestMode, let pair = UserDefaults.standard.string(forKey: "QuiverTestSync") {
            let names = pair.split(separator: ">").map(String.init)
            let from = model.profiles.first { $0.name == names.first }
            let to = model.profiles.first { $0.name == names.last }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.requestSync(from: from, to: to) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowOpener.openMain() }
        return true
    }
}

/// Opens Quiver's windows from the menu bar and brings them to the front. Quiver has no Dock
/// icon, so each window has to be raised by hand or it can open behind other apps.
enum WindowOpener {
    /// Set by the menu bar label, which exists from launch.
    static var openWindow: OpenWindowAction?
    static var openSettings: OpenSettingsAction?

    static func openMain() {
        NSApp.activate()
        if let w = window("main") {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        } else {
            openWindow?(id: "main")
            raiseSoon("main")
        }
    }

    static func showSettings() {
        NSApp.activate()
        openSettings?()
        raiseSoon("com_apple_SwiftUI_Settings_window")
    }

    private static func window(_ id: String) -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == id }
    }

    /// macOS may not hand focus to a menu bar app straight away, so the window is also put in
    /// front on its own; it then takes focus on the first click.
    /// SwiftUI creates a new window a moment after it's asked to, so raise it a few times.
    private static func raiseSoon(_ id: String) {
        for delay in [0.0, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { raise(id) }
        }
    }

    private static func raise(_ id: String) {
        NSApp.activate()
        guard let w = window(id) else { return }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }
}
