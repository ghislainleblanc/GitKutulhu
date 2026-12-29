import Foundation

@main
@MainActor
struct ChangesIntegration {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GitKutulhu-changes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        defer { try? FileManager.default.removeItem(at: root) }

        try git(["init", "--initial-branch=main"], at: root)
        try git(["config", "user.name", "Changes Test"], at: root)
        try git(["config", "user.email", "changes@example.invalid"], at: root)
        try git(["config", "commit.gpgsign", "false"], at: root)

        let service = GitBranchService()
        let clean = try await service.workingChanges(at: root)
        precondition(clean.isEmpty)
        await expectNoPreview(service, at: root)

        let composer = ChangesStore()
        precondition(!composer.isWorkingTreeClean)
        await composer.reload(at: root)
        precondition(composer.isWorkingTreeClean)
        precondition(composer.canPrepareCommit && !composer.canStageAll && !composer.canCommit)

        try write(String(repeating: "é", count: 50000) + "\n", "large.txt", at: root)
        await composer.reload(at: root)
        composer.message = "Draft"
        precondition(!composer.isWorkingTreeClean)
        precondition(composer.canPrepareCommit && composer.canStageAll && !composer.canCommit)

        try await service.stage(nil, at: root)
        await composer.reload(at: root)
        precondition(!composer.isWorkingTreeClean)
        precondition(composer.canPrepareCommit && !composer.canStageAll && composer.canCommit)
        composer.message = ""
        precondition(composer.canPrepareCommit && !composer.canCommit)

        try await verifyLargePreview(service, composer: composer, at: root)
        try git(["rm", "-f", "--", "large.txt"], at: root)
        await composer.reload(at: root)
        precondition(composer.isWorkingTreeClean && composer.message == "Large change")
        precondition(composer.selectedFile == nil && composer.patch.isEmpty)

        // Paths are NUL-delimited and passed as literal arguments, including pathspec syntax.
        let paths = ["café\tline\nfile.txt", ":(glob)*.txt", "-option.txt", "[abc].txt", "space name.txt", "\u{0301}file", "file"]

        for path in paths {
            try write("first\nsecond\n", path, at: root)
        }

        try write("ignored\n", "ignored.txt", at: root)
        try write("ignored.txt\n", ".gitignore", at: root)

        var files = try await service.workingChanges(at: root)
        precondition(files.count == paths.count + 1 && !files.contains { $0.path == "ignored.txt" })
        precondition(Set(files.map(\.path)).isSuperset(of: paths))

        for path in paths {
            let file = files.first { $0.path == path }!
            let diff = try await service.workingDiff(for: file, at: root)
            precondition(diff.contains("+first\n+second"))
            try await service.stage(file, at: root)
        }

        files = try await service.workingChanges(at: root)
        precondition(files.filter(\.staged).count == paths.count)

        let staged = files.first { $0.path == paths[0] }!
        try write("changed after staging\n", paths[0], at: root)

        let firstPreview = try await service.stagedDiff(at: root)
        precondition(firstPreview.contains(":(glob)*.txt") && firstPreview.contains("+first"))
        precondition(!firstPreview.contains("changed after staging") && !firstPreview.contains("ignored.txt"))

        // Unstage on an unborn branch, preserving newer working-copy content.
        try await service.unstage(staged, at: root)
        try check(try String(contentsOf: root.appendingPathComponent(paths[0]), encoding: .utf8) == "changed after staging\n")
        files = try await service.workingChanges(at: root)
        precondition(!files.contains { $0.path == paths[0] && $0.staged })

        try await service.unstage(nil, at: root)
        await composer.reload(at: root)
        precondition(!composer.canUnstageAll && composer.files.allSatisfy { !$0.staged && !$0.canReset })
        try check(try String(contentsOf: root.appendingPathComponent(paths[1]), encoding: .utf8) == "first\nsecond\n")

        try await service.stage(nil, at: root)
        try await service.commit("Initial commit\n\nBody with $(literal) and `text`", at: root)

        let initial = try git(["log", "-1", "--format=%B"], at: root)
        precondition(initial.contains("Body with $(literal) and `text`"))

        let afterInitial = try await service.workingChanges(at: root)
        precondition(afterInitial.isEmpty)

        try await verifyReset(service, paths: paths, at: root)

        let path = "space name.txt"
        try write("staged\nsecond\n", path, at: root)
        files = try await service.workingChanges(at: root)
        try await service.stage(files.first { $0.path == path }!, at: root)
        try write("unstaged\nsecond\n", path, at: root)
        files = try await service.workingChanges(at: root)

        let sides = files.filter { $0.path == path }
        precondition(sides.count == 2 && Set(sides.map(\.staged)) == [true, false])

        let indexDiff = try await service.workingDiff(for: sides.first { $0.staged }!, at: root)
        let workDiff = try await service.workingDiff(for: sides.first { !$0.staged }!, at: root)
        precondition(indexDiff.contains("+staged") && !indexDiff.contains("+unstaged"))
        precondition(workDiff.contains("-staged") && workDiff.contains("+unstaged"))

        let preview = try await service.stagedDiff(at: root)
        precondition(preview.contains("+staged") && !preview.contains("+unstaged"))
        try await verifyGeneration(preview, at: root)

        let diffStore = ChangesStore()
        await diffStore.reload(at: root)
        diffStore.selectedID = sides.first { $0.staged }!.id
        await diffStore.loadDiff()
        precondition(diffStore.diff.lines.contains("+staged"))
        precondition(diffStore.diff.rows.contains { $0.after == "staged" })

        let rows = GitDiffRow.split(indexDiff)
        precondition(rows.contains { $0.before == "first" && $0.after == "staged" && $0.oldLine == 1 && $0.newLine == 1 })
        precondition(rows.contains { $0.before == "second" && $0.after == "second" && !$0.changed && $0.newLine == 2 })
        try await service.commit("Only the index", at: root)
        try check(try git(["show", "HEAD:" + path], at: root) == "staged\nsecond\n")
        try check(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) == "unstaged\nsecond\n")
        files = try await service.workingChanges(at: root)
        try await service.stage(files.first { $0.path == path }!, at: root)
        files = try await service.workingChanges(at: root)
        try await service.unstage(files.first { $0.path == path }!, at: root)
        try check(try git(["diff", "--cached"], at: root).isEmpty)

        // Deletion, renames represented as delete/add, and binary changes.
        try FileManager.default.removeItem(at: root.appendingPathComponent(paths[0]))
        try FileManager.default.moveItem(at: root.appendingPathComponent("-option.txt"), to: root.appendingPathComponent("renamed.txt"))
        try Data([0, 1, 0, 2]).write(to: root.appendingPathComponent("binary.dat"))
        files = try await service.workingChanges(at: root)
        precondition(files.contains { $0.path == paths[0] && $0.status == "D" })

        let binary = files.first { $0.path == "binary.dat" }!
        let binaryDiff = try await service.workingDiff(for: binary, at: root)
        precondition(binaryDiff.contains("Binary files"))
        try await service.stage(nil, at: root)
        files = try await service.workingChanges(at: root)
        precondition(files.allSatisfy(\.staged))
        precondition(files.contains { $0.path == "-option.txt" && $0.status == "D" })
        precondition(files.contains { $0.path == "renamed.txt" && $0.status == "A" })

        let binaryPreview = try await service.stagedDiff(at: root)
        precondition(binaryPreview.contains("Binary files") && binaryPreview.contains("renamed.txt"))

        // Hook rejection surfaces Git's message and retains index and draft.
        try write("#!/bin/sh\necho 'Commit rejected by test hook' >&2\nexit 1\n", ".git/hooks/pre-commit", at: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(".git/hooks/pre-commit").path)

        do {
            try await service.commit("Rejected", at: root)
            preconditionFailure("Hook must reject commit")
        } catch {
            precondition(error.localizedDescription.contains("Commit rejected by test hook"))
        }

        let afterFailure = try await service.workingChanges(at: root)
        precondition(afterFailure == files)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".git/hooks/pre-commit"))
        try await service.commit("Changes", at: root)

        // Stage just the deleted file, even when a directory now occupies its path.
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: false)
        try write("local", path + "/private", at: root)

        let deletion = try await service.workingChanges(at: root).first { $0.path == path && $0.status == "D" }!

        do {
            _ = try await service.prepareReset([deletion], at: root)
            preconditionFailure("Reset must not replace a directory with a tracked file")
        } catch is GitOperationError {}

        try check(try String(contentsOf: root.appendingPathComponent(path + "/private"), encoding: .utf8) == "local")
        try await service.stage(deletion, at: root)

        let stagedPaths = try git(["diff", "--cached", "--name-only", "-z"], at: root)
        precondition(stagedPaths == path + "\0")
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        try git(["restore", "--source=HEAD", "--staged", "--worktree", "--", path], at: root)

        // A successful status can also produce a warning on stderr.
        let ignore = root.appendingPathComponent(".gitignore")
        try FileManager.default.removeItem(at: ignore)
        try FileManager.default.createSymbolicLink(atPath: ignore.path, withDestinationPath: "ignored.txt")
        let warned = try await service.workingChanges(at: root)
        precondition(warned.contains { $0.path == ".gitignore" && !$0.staged })
        precondition(!warned.contains { $0.staged || $0.path.contains("warning") })
        try FileManager.default.removeItem(at: ignore)
        try git(["restore", ".gitignore"], at: root)

        // A slow post-commit hook cannot turn an already created commit into a retry.
        try write("staged", "timeout.txt", at: root)
        try await service.stage(nil, at: root)

        let hook = root.appendingPathComponent(".git/hooks/post-commit")
        try write("#!/bin/sh\nsleep 5\n", ".git/hooks/post-commit", at: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        let shortDeadline = GitBranchService(timeout: 1)
        let start = ContinuousClock.now
        try await shortDeadline.commit("Commit before hook timeout", at: root)
        precondition(start.duration(to: .now) < .seconds(4))
        try check(try git(["log", "-1", "--format=%s"], at: root) == "Commit before hook timeout\n")
        try FileManager.default.removeItem(at: hook)

        // Real conflict status is explicit, with no fabricated staged entry.
        try write("base\n", "conflict.txt", at: root)
        try await service.stage(nil, at: root)
        try await service.commit("Conflict base", at: root)
        try git(["switch", "-c", "other"], at: root)
        try write("other\n", "conflict.txt", at: root)
        try await service.stage(nil, at: root)
        try await service.commit("Other", at: root)
        try git(["switch", "main"], at: root)
        try write("main\n", "conflict.txt", at: root)
        try await service.stage(nil, at: root)
        try await service.commit("Main", at: root)

        do {
            try git(["merge", "other"], at: root)
            preconditionFailure("Expected conflict")
        } catch {}

        files = try await service.workingChanges(at: root)
        precondition(files.count == 1 && files[0].conflicted && !files[0].staged)
        precondition(!files[0].canReset)

        do {
            try await service.unstage(nil, at: root)
            preconditionFailure("Unstage all must not clear conflicts")
        } catch is GitOperationError {}

        do {
            _ = try await service.prepareReset(files, at: root)
            preconditionFailure("Reset must not discard conflict resolutions")
        } catch is GitOperationError {}

        await expectNoPreview(service, at: root)

        // Simulate a merge starting after the last UI refresh.
        for bulkStage in [true, false] {
            do {
                if bulkStage {
                    try await service.stage(nil, at: root)
                } else {
                    try await service.commit("Unresolved", at: root)
                }

                preconditionFailure("Unmerged entries must block bulk operations")
            } catch let error as GitOperationError {
                precondition(error.localizedDescription == String(localized: "Resolve conflicts in your editor, then stage the resolved files."))
            }
        }

        let store = ChangesStore()
        await store.reload(at: root)
        precondition(store.hasConflicts && store.stagedCount == 0 && !store.isLoading)
        precondition(!store.canPrepareCommit && !store.canStageAll && !store.canCommit)
        store.message = "Keep draft"
        await store.reload(at: root)
        precondition(store.message == "Keep draft")
        await store.reload(at: nil)
        precondition(!store.isWorkingTreeClean)
        precondition(store.files.isEmpty && store.patch.isEmpty && store.message.isEmpty && store.selectedID == nil)
        await store.reload(at: root.appendingPathComponent("missing"))
        precondition(store.error != nil && !store.isLoading && !store.isWorkingTreeClean)

        try write("resolved\n", "conflict.txt", at: root)
        try await service.stage(files[0], at: root)
        let resolved = try await service.workingChanges(at: root)
        precondition(resolved.allSatisfy { $0.staged && !$0.conflicted })

        print("Changes integration checks passed")
    }
}

private extension ChangesIntegration {
    static func verifyReset(_ service: GitBranchService, paths: [String], at root: URL) async throws {
        let store = ChangesStore()
        let literal = paths[1]
        let deleted = paths[0]
        let untracked = "keep.txt"
        let head = try git(["rev-parse", "HEAD"], at: root)

        try write("index\n", literal, at: root)
        try await service.stage(nil, at: root)
        try write("working\n", literal, at: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent(deleted))
        try write("keep\n", untracked, at: root)
        await store.reload(at: root)
        store.message = "Keep draft"
        precondition(store.canUnstageAll && store.files.filter(\.canReset).count == 2)

        let edit = store.files.first { $0.path == literal && !$0.staged }!
        let stale = try await service.prepareReset([edit], at: root)
        try write("new edit\n", literal, at: root)

        do {
            try await service.reset(stale, at: root)
            preconditionFailure("A confirmation must not discard a later edit")
        } catch is GitOperationError {}

        try check(try String(contentsOf: root.appendingPathComponent(literal), encoding: .utf8) == "new edit\n")

        let single = try await service.prepareReset([edit], at: root)
        try await service.reset(single, at: root)
        try check(try String(contentsOf: root.appendingPathComponent(literal), encoding: .utf8) == "index\n")
        try check(try git(["show", ":" + literal], at: root) == "index\n")
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent(deleted).path))

        try await service.stage(nil, at: root)
        try write("newer\n", literal, at: root)
        try await service.unstage(nil, at: root)
        await store.reload(at: root)
        precondition(!store.canUnstageAll && store.message == "Keep draft")
        try check(try git(["diff", "--cached"], at: root).isEmpty)
        try check(try String(contentsOf: root.appendingPathComponent(literal), encoding: .utf8) == "newer\n")

        let bulk = try await service.prepareReset(store.files.filter(\.canReset), at: root)
        try write("later\n", paths[2], at: root)
        try await service.reset(bulk, at: root)

        for path in [deleted, literal] {
            try check(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) == git(["show", "HEAD:" + path], at: root))
        }

        try check(try String(contentsOf: root.appendingPathComponent(paths[2]), encoding: .utf8) == "later\n")
        try check(try String(contentsOf: root.appendingPathComponent(untracked), encoding: .utf8) == "keep\n")
        try check(try git(["rev-parse", "HEAD"], at: root) == head)
        try FileManager.default.removeItem(at: root.appendingPathComponent(untracked))
        try git(["restore", "--", paths[2]], at: root)
    }

    static func verifyLargePreview(_ service: GitBranchService, composer: ChangesStore, at root: URL) async throws {
        let initial = try await service.stagedDiff(at: root)
        let limit = GitBranchService.stagedDiffByteLimit
        precondition(initial.utf8.count > 64 * 1024 && limit == 1024 * 1024)

        // Keep the line count fixed so the hunk header stays the same size.
        let prefix = String(repeating: "é", count: 50000) + String(repeating: "a", count: limit - initial.utf8.count - 1)
        try write(prefix + "X\n", "large.txt", at: root)
        try await service.stage(nil, at: root)
        try write("unstaged text\n", "large.txt", at: root)

        let preview = try await service.stagedDiff(at: root)
        precondition(preview.utf8.count == limit && preview.hasSuffix("+" + prefix + "X\n"))

        try await composer.generateMessage(for: preview, at: root) { patch in
            precondition(patch.utf8.elementsEqual(preview.utf8))

            return "Large change"
        }

        precondition(composer.message == "Large change")

        // A change at the very end must invalidate an in-flight response.
        do {
            try await composer.generateMessage(for: preview, at: root) { _ in
                try write(prefix + "Y\n", "large.txt", at: root)
                try await service.stage(nil, at: root)

                return "Outdated"
            }
            preconditionFailure("A changed tail must invalidate the draft")
        } catch CommitMessageError.stale {}

        precondition(composer.message == "Large change")

        // One byte over the limit must not produce a partial prompt.
        try write(prefix + "XY\n", "large.txt", at: root)
        try await service.stage(nil, at: root)
        await expectNoPreview(service, at: root)
    }

    static func expectNoPreview(_ service: GitBranchService, at root: URL) async {
        do {
            _ = try await service.stagedDiff(at: root)
            preconditionFailure("Expected the staged preview to be unavailable")
        } catch {
            precondition(error is GitOperationError)
        }
    }

    static func verifyKeyAvailability(for store: ChangesStore) async {
        let suite = "GitKutulhuChanges.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CommitMessageSettings(defaults: defaults)
        let openAI = settings.keyStatus(for: .openAI)
        let key = settings.keyStatus(for: .anthropic)
        precondition(settings.defaultProvider == .openAI)
        precondition(!store.canGenerateMessage(with: key) && key.warning == nil)

        // A missing default key must not block the preview or the other provider.
        await openAI.refresh { false }
        precondition(store.canPrepareCommit && !store.canGenerateMessage(with: openAI) && store.canCommit)

        await key.refresh { true }
        precondition(store.canGenerateMessage(with: key) && key.warning == nil)
        precondition(CommitMessageSettings(defaults: defaults).defaultProvider == .openAI)

        // Independent selections must keep the right status even when checks finish out of order.
        await openAI.refresh {
            await key.refresh { false }

            return true
        }

        precondition(store.canGenerateMessage(with: openAI) && openAI.warning == nil)
        precondition(!store.canGenerateMessage(with: key) && key.warning?.contains("Anthropic") == true)

        settings.defaultProvider = .anthropic
        precondition(CommitMessageSettings(defaults: defaults).defaultProvider == .anthropic)
        precondition(settings.keyStatus(for: settings.defaultProvider) === key)
        precondition(store.canGenerateMessage(with: openAI))

        await key.refresh { true }
        precondition(store.canGenerateMessage(with: key))

        // Removing the key in Settings must win over an older availability check.
        await key.refresh {
            await key.refresh { false }

            return true
        }

        precondition(!store.canGenerateMessage(with: key) && key.warning != nil)
        precondition(store.canCommit && store.message == "Keep draft")

        await key.refresh { throw CommitMessageError.keychain }
        precondition(!store.canGenerateMessage(with: key) && key.warning == CommitMessageError.keychain.localizedDescription)
    }

    static func verifyGeneration(_ preview: String, at root: URL) async throws {
        let store = ChangesStore()
        await store.reload(at: root)
        store.message = "Keep draft"

        await verifyKeyAvailability(for: store)

        do {
            try await store.generateMessage(for: "outdated preview", at: root) { _ in
                preconditionFailure("Do not send stale previews")
            }
            preconditionFailure("Expected the stale preview to be rejected")
        } catch CommitMessageError.stale {}

        let cancelled = Task {
            try await store.generateMessage(for: preview, at: root) { _ in
                withUnsafeCurrentTask { $0?.cancel() }

                return "Late response"
            }
        }

        do {
            try await cancelled.value
            preconditionFailure("A cancelled response must not change the draft")
        } catch is CancellationError {}

        precondition(store.message == "Keep draft")

        do {
            try await store.generateMessage(for: preview, at: root) { _ in throw CommitMessageError.limit }
            preconditionFailure("Expected generation to fail")
        } catch CommitMessageError.limit {}

        precondition(store.message == "Keep draft")

        do {
            try await store.generateMessage(for: preview, at: root) { _ in
                store.message = "Newer draft"

                return "Obsolete"
            }
            preconditionFailure("A newer draft must win")
        } catch CommitMessageError.stale {}

        precondition(store.message == "Newer draft")

        do {
            try await store.generateMessage(for: preview, at: root) { _ in
                try write("other", "other.txt", at: root)
                try git(["add", "--", "other.txt"], at: root)

                return "Obsolete"
            }
            preconditionFailure("Expected a changed index to invalidate the response")
        } catch CommitMessageError.stale {}

        precondition(store.message == "Newer draft")
        try git(["rm", "-f", "--", "other.txt"], at: root)

        try await store.generateMessage(for: preview, at: root) { patch in
            precondition(patch == preview)

            return "Generated subject"
        }

        precondition(store.message == "Generated subject")
    }

    static func check(_ condition: @autoclosure () throws -> Bool) rethrows {
        let result = try condition()
        precondition(result)
    }

    static func write(_ text: String, _ path: String, at root: URL) throws {
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    @discardableResult
    static func git(_ arguments: [String], at root: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = root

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
