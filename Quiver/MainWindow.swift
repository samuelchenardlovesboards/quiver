import SwiftUI
import QuiverKit

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var showNewProfile = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(showNewProfile: $showNewProfile)
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            switch model.selection {
            case .profile(let id):
                if let p = model.profile(id) { ProfilePage(profile: p).id(p.id) } else { EmptyDetail() }
            case .cleanup:
                CleanUpPage()
            case nil:
                EmptyDetail()
            }
        }
        .sheet(isPresented: $showNewProfile) { NewProfileSheet() }
        .sheet(item: $model.syncRequest) { SyncSheet(request: $0).interactiveDismissDisabled(model.isMirroring) }
        .sheet(isPresented: $model.needsOnboarding) { OnboardingSheet().interactiveDismissDisabled() }
        .onAppear {
            WindowOpener.openWindow = openWindow
            NSApp.windows.first { $0.title == "Quiver" }?.identifier = NSUserInterfaceItemIdentifier("main")
        }
    }
}

struct EmptyDetail: View {
    var body: some View {
        ContentUnavailableView("No profile selected", systemImage: "person.crop.circle", description: Text("Pick a profile in the sidebar."))
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var showNewProfile: Bool
    @AppStorage(Prefs.showFloatingBarKey) private var showFloatingBar = false
    @State private var search = ""

    var body: some View {
        @Bindable var model = model
        let shown = model.profiles.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || ($0.email ?? "").localizedCaseInsensitiveContains(search) }
        VStack(spacing: 0) {
            List(selection: $model.selection) {
                Section("Profiles") {
                    ForEach(shown) { p in
                        ProfileRow(profile: p).tag(SidebarItem.profile(p.id))
                            .contextMenu {
                                if !model.isOpen(p) { Button("Switch to \(p.name)") { Task { await model.switchTo(p) } } }
                                if model.profiles.count > 1 {
                                    Menu("Sync Sessions To") {
                                        ForEach(model.profiles.filter { $0.id != p.id }) { other in
                                            Button(other.name) { model.requestSync(from: p, to: other) }
                                        }
                                    }
                                }
                                Button("Reveal Claude Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.dataDir]) }
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $search, placement: .sidebar, prompt: "Search profiles")

            Divider()
            VStack(spacing: 2) {
                Toggle(isOn: $showFloatingBar) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Floating bar")
                        Text("Above all windows").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 6)

                Button { model.selection = .cleanup } label: {
                    HStack {
                        Image(systemName: "trash").frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Clean Up")
                            Text(cleanupSubtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(model.selection == .cleanup ? Color.accentColor.opacity(0.18) : .clear))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)

                Button { showNewProfile = true } label: {
                    Label("New Profile…", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .padding(10)
            }
        }
    }

    private var cleanupSubtitle: String {
        let safe = model.worktrees.filter(\.isSafe).reduce(Int64(0)) { $0 + $1.bytes }
            + model.storageItems.filter { $0.blockedReason == nil }.reduce(Int64(0)) { $0 + $1.bytes }
        return safe > 0 ? "\(safe.byteString) can be freed" : "Storage, sessions, processes"
    }
}

struct ProfileRow: View {
    @Environment(AppModel.self) private var model
    let profile: Profile

    var body: some View {
        HStack(spacing: 8) {
            ProfileBadge(profile: profile, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(profile.name).lineLimit(1)
                    if model.isOpen(profile) { Text("· open").font(.caption).foregroundStyle(.secondary) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            let stale = model.display(profile).isStale
            HStack(spacing: 4) {
                Circle().fill(stale ? Color.secondary : usageColor(model.weekly(profile))).frame(width: 6, height: 6)
                Text(model.weeklyText(profile)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .opacity(stale ? 0.5 : 1)
            .help(stale ? "Last saved reading, \(relative(model.display(profile).readingTime))" : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly limit \(model.weeklyText(profile, withAge: true))")
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        if case .wrongAccount = model.accountStatus(profile) { return "⚠︎ Wrong account signed in" }
        if let e = profile.email, !e.isEmpty { return e }
        let f = model.facts[profile.id]
        if f?.signedIn == true { return profile.isMain ? "Main Claude folder" : "Signed in" }
        return "Not signed in yet"
    }
}
