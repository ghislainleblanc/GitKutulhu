import SwiftUI

@main
struct GitKutulhuApp: App {
    @State private var repositories = RepositoryWorkspaceStore()
    @State private var keyStatus = OpenAIKeyStatus()

    var body: some Scene {
        WindowGroup {
            ContentView(repositories: repositories)
                .environment(keyStatus)
        }
        .defaultSize(width: 1380, height: 860)
        .windowToolbarStyle(.unified(showsTitle: false))

        Settings {
            OpenAISettingsView()
                .environment(keyStatus)
        }
    }
}
