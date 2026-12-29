import SwiftUI

struct CommitMessageSettingsView: View {
    @Environment(CommitMessageSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        VStack(alignment: .leading, spacing: 16) {
            Label("AI commit messages", systemImage: "sparkles")
                .font(.title2.weight(.semibold))

            Text("Generate editable commit messages from staged changes. API usage is billed separately from chat subscriptions.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            CommitMessageProviderPicker(title: "Default provider", selection: $settings.defaultProvider)

            CommitMessageKeyEditor(keyStatus: settings.keyStatus(for: settings.defaultProvider))
                .id(settings.defaultProvider)
        }
        .padding(24)
        .frame(width: 480)
    }
}

struct CommitMessageProviderPicker: View {
    let title: LocalizedStringKey
    @Binding var selection: CommitMessageProvider

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(CommitMessageProvider.allCases, id: \.self) { provider in
                Text(verbatim: provider.rawValue).tag(provider)
            }
        }
        .pickerStyle(.segmented)
    }
}

private struct CommitMessageKeyEditor: View {
    let keyStatus: CommitMessageKeyStatus
    @State private var input = ""
    @State private var isBusy = true
    @State private var error: String?
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(provider.rawValue) API key").font(.headline)

                Spacer()

                Link("Get an API key", destination: provider.apiKeyURL)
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
                        .confirmationDialog("Remove the \(provider.rawValue) API key from Keychain?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("Remove key", role: .destructive) {
                                Task { await update(.remove) }
                            }
                        }
                } else {
                    Text("Each provider uses a separate Keychain entry for all repositories.")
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

private extension CommitMessageKeyEditor {
    var provider: CommitMessageProvider {
        keyStatus.provider
    }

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
                try await provider.keychain.save(input)
            case .remove:
                try await provider.keychain.remove()
            }

            input = ""
            await keyStatus.refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
