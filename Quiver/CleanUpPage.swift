import SwiftUI
import QuiverKit

struct CleanUpPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Clean Up").font(.title2.weight(.semibold))
                Text("Everything goes to the Trash, so you can put it back. Files and processes in use are always skipped.")
                    .foregroundStyle(.secondary)
                Picker("", selection: $model.cleanTab) {
                    ForEach(CleanTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                .padding(.top, 6)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)
            Divider()
            switch model.cleanTab {
            case .storage: StorageTab()
            case .sessions: SessionsTab()
            case .running: RunningTab()
            }
        }
        .navigationTitle("Clean Up")
    }
}

// MARK: Storage

struct StorageTab: View {
    @Environment(AppModel.self) private var model
    @State private var pickedWorktrees: Set<String> = []
    @State private var pickedItems: Set<String> = []
    @State private var showReview = false

    var body: some View {
        let safeWT = model.worktrees.filter(\.isSafe)
        let total = safeWT.reduce(Int64(0)) { $0 + $1.bytes } + model.storageItems.filter { $0.blockedReason == nil }.reduce(Int64(0)) { $0 + $1.bytes }
        Form {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text(model.storageScanning ? "Scanning…" : total.byteString).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        Text("can be freed").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.storageScanning || model.worktreesChecking { ProgressView().controlSize(.small) }
                    Button("Scan Again") { model.scanStorage() }.disabled(model.storageScanning)
                    Button("Review \(pickedWorktrees.count + pickedItems.count) Item\(pickedWorktrees.count + pickedItems.count == 1 ? "" : "s")…") { showReview = true }
                        .keyboardShortcut(.defaultAction)
                        .disabled(pickedWorktrees.isEmpty && pickedItems.isEmpty)
                }
                if let r = model.cleanupResult { Label(r, systemImage: "checkmark.circle").foregroundStyle(.green) }
            }

            Section {
                if model.worktrees.isEmpty {
                    Text(model.storageScanning ? "Looking for worktrees…" : "No worktrees from Claude sessions.").foregroundStyle(.secondary)
                }
                ForEach(model.worktrees) { w in
                    HStack(alignment: .top) {
                        Toggle("", isOn: Binding(
                            get: { pickedWorktrees.contains(w.path) },
                            set: { on in if on { pickedWorktrees.insert(w.path) } else { pickedWorktrees.remove(w.path) } }))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .disabled(!w.isSafe)
                            .accessibilityLabel("Select worktree \(w.name)")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text((w.repo as NSString).lastPathComponent).fontWeight(.medium)
                                Text(w.name).foregroundStyle(.secondary)
                                if !w.checked { ProgressView().controlSize(.mini) }
                                else if w.isSafe { Tag(text: "Safe", style: .good) }
                                else if let p = w.problem { Tag(text: p, style: .warn) }
                            }
                            HStack(spacing: 4) {
                                if let p = model.profile(w.profileID) { ColorDot(hex: p.colorHex); Text(p.name) }
                                if let t = w.sessionTitle { Text("· \(t)").lineLimit(1) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(w.checked ? w.bytes.byteString : "–").monospacedDigit()
                            Text(w.createdAt.map(shortDate) ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([w.url]) } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless).help("Show in Finder")
                    }
                }
            } header: {
                HStack {
                    Text("Worktrees")
                    Spacer()
                    if !safeWT.isEmpty {
                        Button("Select \(safeWT.count) Safe") { pickedWorktrees = Set(safeWT.map(\.path)) }.buttonStyle(.link)
                    }
                }
            } footer: {
                Text("Safe means: no changed or new files, every commit also exists on another branch or remote, nothing running in it, and no open session using it. The branch stays.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Storage") {
                ForEach(model.storageItems) { item in
                    HStack(alignment: .top) {
                        Toggle("", isOn: Binding(
                            get: { pickedItems.contains(item.id) },
                            set: { on in if on { pickedItems.insert(item.id) } else { pickedItems.remove(item.id) } }))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .disabled(item.blockedReason != nil || item.bytes == 0 && item.sessions.isEmpty)
                            .accessibilityLabel("Select \(item.title)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                            Text(item.blockedReason ?? item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(item.bytes.byteString).monospacedDigit()
                    }
                }
                if model.storageItems.isEmpty && !model.storageScanning {
                    Text("Nothing scanned yet.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if model.storageItems.isEmpty && !model.storageScanning { model.scanStorage() } }
        .sheet(isPresented: $showReview) {
            ReviewSheet(worktrees: model.worktrees.filter { pickedWorktrees.contains($0.path) },
                        items: model.storageItems.filter { pickedItems.contains($0.id) }) {
                pickedWorktrees = []
                pickedItems = []
            }
        }
    }
}

/// The one sheet before anything moves: the exact list, then Move to Trash.
struct ReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let worktrees: [WorktreeInfo]
    let items: [StorageItem]
    let onDone: () -> Void

    var body: some View {
        let total = worktrees.reduce(Int64(0)) { $0 + $1.bytes } + items.reduce(Int64(0)) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(total.byteString) to the Trash?").font(.title3.weight(.semibold))
            Text("You can put anything back from the Trash until you empty it.").foregroundStyle(.secondary)
            List {
                ForEach(worktrees) { w in
                    HStack { Text("Worktree \(w.name)"); Text(abbreviatedPath(w.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle); Spacer(); Text(w.bytes.byteString).monospacedDigit() }
                }
                ForEach(items) { i in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(i.title); Spacer(); Text(i.bytes.byteString).monospacedDigit() }
                        if i.kind == .oldSessions {
                            Text("\(i.sessions.count) sessions: transcripts and file history go to the Trash, and the sessions leave every profile's list.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(i.urls.prefix(6), id: \.self) { u in
                                Text(abbreviatedPath(u.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            if i.urls.count > 6 { Text("and \(i.urls.count - 6) more").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Move to Trash", role: .destructive) {
                    let w = worktrees, it = items
                    dismiss()
                    onDone()
                    Task { await model.performCleanup(worktrees: w, items: it) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
    }
}

// MARK: Sessions

struct SessionsTab: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var hideScheduled = true
    @State private var showArchived = false
    @State private var sort = 1
    @State private var picked: Set<String> = []

    var body: some View {
        let rows = filtered()
        let openNames = model.profiles.filter(model.isOpen).map(\.name)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(model.sessions.count.formatted()) sessions").fontWeight(.semibold)
                Text("· in sync across all \(model.profiles.count) profile\(model.profiles.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                if model.sessionsLoading { ProgressView(value: model.sessionsProgress).frame(width: 120) }
                Spacer()
                TextField("Search titles and projects", text: $search).textFieldStyle(.roundedBorder).frame(width: 240)
            }
            if !openNames.isEmpty {
                Label("Claude is open for \(openNames.joined(separator: ", ")). Archive changes reach it the next time it closes, at your next switch. Other profiles get them now.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Toggle("Hide scheduled task runs", isOn: $hideScheduled)
                Toggle("Show archived", isOn: $showArchived)
                Spacer()
                Picker("Sort", selection: $sort) {
                    Text("Oldest").tag(0)
                    Text("Newest").tag(1)
                    Text("Largest").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
            HStack {
                Text("\(rows.count.formatted()) shown · \(picked.count) selected").foregroundStyle(.secondary)
                Spacer()
                let pickedRows = rows.filter { picked.contains($0.id) }
                if pickedRows.contains(where: { $0.info.isArchived }) {
                    Button("Unarchive \(pickedRows.filter(\.info.isArchived).count)") {
                        model.setArchived(Set(pickedRows.filter(\.info.isArchived).map(\.id)), archived: false)
                        picked = []
                    }
                }
                Button("Archive \(pickedRows.filter { !$0.info.isArchived }.count)") {
                    model.setArchived(Set(pickedRows.filter { !$0.info.isArchived }.map(\.id)), archived: true)
                    picked = []
                }
                .disabled(!pickedRows.contains { !$0.info.isArchived })
            }
            if model.sessions.isEmpty && !model.sessionsLoading {
                ContentUnavailableView("No sessions yet", systemImage: "text.bubble",
                                       description: Text("Sessions show up here after you use Claude's Code tab in any profile. Every profile sees all of them."))
            } else {
                List(rows) { row in
                    SessionRow(row: row, picked: Binding(
                        get: { picked.contains(row.id) },
                        set: { on in if on { picked.insert(row.id) } else { picked.remove(row.id) } }))
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
            }
        }
        .padding(20)
        .onAppear { if model.sessions.isEmpty { model.loadSessions() } }
    }

    private func filtered() -> [MergedSession] {
        var rows = model.sessions.filter { r in
            (showArchived || !r.info.isArchived) && (!hideScheduled || !r.info.scheduled)
                && (search.isEmpty || r.info.title.localizedCaseInsensitiveContains(search) || r.info.cwd.localizedCaseInsensitiveContains(search))
        }
        switch sort {
        case 0: rows.sort { $0.info.lastActivityAt < $1.info.lastActivityAt }
        case 2: rows.sort { model.transcripts.size(for: $0.info) > model.transcripts.size(for: $1.info) }
        default: rows.sort { $0.info.lastActivityAt > $1.info.lastActivityAt }
        }
        return rows
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let row: MergedSession
    @Binding var picked: Bool

    var body: some View {
        HStack(alignment: .top) {
            Toggle("", isOn: $picked).labelsHidden().toggleStyle(.checkbox).accessibilityLabel("Select \(row.info.title)")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.info.title).fontWeight(.medium).lineLimit(1)
                    if row.info.isArchived { Tag(text: "Archived") }
                    if row.info.turnOpenAt != nil && Date().timeIntervalSince(row.info.lastActivity) < 600 { Tag(text: "Working now", style: .good) }
                    if let w = row.info.worktreeName { Tag(text: "Worktree \(w)") }
                }
                HStack(spacing: 4) {
                    Text(row.info.project.isEmpty ? "No folder" : row.info.project)
                    if let p = model.profile(row.startedIn) {
                        Text("· started in")
                        ColorDot(hex: p.colorHex)
                        Text(p.name)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(relative(row.info.lastActivity)).font(.callout)
                Text(shortDate(row.info.lastActivity)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: Still running

struct RunningTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.leftovers.reduce(0) { $0 + $1.processes.count }
        let memory = model.leftovers.reduce(UInt64(0)) { $0 + $1.memory }
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading) {
                        Text(model.leftoversScanning ? "Looking…" : "\(count) left running").font(.title3.weight(.semibold))
                        Text("\(memory.byteString) of memory. Only processes whose Claude session has ended are listed; apps like Google Chrome never are.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Look Again") { model.scanLeftovers() }.disabled(model.leftoversScanning)
                    Button("End All…") {
                        let pids = model.leftovers.flatMap { $0.processes.map(\.record.pid) }
                        if model.confirm("End \(pids.count) processes?", "Each gets a normal quit signal (SIGTERM).", ok: "End All", cancel: "Cancel") {
                            model.end(pids)
                        }
                    }
                    .disabled(count == 0)
                }
            }
            if count == 0 && !model.leftoversScanning {
                Section { Text("Nothing left running from closed sessions.").foregroundStyle(.secondary) }
            }
            ForEach(model.leftovers) { g in
                Section {
                    ForEach(g.processes) { lp in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(lp.record.name).fontWeight(.medium)
                                    ForEach(lp.ports, id: \.self) { Tag(text: ":\($0)", style: .accent) }
                                }
                                Text("pid \(lp.record.pid) · up \(relative(lp.record.startTime).replacingOccurrences(of: " ago", with: "")) · \(lp.record.residentBytes.byteString)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("End") { model.end([lp.record.pid]) }
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text(abbreviatedPath(g.folder)).lineLimit(1).truncationMode(.middle)
                        if !g.folderExists { Tag(text: "Folder deleted", style: .warn) }
                        if let t = model.sessionTitle(g.hostSessionID) { Text("· \(t)").foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Button("End \(g.processes.count)") { model.end(g.processes.map(\.record.pid)) }.buttonStyle(.link)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.scanLeftovers() }
    }
}
