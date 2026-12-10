import SwiftUI
import QuiverKit

/// One-way Sync (Sam, 2026-12-09): pick From and To, review the exact changes, then To's
/// session list matches From's. Sessions only in To are archived, not removed.
struct SyncSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: SyncRequest

    enum Stage {
        case pick, review(MirrorPlan), confirmQuit(MirrorPlan, [SessionInfo]), busy, done(AppModel.SyncOutcome)
        case failed(String), undoing, undone
    }

    @State private var from: UUID?
    @State private var to: UUID?
    @State private var stage: Stage = .pick
    @State private var preview: Result<MirrorPlan, Error>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch stage {
            case .pick: pick
            case .review(let plan): review(plan)
            case .confirmQuit(let plan, let busy): confirmQuit(plan, busy)
            case .busy: working("Syncing \(name(to))…", "Backing up \(name(to))'s session list first.")
            case .undoing: working("Undoing the sync…", "Putting \(name(to))'s session list back.")
            case .done(let outcome): done(outcome)
            case .failed(let text): failed(text)
            case .undone: undone
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            from = from ?? request.from
            to = to ?? request.to
        }
        .task(id: "\(from?.uuidString ?? "")-\(to?.uuidString ?? "")") {
            await refreshPreview()
            await testStep()
        }
    }

    // MARK: Stages

    private var pick: some View {
        Group {
            Text("Sync Sessions").font(.title3.weight(.semibold))
            Text("To ends up with exactly From's sessions. Nothing changes until you review the list.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .bottom, spacing: 10) {
                profilePicker("From", selection: $from)
                Button { swap(&from, &to) } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help("Swap From and To")
                    .accessibilityLabel("Swap From and To")
                profilePicker("To", selection: $to)
            }
            pickSummary
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Review and Sync…") { if case .success(let p) = preview { stage = .review(p) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canReview)
            }
        }
    }

    @ViewBuilder private var pickSummary: some View {
        if from == nil || to == nil || from == to {
            Text("Pick two different profiles.").foregroundStyle(.secondary)
        } else {
            switch preview {
            case nil:
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Comparing…").foregroundStyle(.secondary) }
            case .failure(let e):
                Note(text: e.localizedDescription, warn: true)
            case .success(let p) where p.fromCount == 0:
                Note(text: "\(p.fromName) has no sessions. Syncing would archive every session in \(p.toName), so Quiver won't. Pick another From profile.", warn: true)
            case .success(let p) where p.isEmpty:
                Text("\(p.toName) already lists exactly \(p.fromName)'s sessions. Nothing to change.").foregroundStyle(.secondary)
            case .success(let p):
                (Text("\(p.toName) will match \(p.fromName): ")
                 + Text("\(p.adds.count) added, \(p.updates.count) updated, ").bold()
                 + Text("\(p.archives.count) archived").bold().foregroundColor(.red)
                 + Text("."))
                if model.profile(to).map(model.isOpen) == true {
                    Text("\(p.toName)'s Claude is open. Quiver will quit it to sync and open it again after.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func review(_ plan: MirrorPlan) -> some View {
        Group {
            Text("Make \(plan.toName) match \(plan.fromName)").font(.title3.weight(.semibold))
            Text("\(plan.changes.count) change\(plan.changes.count == 1 ? "" : "s") in \(plan.toName). \(plan.fromName) isn't changed. Quiver backs up \(plan.toName)'s list first.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    group("Archive \(plan.archives.count) only in \(plan.toName)", plan.archives, red: true) { s in
                        "only in \(plan.toName), \(s.lastActivity.formatted(.relative(presentation: .named)))"
                    }
                    group("Add \(plan.adds.count) from \(plan.fromName)", plan.adds) { s in s.lastActivity.formatted(.relative(presentation: .named)) }
                    group("Update \(plan.updates.count)", plan.updates, reasons: true) { _ in "" }
                }
            }
            .frame(maxHeight: 320)
            Text("Archived sessions stay in \(plan.toName), hidden from its list. Ones already archived there are left alone. Transcripts aren't touched.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back") { stage = .pick }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sync \(plan.changes.count) Change\(plan.changes.count == 1 ? "" : "s")") { start(plan) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func confirmQuit(_ plan: MirrorPlan, _ busy: [SessionInfo]) -> some View {
        Group {
            Text("Quit \(plan.toName)'s Claude to sync?").font(.title3.weight(.semibold))
            Text("Quiver never writes into a Claude that's running. It quits \(plan.toName)'s Claude, syncs, and opens it again. \(plan.toName) stays signed in.")
                .fixedSize(horizontal: false, vertical: true)
            if let first = busy.first {
                Note(text: "“\(first.title)”\(busy.count > 1 ? " and \(busy.count - 1) more" : "") \(busy.count > 1 ? "are" : "is") replying right now. Quitting stops that reply.", warn: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Quit and Sync") { run() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func working(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private func done(_ o: AppModel.SyncOutcome) -> some View {
        Group {
            if o.plan.isEmpty {
                Text("Already the same").font(.title3.weight(.semibold))
                Text("\(o.plan.toName) already lists exactly \(o.plan.fromName)'s sessions. Nothing changed.")
            } else {
                Text("\(o.plan.toName) now matches \(o.plan.fromName)").font(.title3.weight(.semibold))
                Text("\(o.plan.adds.count) added, \(o.plan.updates.count) updated, \(o.plan.archives.count) archived. A backup of the old list is in Quiver's Backups folder.")
                    .fixedSize(horizontal: false, vertical: true)
                if !o.errors.isEmpty {
                    Note(text: "\(o.errors.count) didn't change: " + o.errors.prefix(4).joined(separator: "; "), warn: true)
                }
            }
            HStack {
                if !o.plan.isEmpty, model.syncState.lastMirror != nil {
                    Button("Undo Sync") { undo() }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ text: String) -> some View {
        Group {
            Text("Nothing was changed").font(.title3.weight(.semibold))
            Note(text: text, warn: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Back") { stage = .pick; Task { await refreshPreview() } }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var undone: some View {
        Group {
            Text("Sync undone").font(.title3.weight(.semibold))
            Text("\(name(to))'s session list is back the way it was. The synced list went to the Trash, in case you want it.")
                .fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
    }

    // MARK: Parts

    private func profilePicker(_ label: String, selection: Binding<UUID?>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Picker(label, selection: selection) {
                ForEach(model.profiles) { p in Text(p.name).tag(Optional(p.id)) }
            }
            .labelsHidden()
        }
        .frame(maxWidth: .infinity)
    }

    private func group(_ title: String, _ items: [MirrorChange], red: Bool = false, reasons: Bool = false,
                       detail: @escaping (SessionInfo) -> String) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { c in
                    HStack {
                        Text(c.session.title).lineLimit(1)
                        Spacer()
                        Text(reasons ? c.reasons.joined(separator: ", ") : detail(c.session))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                    Divider()
                }
            }
            .padding(.top, 4)
        } label: {
            Text(title).fontWeight(.semibold).foregroundStyle(red ? Color.red : Color.primary)
        }
        .disabled(items.isEmpty)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var canReview: Bool {
        guard case .success(let p) = preview else { return false }
        return p.fromCount > 0 && !p.isEmpty
    }

    private func name(_ id: UUID?) -> String { model.profile(id)?.name ?? "the profile" }

    // MARK: Actions

    private func refreshPreview() async {
        preview = nil
        guard let f = model.profile(from), let t = model.profile(to), f.id != t.id else { return }
        do { preview = .success(try await model.planSync(from: f, to: t)) } catch { preview = .failure(error) }
    }

    private func start(_ plan: MirrorPlan) {
        guard let t = model.profile(to) else { return }
        if model.isOpen(t) { stage = .confirmQuit(plan, model.replying(in: t)) } else { run() }
    }

    private func run() {
        guard let f = model.profile(from), let t = model.profile(to) else { return }
        stage = .busy
        Task {
            do { stage = .done(try await model.performSync(from: f, to: t)) }
            catch { stage = .failed(error.localizedDescription) }
        }
    }

    /// Test mode only: walks the sheet as far as `-QuiverTestSyncStep` says.
    private func testStep() async {
        guard model.env.isTestMode, let step = UserDefaults.standard.string(forKey: "QuiverTestSyncStep"),
              case .pick = stage, case .success(let plan) = preview else { return }
        // The preview task restarts once as the sheet opens; only the last one may act.
        guard (try? await Task.sleep(for: .seconds(1))) != nil, !Task.isCancelled else { return }
        switch step {
        case "review": stage = .review(plan)
        case "run", "undo":
            guard let f = model.profile(from), let t = model.profile(to) else { return }
            stage = .busy
            do { stage = .done(try await model.performSync(from: f, to: t)) } catch { stage = .failed(error.localizedDescription); return }
            if step == "undo" { try? await Task.sleep(for: .seconds(1)); undo() }
        default: break
        }
    }

    private func undo() {
        stage = .undoing
        Task {
            do { try await model.undoLastSync(); stage = .undone }
            catch { stage = .failed(error.localizedDescription) }
        }
    }
}

/// A short tinted note inside a sheet.
private struct Note: View {
    var text: String
    var warn = false
    var body: some View {
        Label(text, systemImage: warn ? "exclamationmark.triangle.fill" : "info.circle")
            .font(.callout)
            .foregroundStyle(warn ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill((warn ? Color.orange : Color.secondary).opacity(0.12)))
    }
}
