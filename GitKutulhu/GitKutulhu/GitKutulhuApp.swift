import SwiftUI

@main
struct GitKutulhuApp: App {
    @State private var repositories = RepositoryWorkspaceStore()
    @State private var settings = CommitMessageSettings()

    var body: some Scene {
        WindowGroup {
            ContentView(repositories: repositories)
                .environment(settings)
            #if DEBUG
                .id(repositories.resetID)
                .disabled(repositories.isResetting)
            #endif
        }
        .defaultSize(width: 1380, height: 860)
        .windowToolbarStyle(.unified(showsTitle: false))
        #if DEBUG
            .commands {
                CommandMenu("Debug") {
                    Button("Reset All Settings…", action: confirmReset)
                        .disabled(!repositories.canResetConfiguration)
                }
            }
        #endif

        Settings {
            CommitMessageSettingsView()
                .environment(settings)
            #if DEBUG
                .id(repositories.resetID)
                .disabled(repositories.isResetting)
            #endif
        }
    }
}

#if DEBUG
    private extension GitKutulhuApp {
        func confirmReset() {
            guard repositories.canResetConfiguration, let domain = Bundle.main.bundleIdentifier else { return }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Reset all GitKutulhu settings?")
            alert.informativeText = String(localized: "This closes all tabs, discards commit drafts, clears preferences and removes the OpenAI and Anthropic API keys from Keychain for both Debug and Release builds. Repository files and staged changes are preserved.")
            alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
            alert.addButton(withTitle: String(localized: "Reset All Settings")).hasDestructiveAction = true

            guard alert.runModal() == .alertSecondButtonReturn else { return }

            Task {
                do {
                    try await repositories.resetConfiguration(domain: domain) {
                        for provider in CommitMessageProvider.allCases {
                            try await provider.keychain.remove()
                        }
                    }

                    settings = CommitMessageSettings()
                } catch {
                    for provider in CommitMessageProvider.allCases {
                        await settings.keyStatus(for: provider).refresh()
                    }

                    let failure = NSAlert()
                    failure.messageText = String(localized: "Could not reset settings.")
                    failure.informativeText = error.localizedDescription
                    failure.runModal()
                }
            }
        }
    }
#endif
