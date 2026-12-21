import Foundation
import Testing

@MainActor
struct BranchStoreTests {
    @Test func prefersOriginEvenWhenAnotherRemoteComesFirst() {
        let store = BranchStore(repository: snapshot(remotes: ["backup", "origin"]))

        #expect(store.selectedRemote == "origin")
    }

    @Test func fallsBackToFirstConfiguredRemote() {
        let store = BranchStore(repository: snapshot(remotes: ["upstream", "backup"]))

        #expect(store.selectedRemote == "upstream")
    }

    @Test func noRemoteLeavesPushUnavailable() {
        let store = BranchStore(repository: snapshot(remotes: []))

        store.push()

        #expect(store.selectedRemote.isEmpty)
        #expect(!store.isBusy)
    }

    @Test func detachedHeadPreventsPushEvenWithARemote() {
        let store = BranchStore(repository: snapshot(branch: nil, remotes: ["origin"]))

        store.push()

        #expect(!store.isBusy)
        #expect(store.error == nil)
    }
}

private extension BranchStoreTests {
    func snapshot(branch: String? = "main", remotes: [String]) -> GitRepositorySnapshot {
        GitRepositorySnapshot(root: URL(filePath: "/fixtures/repo", directoryHint: .isDirectory),
                              currentBranch: branch, branches: [], remotes: remotes)
    }
}
