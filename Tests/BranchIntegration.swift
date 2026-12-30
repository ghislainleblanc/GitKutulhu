import Foundation

@main
@MainActor
struct BranchIntegration {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GitKutulhu-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        defer { try? FileManager.default.removeItem(at: folder) }

        let remote = folder.appendingPathComponent("remote.git")
        let clone = folder.appendingPathComponent("clone")
        let peer = folder.appendingPathComponent("peer")

        try git(["init", "--bare", "--initial-branch=main", remote.path], at: folder)
        try git(["clone", remote.path, clone.path], at: folder)
        try git(["config", "user.name", "Integration Test"], at: clone)
        try git(["config", "user.email", "test@example.invalid"], at: clone)
        try "initial\n".write(to: clone.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["add", "file.txt"], at: clone)
        try git(["commit", "-m", "Initial"], at: clone)

        let service = GitBranchService()
        try git(["config", "push.followTags", "true"], at: clone)
        try git(["tag", "-a", "main", "-m", "Local tag"], at: clone)
        try git(["branch", "heads/main", "HEAD"], at: clone)

        let ambiguous = try await service.snapshot(at: clone)
        precondition(ambiguous.currentBranch == "main")

        try await service.push("main", to: "origin", at: clone)

        let remoteTags = try git(["tag", "--list"], at: remote)
        precondition(remoteTags.isEmpty)

        try git(["tag", "-d", "main"], at: clone)
        try git(["branch", "-d", "heads/main"], at: clone)

        var state = try await service.snapshot(at: clone)
        precondition(state.currentBranch == "main")
        precondition(state.branches.contains { $0.name == "main" && $0.upstream == "origin/main" })

        try await service.create("feature/real-branch", at: clone)
        try await expectFailure { try await service.push("main", to: "origin", at: clone) }
        try await service.push("feature/real-branch", to: "origin", at: clone)
        let published = try git(["show-ref", "refs/heads/feature/real-branch"], at: remote)
        precondition(published.contains("refs/heads/feature/real-branch"))

        state = try await service.snapshot(at: clone)
        let main = state.branches.first { $0.name == "main" && $0.remote == nil }!
        let feature = state.branches.first { $0.name == "feature/real-branch" && $0.remote == nil }!

        try await service.checkout(main, at: clone)
        try await service.rename(feature, to: "feature/renamed", at: clone)

        state = try await service.snapshot(at: clone)
        let renamed = state.branches.first { $0.name == "feature/renamed" && $0.remote == nil }!
        try await service.delete(renamed, at: clone)

        try await service.fetch(at: clone)
        state = try await service.snapshot(at: clone)
        let remoteBranch = state.branches.first { $0.name == "feature/real-branch" && $0.remote == "origin" }!
        try await service.checkout(remoteBranch, at: clone)

        state = try await service.snapshot(at: clone)
        precondition(state.currentBranch == "feature/real-branch")
        precondition(state.branches.contains { $0.name == "feature/real-branch" && $0.upstream == "origin/feature/real-branch" })

        for invalid in ["--force", "@{-1}", "bad..name", "HEAD", "a b"] {
            try await expectFailure { try await service.create(invalid, at: clone) }
        }
        try await expectFailure { try await service.create("main", at: clone) }

        // Dirty checkout must fail without losing the file or changing HEAD.
        try "feature\n".write(to: clone.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-am", "Feature change"], at: clone)
        try "uncommitted\n".write(to: clone.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try await expectFailure { try await service.checkout(main, at: clone) }
        let dirtyContents = try String(contentsOf: clone.appendingPathComponent("file.txt"), encoding: .utf8)
        precondition(dirtyContents == "uncommitted\n")

        // Restore only the disposable test fixture.
        try git(["restore", "file.txt"], at: clone)

        try await service.checkout(main, at: clone)
        try await expectFailure { try await service.delete(feature, at: clone) }
        try await expectFailure { try await service.delete(main, at: clone) }

        // The destination tracks a file that the current checkout ignores.
        try git(["switch", "-c", "with-env"], at: clone)
        let env = clone.appendingPathComponent(".env")
        try "incoming".write(to: env, atomically: true, encoding: .utf8)
        try git(["add", "-f", ".env"], at: clone)
        try git(["commit", "-m", "Track .env"], at: clone)
        try await service.checkout(main, at: clone)
        try ".env\n".write(to: clone.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        try "private".write(to: env, atomically: true, encoding: .utf8)

        let withEnv = try await service.snapshot(at: clone).branches.first { $0.name == "with-env" }!
        try await expectFailure { try await service.checkout(withEnv, at: clone) }
        let overwrite = GitRebase(root: state.root, source: main, target: withEnv)
        try await expectFailure { try await service.rebase(overwrite, at: state.root) }
        let preserved = try String(contentsOf: env, encoding: .utf8)
        precondition(preserved == "private")

        // Another clone advances the remote; ordinary push must reject divergence.
        try git(["clone", remote.path, peer.path], at: folder)
        try git(["config", "user.name", "Integration Test"], at: peer)
        try git(["config", "user.email", "test@example.invalid"], at: peer)
        try "peer\n".write(to: peer.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-am", "Peer change"], at: peer)
        try git(["push", "origin", "main"], at: peer)
        try await expectFailure { try await service.push("main", to: "origin", at: clone) }

        // Fetch sees additions and prunes branches deleted on the remote.
        try git(["branch", "remote-only"], at: peer)
        try git(["push", "origin", "remote-only", ":feature/real-branch"], at: peer)

        try await service.fetch(at: clone)
        state = try await service.snapshot(at: clone)
        precondition(state.branches.contains { $0.name == "remote-only" && $0.remote == "origin" })
        precondition(!state.branches.contains { $0.name == "feature/real-branch" && $0.remote != nil })

        let linked = folder.appendingPathComponent("linked")
        try git(["worktree", "add", "-b", "linked-work", linked.path], at: clone)
        let linkedState = try await service.snapshot(at: linked)
        precondition(linkedState.root.resolvingSymlinksInPath() == linked.resolvingSymlinksInPath())
        precondition(linkedState.currentBranch == "linked-work")
        let linkedBranch = linkedState.branches.first { $0.name == "linked-work" }!
        try await expectFailure { try await service.checkout(linkedBranch, at: clone) }
        try await expectFailure { try await service.delete(linkedBranch, at: clone) }

        try await verifyRebase(in: linkedState, mainWorktree: state.root)

        try git(["checkout", "--detach"], at: clone)

        state = try await service.snapshot(at: clone)
        precondition(state.currentBranch == nil)
        try await expectFailure { try await service.push("main", to: "origin", at: clone) }
        try await expectFailure { _ = try await service.snapshot(at: folder) }

        if ProcessInfo.processInfo.environment["GITKUTULHU_TEST_GITHUB"] == "1" {
            let github = folder.appendingPathComponent("github")
            try git(["init", github.path], at: folder)
            try git(["remote", "add", "origin", "https://github.com/octocat/Hello-World.git"], at: github)
            try await service.fetch(at: github)
            let githubState = try await service.snapshot(at: github)
            precondition(githubState.branches.contains { $0.remote == "origin" })
            let remoteBranch = githubState.branches.first { $0.remote == "origin" }!
            try await service.checkout(remoteBranch, at: github)
            let checkedOut = try await service.snapshot(at: github)
            precondition(checkedOut.currentBranch == remoteBranch.name)
            print("PASS: live GitHub HTTPS fetch and tracking checkout (public repository)")
        }

        print("PASS: real Git branch integration, tracking, fetch/prune, push rejection, rebase, conflict recovery, dirty-file preservation, validation, detached HEAD")
    }
}

private extension BranchIntegration {
    static func verifyRebase(in snapshot: GitRepositorySnapshot, mainWorktree: URL) async throws {
        let service = GitBranchService()
        let root = snapshot.root
        let file = root.appendingPathComponent("file.txt")
        let local = root.appendingPathComponent("local.txt")
        let remote = snapshot.branches.first { $0.ref == "refs/remotes/origin/main" }!
        let original = snapshot.currentLocalBranch!
        let stale = GitRebase(root: root, source: original, target: remote)

        try git(["config", "rebase.autoStash", "true"], at: root)
        try git(["config", "rebase.updateRefs", "true"], at: root)
        try git(["config", "core.editor", "false"], at: root)
        try git(["tag", "origin/main", "HEAD"], at: root)
        try git(["branch", "origin/main", "HEAD"], at: root)
        try "local\n".write(to: local, atomically: true, encoding: .utf8)
        try await expectFailure { try await service.rebase(stale, at: root) }
        try git(["add", "local.txt"], at: root)
        try await expectFailure { try await service.rebase(stale, at: root) }
        try git(["commit", "-m", "Local work"], at: root)
        try git(["branch", "keep-here"], at: root)
        try await expectFailure { try await service.rebase(stale, at: root) }

        let source = try await service.snapshot(atRoot: root).currentLocalBranch!
        let plan = GitRebase(root: root, source: source, target: remote)
        let same = GitRebase(root: root, source: source, target: source)
        try await expectFailure { try await service.rebase(same, at: root) }
        try await expectFailure { try await service.rebase(plan, at: mainWorktree) }
        try git(["switch", "--detach"], at: root)
        try await expectFailure { try await service.rebase(plan, at: root) }
        try git(["switch", "keep-here"], at: root)
        try await expectFailure { try await service.rebase(plan, at: root) }
        try git(["switch", source.name], at: root)

        try "dirty\n".write(to: file, atomically: true, encoding: .utf8)
        try await expectFailure { try await service.rebase(plan, at: root) }
        let dirty = try String(contentsOf: file, encoding: .utf8)
        precondition(dirty == "dirty\n")
        try git(["restore", "file.txt"], at: root)

        try await service.rebase(plan, at: root)
        let rebased = try await service.snapshot(atRoot: root)
        let parent = try git(["rev-parse", "HEAD^"], at: root)
        precondition(parent == remote.tip + "\n")
        precondition(rebased.currentBranch == source.name && rebased.rebase == nil)
        precondition(rebased.branches.first { $0.ref == "refs/heads/keep-here" }?.tip == source.tip)

        // Replay a conflicting local commit in the linked worktree only.
        try git(["switch", "-c", "conflict", original.tip], at: root)
        try "conflicting\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["commit", "-am", "Conflicting change"], at: root)
        let conflict = try await service.snapshot(atRoot: root).currentLocalBranch!
        let moved = GitRebase(root: root, source: conflict, target: original)
        try await expectFailure { try await service.rebase(moved, at: root) }
        let replay = GitRebase(root: root, source: conflict, target: rebased.currentLocalBranch!)
        try await service.rebase(replay, at: root)
        let paused = try await service.snapshot(atRoot: root).rebase!
        let unaffected = try await service.snapshot(atRoot: mainWorktree)
        precondition(paused.hasConflicts && unaffected.rebase == nil)
        try await expectFailure { try await service.continueRebase(paused, at: root) }
        try await expectFailure { try await service.abortRebase(paused, at: mainWorktree) }
        try await service.abortRebase(paused, at: root)
        let restored = try await service.snapshot(atRoot: root)
        precondition(restored.rebase == nil && restored.currentLocalBranch == conflict)

        try await service.rebase(replay, at: root)
        try await expectFailure { try await service.abortRebase(paused, at: root) }
        let reopened = GitBranchService()
        let unresolved = try await reopened.workingChanges(at: root).first { $0.conflicted }!
        try "resolved\n".write(to: file, atomically: true, encoding: .utf8)
        try await reopened.stage(unresolved, at: root)
        let resolved = try await reopened.snapshot(atRoot: root).rebase!
        precondition(!resolved.hasConflicts)
        try await expectFailure { try await reopened.commit("Wrong commit", at: root) }
        try await reopened.continueRebase(resolved, at: root)
        let finished = try await reopened.snapshot(atRoot: root)
        let message = try git(["log", "-1", "--format=%s"], at: root)
        let contents = try String(contentsOf: file, encoding: .utf8)
        precondition(finished.currentBranch == conflict.name && finished.rebase == nil)
        precondition(message == "Conflicting change\n" && contents == "resolved\n")
    }

    static func expectFailure(_ operation: () async throws -> Void) async throws {
        do {
            try await operation()
        } catch { return }

        fatalError("Expected Git operation to fail")
    }

    @discardableResult
    static func git(_ arguments: [String], at folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = folder

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(decoding: data, as: UTF8.self)

        guard process.terminationStatus == 0 else { throw GitOperationError(errorDescription: output) }

        return output
    }
}
