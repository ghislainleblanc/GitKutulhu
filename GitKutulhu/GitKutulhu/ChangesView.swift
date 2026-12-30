import SwiftUI

struct ChangesView: View {
    let branches: BranchStore
    @Bindable var store: ChangesStore
    let search: String
    @State private var split = true

    var body: some View {
        Group {
            if branches.repository == nil {
                ContentUnavailableView("No repository", systemImage: "folder", description: Text("Open a repository to view and commit changes."))
            } else if branches.repository?.root != store.repositoryRoot || store.isLoading {
                ProgressView("Loading changed files…")
            } else if store.isWorkingTreeClean {
                if branches.repository?.rebase != nil {
                    ContentUnavailableView("Working tree clean", systemImage: "checkmark.circle")
                } else {
                    CleanWorkingTreeView(message: $store.message)
                        .disabled(branches.isBusy)
                }
            } else if store.files.isEmpty, let error = store.error {
                ContentUnavailableView("Working changes", systemImage: "exclamationmark.triangle", description: Text(verbatim: error))
                    .textSelection(.enabled)
            } else {
                HSplitView {
                    VStack(alignment: .leading, spacing: 0) {
                        FileChangeList(branches: branches, store: store, search: search)

                        if branches.repository?.rebase == nil {
                            Divider()

                            CommitComposer(store: store, branches: branches)
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)

                    VStack(spacing: 0) {
                        if let file = store.selectedFile {
                            HStack {
                                Image(systemName: "doc.text").foregroundStyle(.secondary)

                                VStack(alignment: .leading) {
                                    Text(verbatim: file.path).font(.callout.weight(.medium))

                                    Text(file.staged ? "Staged changes" : "Unstaged changes").font(.caption).foregroundStyle(.secondary)
                                }

                                Spacer()

                                if store.isLoadingDiff {
                                    ProgressView().controlSize(.small)
                                }

                                Picker("Diff layout", selection: $split) {
                                    Text("Split").tag(true)

                                    Text("Unified").tag(false)
                                }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
                            }.padding(16)

                            Divider()

                            if let error = store.diffError {
                                Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled).padding()
                            } else if store.patch.isEmpty {
                                ContentUnavailableView("No text diff", systemImage: "doc", description: Text("This change has no text patch to display."))
                            } else {
                                DiffViewer(diff: store.diff, split: split)
                            }
                        } else {
                            ContentUnavailableView("Select a changed file", systemImage: "doc.text.magnifyingglass")
                        }
                    }.frame(minWidth: 400, maxHeight: .infinity)
                }
            }
        }
        .disabled(branches.repository?.root != store.repositoryRoot)
        .task(id: branches.revision) {
            repeat {
                if !branches.isBusy {
                    await store.reload(at: branches.repository?.root)
                }

                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
            } while !Task.isCancelled
        }
        .task(id: store.selectedID) { await store.loadDiff() }
    }
}

private struct CleanWorkingTreeView: View {
    @Binding var message: String
    @State private var isDrafting = false
    @FocusState private var isFocused: Bool

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Working tree clean")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.green)
            }
        } description: {
            Text("No changes to stage or commit.")
        } actions: {
            if isDrafting || !message.isEmpty {
                TextField("Commit summary…", text: $message, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3 ... 5)
                    .frame(width: 340)
                    .focused($isFocused)
                    .task {
                        guard isDrafting else { return }

                        // Wait for the new field to join the window's focus chain.
                        await Task.yield()
                        isFocused = true
                    }
                    .onChange(of: isFocused) { isDrafting = isFocused }
            } else {
                Button("Draft commit message", systemImage: "square.and.pencil") { isDrafting = true }
                    .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FileChangeList: View {
    let branches: BranchStore
    let store: ChangesStore
    let search: String
    @State private var pendingReset: GitReset?

    var body: some View {
        HStack {
            Text("Working changes").font(.headline)

            Spacer()

            Button("Reset all") { requestReset(store.files.filter(\.canReset)) }
                .buttonStyle(.borderless).font(.caption)
                .disabled(branches.isBusy || !store.canPrepareCommit || !store.files.contains(where: \.canReset))
                .help("Reset all unstaged changes to tracked files")
        }
        .padding(16)
        .alert("Reset unstaged changes?", isPresented: Binding(get: { pendingReset != nil }, set: {
            if !$0 {
                pendingReset = nil
            }
        }), presenting: pendingReset) { reset in
            Button("Cancel", role: .cancel) {}

            Button("Reset", role: .destructive) { branches.reset(reset) }
        } message: { reset in
            if reset.files.count == 1, let file = reset.files.first {
                Text("Unstaged changes to “\(file.path)” will be permanently discarded. Staged changes will be kept.")
            } else {
                Text("Unstaged changes to \(reset.files.count.formatted()) tracked files will be permanently discarded, including files hidden by filters. Staged changes and untracked files will be kept.")
            }
        }

        Divider()

        if let error = store.error {
            Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled).padding()
        }

        if store.hasConflicts, branches.repository?.rebase == nil {
            Text("Resolve conflicts in your editor, then stage the resolved files.")
                .font(.caption).foregroundStyle(.orange).padding()
        }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach([false, true], id: \.self) { staged in
                    HStack {
                        Text(staged ? "Staged changes" : "Unstaged changes")
                            .fontWeight(.semibold).foregroundStyle(.secondary)

                        Spacer()

                        if staged {
                            Button("Unstage all") { branches.unstage(nil) }
                                .disabled(branches.isBusy || !store.canUnstageAll)
                        } else {
                            Button("Stage all") { branches.stage(nil) }
                                .disabled(branches.isBusy || !store.canStageAll)
                        }
                    }
                    .buttonStyle(.borderless).font(.caption).padding(8)

                    ForEach(store.files.filter { $0.staged == staged && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)) }) { file in
                        FileChangeRow(file: file, selected: store.selectedID == file.id,
                                      disabled: branches.isBusy || store.isLoading || store.error != nil,
                                      hasConflicts: store.hasConflicts,
                                      select: { store.selectedID = file.id },
                                      toggle: {
                                          if file.staged {
                                              branches.unstage(file)
                                          } else {
                                              branches.stage(file)
                                          }
                                      },
                                      reset: { requestReset([file]) })
                    }
                }
            }.padding(8)
        }
    }
}

private extension FileChangeList {
    func requestReset(_ files: [GitWorkingFile]) {
        Task { pendingReset = await branches.prepareReset(files) }
    }
}

private struct FileChangeRow: View {
    let file: GitWorkingFile
    let selected: Bool
    let disabled: Bool
    let hasConflicts: Bool
    let select: () -> Void
    let toggle: () -> Void
    let reset: () -> Void

    var toggleDisabled: Bool {
        disabled || (file.staged && hasConflicts)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) { Image(systemName: file.staged ? "checkmark.square.fill" : "square").foregroundStyle(file.staged ? Color.accentColor : .secondary) }
                .buttonStyle(.plain).disabled(toggleDisabled)
                .help(file.staged ? "Unstage file" : "Stage file").accessibilityLabel(file.staged ? "Unstage file" : "Stage file")

            Button(action: select) {
                Text(verbatim: file.path).font(.callout).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)

            Text(verbatim: file.status).font(.caption2.bold()).foregroundStyle(file.conflicted ? .orange : Color.accentColor)

            if file.canReset {
                Button("Reset file", systemImage: "arrow.uturn.backward", action: reset)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Reset file")
                    .disabled(disabled || hasConflicts)
            }
        }
        .contextMenu {
            Button(file.staged ? "Unstage file" : "Stage file", action: toggle)
                .disabled(toggleDisabled)

            if file.canReset {
                Button("Reset file", role: .destructive, action: reset)
                    .disabled(disabled || hasConflicts)
            }
        }
        .padding(10).background(selected ? Color.accentColor.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct CommitComposer: View {
    @Bindable var store: ChangesStore
    let branches: BranchStore
    @Environment(CommitMessageSettings.self) private var settings
    @State private var showsGenerator = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Commit").font(.headline)

                Spacer()

                Text(store.stagedCount, format: .number).foregroundStyle(Color.accentColor)

                Text("staged").foregroundStyle(.secondary)
            }.font(.caption)

            TextField("Commit summary…", text: $store.message, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3 ... 5)
                .disabled(branches.isBusy)

            Button("Generate with AI…", systemImage: "sparkles") { showsGenerator = true }
                .buttonStyle(.glass)
                .disabled(branches.isBusy || !store.canPrepareCommit)
                .help("Choose an AI provider and preview staged changes before generating a commit message.")
                .sheet(isPresented: $showsGenerator) {
                    if let root = store.repositoryRoot {
                        CommitMessageSheet(store: store, branches: branches, root: root, provider: settings.defaultProvider)
                    }
                }

            Button {
                let message = store.message

                Task {
                    if await branches.commit(message) {
                        store.message = ""
                        await store.reload(at: branches.repository?.root)
                    }
                }
            } label: {
                Label("Commit staged changes", systemImage: "checkmark").frame(maxWidth: .infinity).padding(.vertical, 5)
            }.buttonStyle(.glassProminent)
                .disabled(branches.isBusy || !store.canCommit)

            Text("Commits include staged changes only and remain local until pushed.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(16)
    }
}

struct DiffViewer: View {
    let diff: GitDiff
    let split: Bool

    var body: some View {
        Group {
            if split {
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        DiffColumn(rows: diff.rows, before: true)

                        Divider()

                        DiffColumn(rows: diff.rows, before: false)
                    }
                }
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Text("Unified diff").font(.caption).foregroundStyle(.secondary).padding(12)

                        ForEach(diff.lines.indices, id: \.self) { index in
                            let line = diff.lines[index]

                            DiffCell(text: line, number: nil, color: line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .clear)
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct DiffColumn: View {
    let rows: [GitDiffRow]
    let before: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(before ? "Before" : "After").font(.caption).foregroundStyle(.secondary).padding(12)

            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]

                        DiffCell(text: before ? row.before : row.after,
                                 number: before ? row.oldLine : row.newLine,
                                 color: row.changed ? (before ? .red : .green) : .clear)
                    }
                }
            }
        }
    }
}

private struct DiffCell: View {
    let text: String?
    let number: Int?
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: number?.formatted() ?? "").foregroundStyle(.secondary).frame(width: 45, alignment: .trailing)

            Text(verbatim: text ?? "").fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 12)
        }
        .font(.system(size: 12, design: .monospaced)).frame(minWidth: 340, maxWidth: .infinity, alignment: .leading).frame(height: 26).padding(.horizontal, 8)
        .background(text == nil ? .clear : color.opacity(0.13))
    }
}
