import Foundation
import Observation

@MainActor
@Observable
final class BranchStore {
    private(set) var repository: GitRepositorySnapshot? {
        didSet { revision = UUID() }
    }

    private(set) var revision = UUID()
    private(set) var isBusy = false
    var error: String?
    var selectedRemote = ""
    private let service = GitBranchService()

    var canManageBranches: Bool {
        !isBusy && repository != nil && repository?.rebase == nil
    }

    var branchLabel: String {
        guard let repository else { return String(localized: "No repository") }

        return repository.currentBranch ?? String(localized: "Detached HEAD")
    }

    init(repository: GitRepositorySnapshot? = nil) {
        self.repository = repository
        selectedRemote = repository?.remotes.contains("origin") == true ? "origin" : repository?.remotes.first ?? ""
    }

    func load(at root: URL) async {
        guard !isBusy else { return }

        error = nil
        isBusy = true

        defer { isBusy = false }

        do {
            repository = try await service.snapshot(atRoot: root)

            if let remotes = repository?.remotes, !remotes.contains(selectedRemote) {
                selectedRemote = remotes.contains("origin") ? "origin" : remotes.first ?? ""
            }
        } catch {
            repository = nil
            self.error = error.localizedDescription
        }
    }

    func refresh() {
        perform()
    }

    func create(_ name: String) async -> Bool {
        guard !isBusy, let root = repository?.root else { return false }

        error = nil
        isBusy = true

        defer { isBusy = false }

        do {
            try await service.create(name, at: root)
            repository = try await service.snapshot(atRoot: root)

            return true
        } catch {
            self.error = error.localizedDescription
            repository = try? await service.snapshot(atRoot: root)

            return false
        }
    }

    func checkout(_ branch: GitBranch) {
        perform { root in try await self.service.checkout(branch, at: root) }
    }

    func rebase(_ plan: GitRebase) {
        guard canManageBranches else { return }

        perform { root in try await self.service.rebase(plan, at: root) }
    }

    func continueRebase(_ state: GitRebaseState) {
        perform { root in try await self.service.continueRebase(state, at: root) }
    }

    func abortRebase(_ state: GitRebaseState) {
        perform { root in try await self.service.abortRebase(state, at: root) }
    }

    func rename(_ branch: GitBranch, to name: String) {
        perform { root in try await self.service.rename(branch, to: name, at: root) }
    }

    func delete(_ branch: GitBranch) {
        perform { root in try await self.service.delete(branch, at: root) }
    }

    func fetch() {
        perform { root in try await self.service.fetch(at: root) }
    }

    func stage(_ file: GitWorkingFile?) {
        perform { root in try await self.service.stage(file, at: root) }
    }

    func unstage(_ file: GitWorkingFile?) {
        perform { root in try await self.service.unstage(file, at: root) }
    }

    func prepareReset(_ files: [GitWorkingFile]) async -> GitReset? {
        guard !isBusy, let root = repository?.root else { return nil }

        isBusy = true
        defer { isBusy = false }

        do {
            return try await service.prepareReset(files, at: root)
        } catch {
            self.error = error.localizedDescription

            return nil
        }
    }

    func reset(_ reset: GitReset) {
        perform { root in try await self.service.reset(reset, at: root) }
    }

    func commit(_ message: String) async -> Bool {
        guard !isBusy, let root = repository?.root else { return false }

        error = nil
        isBusy = true

        defer { isBusy = false }

        do {
            try await service.commit(message, at: root)
        } catch {
            self.error = error.localizedDescription
            repository = try? await service.snapshot(atRoot: root)

            return false
        }

        // A refresh failure must not imply the commit failed or invite a duplicate.
        do {
            repository = try await service.snapshot(atRoot: root)
        } catch {
            repository = nil
            self.error = String(localized: "The commit succeeded. The repository could not be refreshed.")
        }

        return true
    }

    func push() {
        guard let branch = repository?.currentBranch, !selectedRemote.isEmpty else { return }

        let remote = selectedRemote

        perform { root in try await self.service.push(branch, to: remote, at: root) }
    }
}

private extension BranchStore {
    func perform(_ operation: (@MainActor (URL) async throws -> Void)? = nil) {
        guard !isBusy, let root = repository?.root else { return }

        error = nil
        isBusy = true

        Task {
            defer { isBusy = false }

            do {
                try await operation?(root)
            } catch {
                self.error = error.localizedDescription
            }

            // Even a failed operation can update refs (for example a partial fetch).
            do {
                repository = try await service.snapshot(atRoot: root)

                if let remotes = repository?.remotes, !remotes.contains(selectedRemote) {
                    selectedRemote = remotes.contains("origin") ? "origin" : remotes.first ?? ""
                }
            } catch {
                repository = nil
                self.error = self.error ?? error.localizedDescription
            }
        }
    }
}
