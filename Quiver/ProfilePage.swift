import Charts
import SwiftUI
import QuiverKit

struct ProfilePage: View {
    @Environment(AppModel.self) private var model
    let profile: Profile
    @State private var showDetails = false
    @State private var showDelete = false
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let open = model.isOpen(profile)
        let facts = model.facts[profile.id]
        let usage = model.usage[profile.id]
        Form {
            // Header
            Section {
                HStack(alignment: .center, spacing: 14) {
                    ProfileBadge(profile: profile, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(profile.name).font(.title2.weight(.semibold))
                            if open { Tag(text: "Open", style: .good) }
                            if profile.isMain { Tag(text: "Main") }
                        }
                        Text(accountLine(facts)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if open {
                        Button("Show Claude") { model.open(profile) }
                    } else {
                        Button(model.running.isEmpty ? "Open Claude" : "Switch to \(profile.name)") {
                            Task { await model.switchTo(profile) }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isSwitching)
                    }
                }
                .padding(.vertical, 4)
            }

            UsageSection(profile: profile, usage: usage, showDetails: $showDetails)

            Section("Claude") {
                LabeledContent("Data folder") {
                    HStack {
                        Text(abbreviatedPath(profile.dataDirPath)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([profile.dataDir]) }
                            .buttonStyle(.link)
                    }
                }
                LabeledContent("Sign-in", value: facts?.signedIn == true ? "Signed in" : "Not signed in yet. Open Claude to sign in once.")
                LabeledContent("Status", value: open ? "Open" : "Closed")
                LabeledContent("Sessions") {
                    HStack {
                        Text(model.sessionsLoading && model.sessions.isEmpty ? "Counting…"
                             : "\(model.totalSessionCount.formatted()), shared with every profile")
                        Button("View") { model.cleanTab = .sessions; model.selection = .cleanup }.buttonStyle(.link)
                    }
                }
                TextField("Account email (shown only in Quiver)", text: Binding(
                    get: { profile.email ?? "" },
                    set: { v in model.update(profile.id) { $0.email = v.isEmpty ? nil : v } }))
            }

            ChromeSection(profile: profile)

            Section {
                HStack {
                    Text("Colour")
                    Spacer()
                    ForEach(ProfileStore.palette, id: \.self) { hex in
                        Button { model.update(profile.id) { $0.colorHex = hex } } label: {
                            Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(.primary.opacity(profile.colorHex == hex ? 0.8 : 0), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Colour \(hex)")
                    }
                }
                Toggle("Hide from the floating bar", isOn: Binding(
                    get: { profile.hideFromFloatingBar },
                    set: { v in model.update(profile.id) { $0.hideFromFloatingBar = v } }))
                HStack {
                    Button("Rename…") { newName = profile.name; renaming = true }
                    Spacer()
                    if !profile.isMain {
                        Button("Delete Profile…", role: .destructive) { showDelete = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(profile.name)
        .sheet(isPresented: $showDetails) { UsageDetailsSheet(profile: profile) }
        .sheet(isPresented: $showDelete) { DeleteProfileSheet(profile: profile) }
        .alert("Rename profile", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { model.update(profile.id) { $0.name = n } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func accountLine(_ facts: DesktopDataDir.ConfigFacts?) -> String {
        var parts: [String] = []
        if let e = profile.email, !e.isEmpty { parts.append(e) }
        if let a = facts?.accountUUID { parts.append("Account \(a.prefix(8))") }
        if facts?.signedIn != true { parts.append("Not signed in yet") }
        return parts.isEmpty ? "New profile" : parts.joined(separator: " · ")
    }
}

struct UsageSection: View {
    let profile: Profile
    let usage: UsageSummary?
    @Binding var showDetails: Bool

    var body: some View {
        Section {
            if let usage, let weekly = usage.weekly {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Weekly limit")
                        Spacer()
                        Text("\(Int(weekly.rounded()))%").font(.body.monospacedDigit().weight(.semibold))
                        if let reset = usage.estimatedNextReset {
                            Text("· resets about \(reset.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Meter(value: weekly)
                }
                LabeledContent("Extra usage", value: extraText(usage.extra))
                ForEach(usage.latest?.otherWindows ?? [], id: \.0) { key, value in
                    LabeledContent(windowName(key), value: "\(Int(value.rounded()))%")
                }
                WeeklyChart(points: usage.series(days: 7), days: 7)
                    .frame(height: 120)
                HStack {
                    Text("Last reading \(relative(usage.recordedAt)), from \(profile.name)'s Claude.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Usage Details…") { showDetails = true }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No usage yet").font(.headline)
                    Text("Claude records usage in its own file after it checks your plan. Open this profile's Claude and look at Settings › Usage once.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Plan usage")
        }
    }

    private func extraText(_ x: Double?) -> String {
        guard let x, x > 0 else { return "None this week" }
        return "\(Int(x.rounded()))%"
    }

    private func windowName(_ key: String) -> String {
        switch key {
        case "fh", "5h": return "5-hour limit"
        default: return "Limit “\(key)”"
        }
    }
}

struct WeeklyChart: View {
    let points: [UsagePoint]
    let days: Int

    var body: some View {
        if points.count < 2 {
            Text("The chart fills in as Claude records readings.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(points) { p in
                AreaMark(x: .value("Time", p.time), y: .value("Weekly %", p.percent))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(Color.accentColor.opacity(0.12))
                LineMark(x: .value("Time", p.time), y: .value("Weekly %", p.percent))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(Color.accentColor)
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
            .chartXScale(domain: Date().addingTimeInterval(-Double(days) * 86400)...Date())
            .accessibilityLabel("Weekly limit over the last \(days) days")
        }
    }
}

struct ChromeSection: View {
    @Environment(AppModel.self) private var model
    let profile: Profile

    var body: some View {
        let all = model.chromeProfiles
        let linked = model.linkedChrome(profile)
        let match = model.chromeMatch(profile)
        let better = model.chromeProfiles.signedIn(to: model.account(of: profile)).first
        Section {
            if !Chrome.isInstalled(model.env) {
                Text("Google Chrome isn't installed.").foregroundStyle(.secondary)
            } else {
                Picker("Chrome profile", selection: Binding(
                    get: { profile.chromeProfileDir ?? "" },
                    set: { v in model.setChromeLink(profile, dir: v.isEmpty ? nil : v) })) {
                    Text("None").tag("")
                    ForEach(all) { cp in Text(model.chromePickerLabel(cp)).tag(cp.dir) }
                }
                status(match: match, linked: linked)
                if let better, better.dir != linked?.dir, match != .matches {
                    HStack {
                        Text("“\(better.label(among: all))” has Claude in Chrome signed in to this account.")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Use It") { model.setChromeLink(profile, dir: better.dir) }
                    }
                }
                if let linked {
                    HStack {
                        if let name = linked.claudeBrowserName, match == .matches {
                            Text("Claude lists this browser as “\(name)”.").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Bring Forward Now") {
                            let env = model.env
                            let dir = linked.dir
                            Task.detached { _ = Chrome.bringForward(profileDir: dir, env: env) }
                        }
                    }
                }
                Text("Claude works with the Claude in Chrome extension that's signed in to the same claude.ai account. When you switch to \(profile.name), Quiver opens the linked Chrome profile so its extension is ready.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Chrome")
        }
    }

    @ViewBuilder
    private func status(match: AppModel.ChromeMatch, linked: ChromeProfile?) -> some View {
        switch match {
        case .matches:
            Label("Claude in Chrome here is signed in to this account", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .otherAccount(let who):
            Label("Claude in Chrome here is signed in to \(who). After you switch, Claude won't see this browser until you sign the extension in to this account.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .signedOut:
            Label("Claude in Chrome is installed here but not signed in", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        case .noExtension:
            Label("No Claude in Chrome extension in this Chrome profile", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        case .unknownAccount:
            Label("Sign in to Claude in this profile once, then Quiver can check which Chrome profile matches", systemImage: "info.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .none:
            EmptyView()
        }
    }
}
