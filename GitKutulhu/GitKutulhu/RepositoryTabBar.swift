import SwiftUI

struct RepositoryTabBar: View {
    let store: RepositoryWorkspaceStore

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(store.repositories) { repository in
                        RepositoryTab(store: store, repository: repository)
                            .id(repository.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityLabel("Open repositories")
            .onChange(of: store.selectedID, initial: true) { _, selection in
                if let selection {
                    proxy.scrollTo(selection)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct RepositoryTab: View {
    let store: RepositoryWorkspaceStore
    let repository: RepositorySession
    @State private var confirmsClose = false

    var isSelected: Bool {
        store.selectedID == repository.id
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { store.select(repository) } label: {
                Label {
                    Text(verbatim: repository.root.lastPathComponent).lineLimit(1)
                } icon: {
                    Image(systemName: "folder")
                }
                .padding(.leading, 10).padding(.vertical, 8)
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                if repository.changes.message.isEmpty {
                    store.close(repository)
                } else {
                    confirmsClose = true
                }
            } label: {
                Image(systemName: "xmark").font(.caption2).padding(8)
            }
            .disabled(repository.branches.isBusy)
            .help("Close repository")
            .accessibilityLabel(Text("Close repository \(repository.root.lastPathComponent)"))
        }
        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
        .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: Capsule())
        .help(Text(verbatim: repository.root.path))
        .confirmationDialog("Close repository?", isPresented: $confirmsClose, titleVisibility: .visible) {
            Button("Close repository", role: .destructive) { store.close(repository) }
        } message: {
            Text("The uncommitted message draft will be discarded. Files and staged changes are preserved.")
        }
    }
}
