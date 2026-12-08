import Charts
import SwiftUI
import QuiverKit

struct NewProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = ""
    @State private var chrome = ""

    var body: some View {
        let all = model.chromeProfiles
        VStack(alignment: .leading, spacing: 14) {
            Text("New Profile").font(.title3.weight(.semibold))
            Text("A profile is one Claude account with its own Claude window, so it stays signed in. All your sessions show up in it too.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Name", text: $name, prompt: Text("For example, Work"))
                HStack {
                    Text("Colour")
                    Spacer()
                    ForEach(ProfileStore.palette, id: \.self) { hex in
                        Button { color = hex } label: {
                            Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(.primary.opacity(color == hex ? 0.8 : 0), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Colour \(hex)")
                    }
                }
                if Chrome.isInstalled(model.env) {
                    Picker("Chrome profile", selection: $chrome) {
                        Text("None").tag("")
                        ForEach(all) { cp in Text(cp.label(among: all) + (cp.hasClaudeExtension ? "  ·  Claude extension" : "")).tag(cp.dir) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: Chrome.isInstalled(model.env) ? 150 : 110)
            Text("After you create it, switch to it once and sign in to Claude in the window that opens.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create Profile") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    let p = model.addProfile(name: n, colorHex: color.isEmpty ? ProfileStore.nextColor(model.profiles.map(\.colorHex)) : color,
                                             chromeDir: chrome.isEmpty ? nil : chrome)
                    model.selection = .profile(p.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { color = ProfileStore.nextColor(model.profiles.map(\.colorHex)) }
    }
}

struct OnboardingSheet: View {
    @Environment(AppModel.self) private var model
    @State private var accounts: [(account: String, sessions: Int, isSignedIn: Bool)] = []
    @State private var mainName = "Main"
    @State private var names: [String: String] = [:]
    @State private var include: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up Quiver").font(.title3.weight(.semibold))
            if !ClaudeApp.isInstalled(model.env) {
                Label("Claude isn't in your Applications folder. Quiver needs /Applications/Claude.app.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text(accounts.count > 1
                 ? "Your Claude app has sessions from \(accounts.count) accounts. The one signed in now becomes your main profile. Each other account can get its own profile that stays signed in, and every profile sees all sessions."
                 : "The account signed in to Claude now becomes your main profile. Add more profiles any time.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Section("Signed in now") {
                    TextField("Profile name", text: $mainName)
                    if let main = accounts.first(where: \.isSignedIn) {
                        Text("Account \(main.account.prefix(8)) · \(main.sessions) sessions").font(.caption).foregroundStyle(.secondary)
                    }
                }
                let others = accounts.filter { !$0.isSignedIn }
                if !others.isEmpty {
                    Section("Other accounts on this Mac") {
                        ForEach(others, id: \.account) { a in
                            HStack {
                                Toggle("", isOn: Binding(get: { include[a.account] ?? true }, set: { include[a.account] = $0 }))
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                TextField("Name", text: Binding(get: { names[a.account] ?? "" }, set: { names[a.account] = $0 }))
                                Text("\(a.sessions) sessions · \(a.account.prefix(8))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("You sign in to each one once, the first time you switch to it.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Set Up") {
                    let others = accounts.filter { !$0.isSignedIn && (include[$0.account] ?? true) }
                        .map { (name: (names[$0.account] ?? "").trimmingCharacters(in: .whitespaces), account: $0.account) }
                        .filter { !$0.name.isEmpty }
                    model.onboard(mainName: mainName.trimmingCharacters(in: .whitespaces).isEmpty ? "Main" : mainName, others: others)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            accounts = model.discoveredAccounts()
            var i = 1
            for a in accounts where !a.isSignedIn {
                names[a.account] = "Account \(i + 1)"
                i += 1
            }
        }
    }
}

struct DeleteProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    @State private var trashFolder = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete “\(profile.name)”?").font(.title3.weight(.semibold))
            Text("Quiver forgets this profile. Its Claude folder stays on your Mac unless you tick the box, so you can add it back later.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Also move its Claude folder to the Trash (signs this account out)", isOn: $trashFolder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Delete Profile", role: .destructive) {
                    model.deleteProfile(profile, trashFolder: trashFolder)
                    dismiss()
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct UsageDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let profile: Profile

    var body: some View {
        let u = model.usage[profile.id]
        VStack(alignment: .leading, spacing: 14) {
            Text("Usage details · \(profile.name)").font(.title3.weight(.semibold))
            if let u {
                WeeklyChart(points: u.series(days: 30), days: 30).frame(height: 180)
                Form {
                    LabeledContent("Times the weekly limit was hit (30 days)", value: "\(u.limitHits(days: 30))")
                    LabeledContent("Highest this week", value: u.weeklyPeaks.last.map { "\(Int($0.rounded()))%" } ?? "–")
                    if let w = u.lastResetWindow {
                        LabeledContent("Last reset seen", value: "between \(w.lowerBound.formatted(.dateTime.weekday().hour().minute())) and \(w.upperBound.formatted(.dateTime.weekday().hour().minute()))")
                    }
                    LabeledContent("Readings", value: "\(u.samples.count)")
                    Text(u.planFit)
                }
                .formStyle(.grouped)
                Text("Readings come from Claude's own usage file in this profile's folder. Claude adds one when it checks your plan, so they can be hours apart.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No readings yet.").foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 560)
    }
}
