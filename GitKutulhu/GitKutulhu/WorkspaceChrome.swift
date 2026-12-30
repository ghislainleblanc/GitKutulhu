import SwiftUI

struct WorkspaceToolbar: ToolbarContent {
    @Bindable var store: BranchStore
    let createBranch: () -> Void

    var body: some ToolbarContent {
        ToolbarSpacer(.flexible)

        if store.isBusy {
            ToolbarItem {
                ProgressView()
                    .controlSize(.small)
                    .padding(10)
            }
        }

        ToolbarItemGroup {
            Button("Refresh", systemImage: "arrow.clockwise", action: store.refresh)
                .help("Refresh")
                .disabled(store.isBusy || store.repository == nil)

            Button("Fetch", systemImage: "arrow.down.circle", action: store.fetch)
                .help("Fetch remote changes")
                .disabled(store.isBusy || store.repository?.remotes.isEmpty != false)
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup {
            Picker("Remote", selection: $store.selectedRemote) {
                if store.selectedRemote.isEmpty {
                    Text("No remote").tag("")
                }

                ForEach(store.repository?.remotes ?? [], id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .frame(maxWidth: 140)
            .disabled(store.isBusy || store.selectedRemote.isEmpty)

            Button("Push branch", systemImage: "arrow.up", action: store.push)
                .help("Publish the current branch to the selected remote")
                .disabled(!store.canManageBranches || store.repository?.currentBranch == nil || store.selectedRemote.isEmpty)
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button("Branch", systemImage: "arrow.triangle.branch", action: createBranch)
                .help("Create branch")
                .disabled(!store.canManageBranches)
        }
    }
}

struct RepositorySidebar: View {
    let store: BranchStore
    @Binding var section: WorkspaceSection
    let createBranch: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("WORKSPACE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)

                    Text(verbatim: store.repository?.root.lastPathComponent ?? String(localized: "No repository"))
                        .font(.title3.weight(.semibold))

                    if let root = store.repository?.root {
                        Text(verbatim: root.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text("Open a local clone to manage its GitHub branches.").font(.caption).foregroundStyle(.secondary)
                    }
                }

                VStack(spacing: 5) {
                    SidebarItem(title: "Commit history", icon: "clock.arrow.circlepath", selected: section == .history) { section = .history }

                    SidebarItem(title: "Working changes", icon: "square.and.pencil", selected: section == .changes) { section = .changes }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("LOCAL BRANCHES").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)

                        Spacer()

                        Button(action: createBranch) { Image(systemName: "plus") }
                            .buttonStyle(.plain).help("Create branch").accessibilityLabel("Create branch")
                            .disabled(!store.canManageBranches)
                    }

                    ForEach(store.repository?.branches.filter { $0.remote == nil } ?? []) { branch in
                        RepositoryBranchRow(store: store, branch: branch)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("REMOTE BRANCHES").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)

                    ForEach(store.repository?.branches.filter { $0.remote != nil } ?? []) { branch in
                        RepositoryBranchRow(store: store, branch: branch)
                    }

                    Text("Fetch to update remote branches.").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(16)
        }
    }
}

struct RepositoryBranchRow: View {
    let store: BranchStore
    let branch: GitBranch
    @State private var showsRename = false
    @State private var showsDelete = false
    @State private var pendingRebase: GitRebase?
    @State private var name = ""

    var isCurrent: Bool {
        branch.remote == nil && store.repository?.currentBranch?.utf8.elementsEqual(branch.name.utf8) == true
    }

    var body: some View {
        Button { store.checkout(branch) } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.triangle.branch")

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: branch.displayName).lineLimit(1).truncationMode(.middle)

                    if !branch.upstream.isEmpty {
                        Text(verbatim: branch.upstream).font(.caption2).foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)

                if isCurrent {
                    Image(systemName: "checkmark").font(.caption2)
                }
            }
            .font(.caption).foregroundStyle(isCurrent ? Color.accentColor : .secondary)
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(isCurrent ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("Check out branch")
        .contextMenu {
            Button("Check out branch") { store.checkout(branch) }.disabled(isCurrent)

            Button("Rebase current branch onto this branch…") {
                if let repository = store.repository, let source = repository.currentLocalBranch {
                    pendingRebase = GitRebase(root: repository.root, source: source, target: branch)
                }
            }
            .disabled(isCurrent || store.repository?.currentLocalBranch == nil)

            if branch.remote == nil {
                Button("Rename branch") {
                    name = branch.name
                    showsRename = true
                }

                Button("Delete local branch", role: .destructive) { showsDelete = true }.disabled(isCurrent)
            }
        }
        .disabled(!store.canManageBranches)
        .alert("Rebase current branch?", isPresented: Binding(get: { pendingRebase != nil }, set: {
            if !$0 {
                pendingRebase = nil
            }
        }), presenting: pendingRebase) { plan in
            Button("Cancel", role: .cancel) {}

            Button("Rebase", role: .destructive) { store.rebase(plan) }
        } message: { plan in
            Text("Replay commits from “\(plan.source.name)” onto “\(plan.target.displayName)”? This rewrites local history and can make published commits diverge. Nothing will be pushed.")
        }
        .alert("Rename branch", isPresented: $showsRename) {
            TextField("Branch name", text: $name)

            Button("Cancel", role: .cancel) {}

            Button("Rename") { store.rename(branch, to: name) }.disabled(name.isEmpty)
        } message: {
            Text("Renaming affects the local branch only.")
        }
        .confirmationDialog("Delete local branch?", isPresented: $showsDelete, titleVisibility: .visible) {
            Button("Delete local branch", role: .destructive) { store.delete(branch) }
        } message: {
            Text(verbatim: branch.name)

            Text("The remote branch is preserved. Git will refuse to delete an unmerged branch.")
        }
    }
}

struct RebaseBanner: View {
    let store: BranchStore
    let state: GitRebaseState
    @State private var showsAbort = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 3) {
                Text("Rebase in progress").font(.headline)

                if state.hasConflicts {
                    Text("Resolve conflicts in your editor, then stage the resolved files.")
                } else {
                    Text("Review staged changes before continuing the rebase.")
                }
            }

            Spacer()

            Button("Abort rebase…", role: .destructive) { showsAbort = true }
                .buttonStyle(.glass)

            Button("Continue rebase") { store.continueRebase(state) }
                .buttonStyle(.glassProminent)
                .disabled(state.hasConflicts)
        }
        .disabled(store.isBusy)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .alert("Abort rebase?", isPresented: $showsAbort) {
            Button("Cancel", role: .cancel) {}

            Button("Abort rebase", role: .destructive) { store.abortRebase(state) }
        } message: {
            Text("Git will return to the original branch state and discard conflict resolutions and other tracked changes made during the rebase.")
        }
    }
}

struct SidebarItem: View {
    let title: LocalizedStringKey
    let icon: String
    var count: Int?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 16)

                Text(title)

                Spacer(minLength: 2)

                if let count {
                    Text(count, format: .number).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
                }
            }
            .font(.callout).padding(10)
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct WorkspaceHeader: View {
    @Bindable var session: RepositorySession

    var body: some View {
        HStack {
            Picker("Workspace view", selection: $session.section) {
                ForEach(WorkspaceSection.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)

                TextField("Filter commits or files…", text: $session.search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(width: 235)
            .background(.quaternary, in: Capsule())
        }
    }
}

struct BranchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var name: String
    let isBusy: Bool
    let error: String?
    let create: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Create branch", systemImage: "arrow.triangle.branch").font(.title2.weight(.semibold))

            Text("Create and check out a local branch from the current HEAD. Push to publish it on GitHub.").foregroundStyle(.secondary)

            TextField("Branch name", text: $name).onSubmit {
                if isValid, !isBusy {
                    create()
                }
            }

            if let error {
                Text(verbatim: error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel", role: .cancel) { dismiss() }.disabled(isBusy).keyboardShortcut(.cancelAction)

                Button("Create branch", action: create).buttonStyle(.glassProminent).disabled(!isValid || isBusy).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 480)
            .interactiveDismissDisabled(isBusy)
    }

    private var isValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)

        return !trimmed.isEmpty && !trimmed.contains(where: \.isWhitespace) && !trimmed.contains("..")
    }
}

struct WorkspaceStatusBar: View {
    let store: BranchStore

    private var versionLabel: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return "GitKutulhu" }

        return "GitKutulhu \(version) (\(build))"
    }

    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)

            Text(store.isBusy ? LocalizedStringKey("Running Git…") : LocalizedStringKey("Branch management"))

            Divider().frame(height: 12)

            Label { Text(verbatim: store.branchLabel).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "arrow.triangle.branch") }

            Spacer()

            Label("Local repository", systemImage: "internaldrive")

            Text(verbatim: versionLabel)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding()
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}
