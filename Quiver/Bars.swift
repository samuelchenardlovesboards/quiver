import AppKit
import SwiftUI
import QuiverKit

// MARK: Menu bar

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let showPercent: Bool

    var body: some View {
        Group {
            if showPercent, let p = model.activeProfile, !model.display(p).isStale, let w = model.weekly(p) {
                Text("\(Int(w.rounded()))%")
            } else {
                Image(systemName: "person.2.circle")
            }
        }
        .onAppear {
            // The label exists from launch, so the menu can open windows before any is shown.
            WindowOpener.openWindow = openWindow
            WindowOpener.openSettings = openSettings
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.activeProfile
        ForEach(model.profiles) { p in
            Button {
                if model.isOpen(p) { model.open(p) } else { Task { await model.switchTo(p) } }
            } label: {
                Text("\(p.id == active?.id ? "✓ " : "    ")\(p.name)   \(model.wrongAccountText(p) != nil ? "⚠︎ wrong account" : model.weeklyText(p, withAge: true))")
            }
            .disabled(model.isSwitching)
        }
        Divider()
        Button("Open Quiver…") { WindowOpener.openMain() }
        Button("Clean Up…") {
            model.selection = .cleanup
            WindowOpener.openMain()
        }
        Button("Settings…") { WindowOpener.showSettings() }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Quiver") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

// MARK: Floating bar

/// A small always-on-top bar with one button per profile. A click switches.
final class FloatingBarController {
    static let shared = FloatingBarController()
    private var panel: NSPanel?
    private var observer: NSObjectProtocol?

    func start() {
        apply()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FloatingBarController.shared.apply() }
        }
    }

    private var applying = false

    func apply() {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        let want = UserDefaults.standard.bool(forKey: Prefs.showFloatingBarKey)
        if want && panel == nil { show() }
        if !want, let p = panel { p.orderOut(nil); panel = nil }
    }

    private func show() {
        let host = NSHostingView(rootView: FloatingBar().environment(AppModel.shared))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40),
                            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = host
        panel.setFrameAutosaveName("QuiverFloatingBar")
        if !panel.setFrameUsingName("QuiverFloatingBar"), let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 150, y: f.maxY - 60))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

struct FloatingBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.activeProfile
        HStack(spacing: 4) {
            ForEach(model.profiles.filter { !$0.hideFromFloatingBar }) { p in
                let isActive = p.id == active?.id
                Button {
                    if model.isOpen(p) { model.open(p) } else { Task { await model.switchTo(p) } }
                } label: {
                    HStack(spacing: 5) {
                        ColorDot(hex: p.colorHex, size: 9)
                        Text(p.name).lineLimit(1)
                        Text(model.weeklyText(p)).foregroundStyle(.secondary).monospacedDigit()
                            .opacity(model.display(p).isStale ? 0.5 : 1)
                    }
                    .font(.callout)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.accentColor.opacity(0.22) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isSwitching)
                .accessibilityLabel(isActive ? "\(p.name), active" : "Switch to \(p.name)")
            }
        }
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.12)))
        .fixedSize()
    }
}

// MARK: Switching HUD

/// A small centred panel, like the system volume display, shown while switching.
final class HUDController {
    static let shared = HUDController()
    private var panel: NSPanel?

    func start() {
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = AppModel.shared.hud
        } onChange: {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    HUDController.shared.update()
                    HUDController.shared.observe()
                }
            }
        }
    }

    private func update() {
        guard AppModel.shared.hud != nil else { panel?.orderOut(nil); return }
        if panel == nil {
            let host = NSHostingView(rootView: HUDView().environment(AppModel.shared))
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 130),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.contentView = host
            panel = p
        }
        if let screen = NSScreen.main, let p = panel {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - 160, y: f.midY - 65 + f.height * 0.12))
            p.orderFrontRegardless()
        }
    }
}

struct HUDView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            switch model.hud {
            case .working(let text):
                ProgressView().controlSize(.regular)
                Text(text).font(.headline)
            case .switching(let name, let detail):
                ProgressView().controlSize(.regular)
                Text("Switching to \(name)…").font(.headline)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            case .done(let name):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(.green)
                Text("Now using \(name)").font(.headline)
                Text("Everyone stays signed in").font(.caption).foregroundStyle(.secondary)
            case nil:
                EmptyView()
            }
        }
        .padding(20)
        .frame(width: 320, height: 130)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}
