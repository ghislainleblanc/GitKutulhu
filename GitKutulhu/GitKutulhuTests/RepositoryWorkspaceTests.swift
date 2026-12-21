import Foundation
import Testing

@MainActor
final class RepositoryWorkspaceTests {
    private let suite = "GitKutulhuTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func restoreStandardizesDuplicatePathsAndFallsBackToFirstTab() throws {
        let store = try workspace(paths: ["/a", "/b", "/a/./", "/c/../b"], selected: "/missing")

        #expect(store.repositories.map(\.root.path) == ["/a", "/b"])
        #expect(store.selectedID?.path == "/a")
    }

    @Test func closingSelectedTabPrefersRightNeighborThenLeftThenNone() throws {
        let store = try workspace(paths: ["/a", "/b", "/c"], selected: "/b")
        let middle = try #require(store.selectedRepository)

        #expect(middle.root.path == "/b")

        store.close(middle)
        #expect(store.selectedID?.path == "/c")

        try store.close(#require(store.selectedRepository))
        #expect(store.selectedID?.path == "/a")

        try store.close(#require(store.selectedRepository))
        #expect(store.selectedID == nil)
        #expect(RepositoryWorkspaceStore(defaults: defaults).repositories.isEmpty)
    }

    @Test func closingBackgroundTabKeepsSelectionAndIgnoresStaleTabActions() throws {
        let store = try workspace(paths: ["/a", "/b", "/c"], selected: "/c")
        let first = try #require(store.repositories.first)

        store.close(first)
        store.select(first)
        store.close(first)

        #expect(store.selectedID?.path == "/c")

        let reopened = RepositoryWorkspaceStore(defaults: defaults)

        #expect(reopened.repositories.map(\.root.path) == ["/b", "/c"])
        #expect(reopened.selectedID?.path == "/c")
    }

    @Test func tabStateIsIndependentAndOnlySelectionSurvivesRelaunch() throws {
        let store = try workspace(paths: ["/a", "/b"], selected: "/a")
        let first = try #require(store.selectedRepository)
        let second = try #require(store.repositories.last)

        first.changes.message = "Work in progress"
        first.branches.selectedRemote = "backup"
        first.search = "bug"
        first.section = .changes

        store.select(second)
        #expect(store.selectedRepository?.changes.message == "")
        #expect(second.branches.selectedRemote.isEmpty)
        #expect(second.search.isEmpty)
        #expect(second.section == .history)

        store.select(first)
        #expect(store.selectedRepository?.changes.message == "Work in progress")
        #expect(first.branches.selectedRemote == "backup")
        #expect(first.search == "bug")
        #expect(first.section == .changes)

        store.select(second)

        let reopened = RepositoryWorkspaceStore(defaults: defaults)
        let restoredFirst = try #require(reopened.repositories.first)

        #expect(reopened.selectedID == second.id)
        #expect(restoredFirst.changes.message.isEmpty)
        #expect(restoredFirst.branches.selectedRemote.isEmpty)
        #expect(restoredFirst.search.isEmpty)
        #expect(restoredFirst.section == .history)
    }
}

private extension RepositoryWorkspaceTests {
    func workspace(paths: [String], selected: String) throws -> RepositoryWorkspaceStore {
        let data = try JSONSerialization.data(withJSONObject: ["paths": paths, "selectedPath": selected])
        defaults.set(data, forKey: "repositoryWorkspace.v1")

        return RepositoryWorkspaceStore(defaults: defaults)
    }
}
