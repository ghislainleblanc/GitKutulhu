import SwiftUI

private struct CommitMessageKeyWarning: View {
    let keyStatus: CommitMessageKeyStatus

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
    @Environment(CommitMessageSettings.self) private var settings
    @State var provider: CommitMessageProvider
    @State private var patch: String?
    @State private var generation: Task<Void, Never>?
    @State private var previewError: String?
    @State private var generationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Generate commit message", systemImage: "sparkles")
                .font(.title2.weight(.semibold))

            CommitMessageProviderPicker(title: "Provider", selection: $provider)
                .disabled(generation != nil)

            if store.stagedCount == 0 {
                if store.files.isEmpty {
                    Text("No changes to stage or commit.").foregroundStyle(.secondary)
                } else {
                    Text("Nothing is staged. Stage all changes, including files hidden by filters, or cancel and select individual files in Changes.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let patch {
                let size = Int64(patch.utf8.count).formatted(.byteCount(style: .binary))

                Text("\(provider.rawValue) will receive the staged diff below (\(size)). Check it for secrets before sending. API charges may apply.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                StagedDiffPreview(patch: patch)
                    .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 240)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            } else if previewError == nil {
                ProgressView().frame(maxWidth: .infinity)
            }

            CommitMessageKeyWarning(keyStatus: keyStatus)

            if let error = previewError ?? generationError {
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

                        generation = Task { [provider] in await generate(patch, with: provider) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(patch == nil || generation != nil || branches.isBusy || !store.canGenerateMessage(with: keyStatus))
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .task(id: provider) { [keyStatus] in await keyStatus.refresh() }
        .onChange(of: provider) { generationError = nil }
        .task(id: store.stagedCount > 0) {
            patch = nil
            previewError = nil
            generationError = nil

            guard store.stagedCount > 0 else { return }

            do {
                let preview = try await GitBranchService().stagedDiff(at: root)

                guard !Task.isCancelled else { return }

                patch = preview
            } catch {
                guard !Task.isCancelled else { return }

                previewError = error.localizedDescription
            }
        }
        .onDisappear { generation?.cancel() }
    }
}

/// Let TextKit lay out the visible portion of large patches as the user scrolls.
private struct StagedDiffPreview: NSViewRepresentable {
    let patch: String

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.drawsBackground = false
            text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.textContainerInset = NSSize(width: 8, height: 12)
        }

        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context _: Context) {
        guard let text = scroll.documentView as? NSTextView, !text.string.utf8.elementsEqual(patch.utf8) else { return }

        text.string = patch
        text.scrollToBeginningOfDocument(nil)
    }
}

private extension CommitMessageSheet {
    var keyStatus: CommitMessageKeyStatus {
        settings.keyStatus(for: provider)
    }

    func generate(_ patch: String, with provider: CommitMessageProvider) async {
        generationError = nil

        defer { generation = nil }

        do {
            try await store.generateMessage(for: patch, at: root) { diff in
                try await provider.generate(patch: diff)
            }

            dismiss()
        } catch {
            guard !Task.isCancelled else { return }

            if let failure = error as? CommitMessageError, failure == .invalidKey || failure == .keychain {
                await keyStatus.refresh()

                guard keyStatus.isAvailable else { return }
            }

            generationError = error.localizedDescription
        }
    }
}
