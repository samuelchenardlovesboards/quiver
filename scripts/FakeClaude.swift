// A stand-in for Claude Desktop, used only to test Quiver's switching without touching the
// real Claude. It shows which data folder it was opened with and quits normally.
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        let args = ProcessInfo.processInfo.arguments
        let dir = args.first { $0.hasPrefix("--user-data-dir=") }.map { String($0.dropFirst(16)) } ?? "(main folder)"
        if dir != "(main folder)" {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? "launched \(Date())\n".write(toFile: dir + "/fake-claude-launched.txt", atomically: true, encoding: .utf8)
        }
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 520, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Fake Claude"
        let label = NSTextField(labelWithString: "Fake Claude\nData folder: \(dir)")
        label.frame = NSRect(x: 20, y: 30, width: 480, height: 60)
        window.contentView?.addSubview(label)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let d = Delegate()
app.delegate = d
app.setActivationPolicy(.regular)
app.run()
