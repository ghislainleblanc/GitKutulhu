import SwiftUI

struct OpenAISettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("AI commit messages", systemImage: "sparkles")
                .font(.title2.weight(.semibold))

            Text("Generate editable commit messages from staged changes with OpenAI. API usage is billed separately from ChatGPT.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            OpenAIKeyEditor()
        }
        .padding(24)
        .frame(width: 480)
    }
}

private struct OpenAIKeyEditor: View {
    @Environment(OpenAIKeyStatus.self) private var keyStatus
    @State private var input = ""
    @State private var isBusy = true
    @State private var error: String?
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("OpenAI API key").font(.headline)

                Spacer()

                Link("Get an API key", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    .font(.callout)
            }

            HStack {
                SecureField(keyStatus.isAvailable ? "New API key" : "Enter API key", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .privacySensitive()

                Button(keyStatus.isAvailable ? "Replace key" : "Save key") {
                    Task { await update(.save) }
                }
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                if keyStatus.isAvailable {
                    Label("Saved in Keychain", systemImage: "checkmark.circle")

                    Spacer()

                    Button("Remove key", role: .destructive) { confirmRemoval = true }
                        .buttonStyle(.link)
                        .confirmationDialog("Remove the OpenAI API key from Keychain?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("Remove key", role: .destructive) {
                                Task { await update(.remove) }
                            }
                        }
                } else {
                    Text("Your key is saved in macOS Keychain for all repositories.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let error = error ?? keyStatus.error {
                Text(verbatim: error).font(.callout).foregroundStyle(.red)
            }
        }
        .disabled(isBusy)
        .task {
            await keyStatus.refresh()
            isBusy = false
        }
        .onDisappear { input = "" }
    }
}

private extension OpenAIKeyEditor {
    enum Action {
        case save, remove
    }

    func update(_ action: Action) async {
        isBusy = true
        error = nil

        defer { isBusy = false }

        do {
            switch action {
            case .save:
                try await OpenAIKeychain.shared.save(input)
            case .remove:
                try await OpenAIKeychain.shared.remove()
            }

            input = ""
            await keyStatus.refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
