import SwiftUI

struct ContentView: View {
    let repositories: RepositoryWorkspaceStore
    @State private var showsCloneSheet = false

    var body: some View {
        Group {
            if let session = repositories.selectedRepository {
                VStack(spacing: 12) {
                    HStack(spacing: 16) {
                        RepositoryTabBar(store: repositories)

                        WorkspaceHeader(session: session)
                    }

                    RepositoryWorkspaceView(session: session)
                        .id(session.id)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            } else {
                ContentUnavailableView {
                    Label("No repositories open", systemImage: "folder")
                } description: {
                    Text("Open a local repository or clone one to get started.")
                } actions: {
                    Button("Open repository", action: repositories.openRepository)
                        .buttonStyle(.glassProminent)

                    Button("Clone Repository", action: showCloneSheet)
                        .buttonStyle(.glass)
                }
                .controlSize(.large)
                .disabled(repositories.isBusy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .containerBackground(for: .window) {
            Color.clear.glassEffect(.regular, in: .rect)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("Open repository", systemImage: "folder.badge.plus", action: repositories.openRepository)
                    .keyboardShortcut("o")
                    .help("Open repository")
                    .disabled(repositories.isBusy)

                Button("Clone Repository", systemImage: "square.and.arrow.down", action: showCloneSheet)
                    .help("Clone Repository")
                    .disabled(repositories.isBusy)

                if repositories.isOpening {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .sheet(isPresented: $showsCloneSheet) {
            CloneRepositorySheet(store: repositories)
        }
        .frame(minWidth: 1080, minHeight: 700)
        .task { await repositories.restore() }
        .alert("Could not open repository", isPresented: Binding(get: { repositories.error != nil }, set: {
            if !$0 {
                repositories.error = nil
            }
        })) {
            Button("OK", role: .cancel) { repositories.error = nil }
        } message: {
            Text(verbatim: repositories.error ?? "")
        }
    }
}

private extension ContentView {
    func showCloneSheet() {
        repositories.cloneError = nil
        showsCloneSheet = true
    }
}

struct RepositoryWorkspaceView: View {
    @Bindable var session: RepositorySession
    @State private var showsBranchSheet = false
    @State private var branchName = ""

    var branches: BranchStore {
        session.branches
    }

    var body: some View {
        VStack(spacing: 12) {
            if let state = branches.repository?.rebase {
                RebaseBanner(store: branches, state: state)
            }

            HStack(spacing: 12) {
                RepositorySidebar(store: branches, section: $session.section, createBranch: { showsBranchSheet = true })
                    .frame(width: 232)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))

                Group {
                    if branches.repository == nil {
                        RepositoryUnavailableView(session: session)
                    } else {
                        RepositorySectionView(session: session)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            WorkspaceStatusBar(store: branches)
                .padding(.bottom, 12)
        }
        .toolbar {
            WorkspaceToolbar(store: branches, createBranch: { showsBranchSheet = true })
        }
        .onChange(of: branches.repository?.rebase != nil) { _, rebasing in
            if rebasing {
                session.section = .changes
            }
        }
        .sheet(isPresented: $showsBranchSheet) {
            BranchSheet(name: $branchName, isBusy: branches.isBusy, error: branches.error) {
                Task {
                    if await branches.create(branchName.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        branchName = ""
                        showsBranchSheet = false
                    }
                }
            }
        }
        .alert("Git operation failed", isPresented: Binding(get: { branches.repository != nil && branches.error != nil && !showsBranchSheet }, set: {
            if !$0 {
                branches.error = nil
            }
        })) {
            Button("OK", role: .cancel) { branches.error = nil }
        } message: {
            Text(verbatim: branches.error ?? "")
        }
        .onChange(of: showsBranchSheet) { _, shown in
            if !shown {
                branchName = ""
            }
        }
    }
}

struct RepositorySectionView: View {
    let session: RepositorySession

    var body: some View {
        switch session.section {
        case .history:
            HistoryView(repository: session.branches.repository, revision: session.branches.revision, search: session.search)

        case .changes:
            ChangesView(branches: session.branches, store: session.changes, search: session.search)
        }
    }
}

struct RepositoryUnavailableView: View {
    let session: RepositorySession

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView("Repository unavailable", systemImage: "folder.badge.questionmark", description: Text("Reconnect the drive or restore the folder, then retry."))

            Text(verbatim: session.root.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)

            if session.branches.isBusy {
                ProgressView()
            } else {
                if let error = session.branches.error {
                    Text(verbatim: error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }

                Button("Retry") {
                    Task { await session.branches.load(at: session.root) }
                }
                .buttonStyle(.glassProminent)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    ContentView(repositories: RepositoryWorkspaceStore())
}
