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
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
        FloatingBarController.shared.start()
        HUDController.shared.start()
        UpdateChecker.shared.checkOnLaunchIfWanted()
        // Opened at login (shortly after the Mac starts): stay in the menu bar, no window.
        if LoginItem.isOn, ProcessInfo.processInfo.systemUptime < 300 {
            DispatchQueue.main.async {
                NSApp.windows.first { $0.identifier?.rawValue == "main" }?.close()
                NSApp.setActivationPolicy(.accessory)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let id = (note.object as? NSWindow).map { ObjectIdentifier($0) }
            MainActor.assumeIsolated {
                let main = NSApp.windows.first { $0.identifier?.rawValue == "main" }
                guard let main, id == ObjectIdentifier(main) else { return }
                // No main window: live in the menu bar only.
                DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowOpener.openMain() }
        return true
    }
}

/// Opens the main window from places that aren't SwiftUI views (menu bar, floating bar).
enum WindowOpener {
    static var openWindow: OpenWindowAction?

    static func openMain() {
        NSApp.setActivationPolicy(.regular)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "main")
        }
        NSApp.activate()
    }
}
