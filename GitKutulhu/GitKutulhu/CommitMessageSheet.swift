import SwiftUI

struct OpenAIKeyWarning: View {
    @Environment(OpenAIKeyStatus.self) private var keyStatus

    var body: some View {
        if let warning = keyStatus.warning {
            Label {
                Text(verbatim: warning).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.caption)
        }
    }
}

struct CommitMessageSheet: View {
    let store: ChangesStore
    let branches: BranchStore
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(OpenAIKeyStatus.self) private var keyStatus
    @State private var patch: String?
    @State private var generation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Generate commit message", systemImage: "sparkles")
                .font(.title2.weight(.semibold))

            if store.stagedCount == 0 {
                if store.files.isEmpty {
                    Text("No changes to stage or commit.").foregroundStyle(.secondary)
                } else {
                    Text("Nothing is staged. Stage all changes, including files hidden by filters, or cancel and select individual files in Changes.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let patch {
                Text("OpenAI will receive the staged diff below. Check it for secrets before sending. API charges may apply.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: patch)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 240, alignment: .topLeading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }

            OpenAIKeyWarning()

            if let error {
                Text(verbatim: error).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if store.stagedCount > 0, !store.message.isEmpty {
                Text("A successful response will replace your current draft.")
                    .foregroundStyle(.orange)
            }

            HStack {
                if generation != nil {
                    ProgressView().controlSize(.small)

                    Text("Generating message…").foregroundStyle(.secondary)
                } else if branches.isBusy {
                    ProgressView().controlSize(.small)
                }

                Spacer()

                Button("Cancel", role: .cancel) {
                    generation?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if store.stagedCount == 0 {
                    if !store.files.isEmpty {
                        Button("Stage all") { branches.stage(nil) }
                            .buttonStyle(.glassProminent)
                            .disabled(branches.isBusy || !store.canStageAll || generation != nil)
                    }
                } else {
                    Button(store.message.isEmpty ? "Generate" : "Generate and replace") {
                        guard keyStatus.isAvailable, let patch, generation == nil else { return }

                        generation = Task { await generate(patch) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(patch == nil || generation != nil || branches.isBusy || !store.canGenerateMessage(with: keyStatus))
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .task { await keyStatus.refresh() }
        .task(id: store.stagedCount > 0) {
            patch = nil
            error = nil

            guard store.stagedCount > 0 else { return }

            do {
                let preview = try await GitBranchService().stagedDiff(at: root)

                guard !Task.isCancelled else { return }

                patch = preview
            } catch {
                guard !Task.isCancelled else { return }

                self.error = error.localizedDescription
            }
        }
        .onDisappear { generation?.cancel() }
    }
}

private extension CommitMessageSheet {
    func generate(_ patch: String) async {
        error = nil

        defer { generation = nil }

        do {
            try await store.generateMessage(for: patch, at: root) { diff in
                let key = try await OpenAIKeychain.shared.read()

                return try await OpenAICommitMessage.generate(patch: diff, key: key)
            }

            dismiss()
        } catch {
            guard !Task.isCancelled else { return }

            if let failure = error as? CommitMessageError, failure == .invalidKey || failure == .keychain {
                await keyStatus.refresh()

                guard keyStatus.isAvailable else { return }
            }

            self.error = error.localizedDescription
        }
    }
}
