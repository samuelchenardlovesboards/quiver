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

            if let wrong = model.wrongAccountText(profile) {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Signed in to the wrong account").font(.callout.weight(.semibold))
                            Text(wrong + " In \(profile.name)'s Claude, open the account menu, choose Log out, then sign in as \(profile.name). Until then Quiver doesn't show that account's usage here or sync sessions into it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            UsageSection(profile: profile, usage: usage, display: model.display(profile), live: model.live[profile.id],
                         keychainBlocked: model.keychainBlocked, showDetails: $showDetails)

            Section("Claude") {
                LabeledContent("Data folder") {
                    HStack {
                        Text(abbreviatedPath(profile.dataDirPath)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([profile.dataDir]) }
                            .buttonStyle(.link)
                    }
                }
                LabeledContent("Sign-in", value: signInText(facts))
                LabeledContent("Status", value: open ? "Open" : "Closed")
                LabeledContent("Sessions") {
                    HStack {
                        Text(model.sessionsLoading && model.sessionsByProfile[profile.id] == nil ? "Counting…"
                             : model.sessionCount(profile).map { "\($0.formatted()) in this profile" } ?? "None until it's signed in")
                        Button("View") { model.cleanTab = .sessions; model.selection = .cleanup }.buttonStyle(.link)
                        Button("Sync…") { model.requestSync(from: profile) }
                            .disabled(model.profiles.count < 2 || model.isSwitching || model.isMirroring)
                            .help("Make another profile's session list match this one's")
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

    private func signInText(_ facts: DesktopDataDir.ConfigFacts?) -> String {
        switch model.accountStatus(profile) {
        case .wrongAccount(let who): return "Signed in as \(model.accountName(who)), not this profile's account"
        case .ok: return facts?.signedIn == true ? "Signed in" : "Not signed in yet. Open Claude to sign in once."
        case .notSignedIn: return "Not signed in yet. Open Claude to sign in once."
        }
    }

    private func accountLine(_ facts: DesktopDataDir.ConfigFacts?) -> String {
        var parts: [String] = []
        if let e = profile.email, !e.isEmpty { parts.append(e) }
        if let a = model.account(of: profile) { parts.append("Account \(a.prefix(8))") }
        if facts?.signedIn != true { parts.append("Not signed in yet") }
        return parts.isEmpty ? "New profile" : parts.joined(separator: " · ")
    }
}

struct UsageSection: View {
    @Environment(AppModel.self) private var model
    let profile: Profile
    let usage: UsageSummary?
    let display: UsageDisplay
    let live: AppModel.LiveState?
    let keychainBlocked: Bool
    @Binding var showDetails: Bool

    var body: some View {
        Section {
            if let weekly = display.weekly {
                VStack(alignment: .leading, spacing: 10) {
                    LimitRow(title: "Weekly limit", percent: weekly, resetsAt: display.weeklyResetsAt,
                             resetIsEstimate: display.source == .saved && usage?.latestWeeklyReset() == nil)
                    if let fh = display.fiveHour {
                        LimitRow(title: "5-hour limit", percent: fh, resetsAt: display.fiveHourResetsAt, resetIsEstimate: false)
                    }
                }
                .opacity(display.isStale ? 0.45 : 1)
                ForEach(display.others) { l in
                    LabeledContent(l.label) {
                        Text("\(Int(l.percent.rounded()))%" + (l.resetsAt.map { " · resets \(resetText($0))" } ?? ""))
                            .monospacedDigit()
                    }
                    .opacity(display.isStale ? 0.45 : 1)
                }
                LabeledContent("Extra usage", value: extraText)
                    .opacity(display.isStale ? 0.45 : 1)
                if let usage {
                    WeeklyChart(points: usage.series(days: 7), days: 7)
                        .frame(height: 120)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No usage yet").font(.headline)
                    Text(live?.error == .notSignedIn
                         ? "Sign in to Claude in this profile, and Quiver will show its limits here."
                         : "Quiver asks Anthropic for this profile's limits every few minutes.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            if keychainBlocked || live?.error == .keychainDenied {
                KeychainNote()
            }
            sourceLine
        } header: {
            Text("Plan usage")
        }
    }

    private var sourceLine: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                switch display.source {
                case .live:
                    Label("Live from Anthropic, checked \(relative(display.readingTime)).", systemImage: "dot.radiowaves.left.and.right")
                case .saved:
                    Label("Last saved reading, \(relative(display.readingTime)).", systemImage: display.isStale ? "clock.badge.exclamationmark" : "clock")
                case .none:
                    EmptyView()
                }
                if display.source != .live, let e = live?.error, e != .keychainDenied {
                    Text("Live usage isn't available: \(e.message)")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if live?.checking == true { ProgressView().controlSize(.small) }
            Button("Check Now") { model.pollLiveUsage(force: true) }
                .disabled(live?.checking == true)
            if usage?.latest != nil { Button("Usage Details…") { showDetails = true } }
        }
    }

    private var extraText: String {
        if display.extraEnabled == false { return "Off" }
        guard let x = display.extraPercent, x > 0 else { return display.extraEnabled == true ? "None used" : "None this week" }
        return "\(Int(x.rounded()))% used"
    }
}

struct LimitRow: View {
    let title: String
    let percent: Double
    let resetsAt: Date?
    let resetIsEstimate: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(percent.rounded()))%").font(.body.monospacedDigit().weight(.semibold))
                if let r = resetsAt {
                    Text("· resets \(resetIsEstimate ? "about " : "")\(resetText(r))").foregroundStyle(.secondary)
                }
            }
            Meter(value: percent)
        }
        .accessibilityElement(children: .combine)
    }
}

struct KeychainNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "key.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Quiver needs Keychain access for live usage").font(.callout.weight(.semibold))
                Text("macOS asks before Quiver can read Claude's sign-in (the Keychain item “Claude Safe Storage”). Click Try Again, then choose Always Allow. Until then Quiver shows the last saved reading.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Try Again") { model.pollLiveUsage(force: true) }
            }
        }
        .padding(.vertical, 4)
    }
}

/// "Sat 9:59 AM", or "3:20 PM" when it's today.
func resetText(_ d: Date) -> String {
    Calendar.current.isDateInToday(d)
        ? d.formatted(date: .omitted, time: .shortened)
        : d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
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
