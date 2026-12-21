import Foundation

nonisolated struct GitBranch: Identifiable, Sendable, Equatable {
    let name: String
    let ref: String
    let upstream: String
    let remote: String?

    var id: String {
        ref
    }
}

nonisolated struct GitRepositorySnapshot: Sendable {
    let root: URL
    let currentBranch: String?
    let branches: [GitBranch]
    let remotes: [String]
}

nonisolated struct GitOperationError: LocalizedError {
    let errorDescription: String?
}

/// Runs Git away from the main actor. Arguments never pass through a shell.
actor GitBranchService {
    func clone(_ source: String, to destination: URL) throws -> GitRepositorySnapshot {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !source.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Enter a repository URL."))
        }

        // Reject even empty existing folders so a clone never reuses user files.
        guard !FileManager.default.fileExists(atPath: destination.path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil
        else {
            throw GitOperationError(errorDescription: String(localized: "The destination already exists. Choose a different folder name."))
        }

        try run(["clone", "--", source, destination.path], at: destination.deletingLastPathComponent())

        return try snapshot(at: destination)
    }

    func snapshot(at folder: URL) throws -> GitRepositorySnapshot {
        let rootPath = try run(["rev-parse", "--show-toplevel"], at: folder)
        // Use the same root identity on open and after mutations, including /private/tmp aliases.
        let root = URL(fileURLWithPath: rootPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL

        let current = try run(["symbolic-ref", "--quiet", "--short", "HEAD"], at: root, allowedStatuses: [0, 1])
        let remotes = try run(["remote"], at: root).components(separatedBy: "\n").filter { !$0.isEmpty }
        let output = try run(["for-each-ref", "--sort=refname", "--format=%(refname)%09%(upstream:short)%09%(symref)", "refs/heads/", "refs/remotes/"], at: root)

        let branches = output.split(separator: "\n").compactMap { line -> GitBranch? in
            let fields = line.components(separatedBy: "\t")

            guard fields.count == 3, fields[2].isEmpty else { return nil }

            let ref = fields[0]

            if ref.hasPrefix("refs/heads/") {
                return GitBranch(name: String(ref.dropFirst("refs/heads/".count)), ref: ref, upstream: fields[1], remote: nil)
            }

            let short = String(ref.dropFirst("refs/remotes/".count))

            guard let remote = remotes.sorted(by: { $0.count > $1.count }).first(where: { short.hasPrefix($0 + "/") }) else { return nil }

            return GitBranch(name: String(short.dropFirst(remote.count + 1)), ref: ref, upstream: "", remote: remote)
        }

        return GitRepositorySnapshot(root: root, currentBranch: current.isEmpty ? nil : current, branches: branches, remotes: remotes)
    }

    func history(at root: URL, skip: Int) throws -> [GitCommit] {
        let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"], at: root, allowedStatuses: [0, 1])
        var arguments = ["log", "--all", "--topo-order", "--max-count=201", "--skip=\(skip)", "--no-show-signature", "--decorate=short", "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%B%x00%D", "-z"]
        if !head.isEmpty {
            arguments.append("HEAD")
        }
        arguments.append("--")
        let output = try run(arguments, at: root)
        let fields = output.components(separatedBy: "\0")
        return stride(from: 0, to: fields.count - 1, by: 8).compactMap { index in
            guard index + 7 < fields.count, let timestamp = Double(fields[index + 4]) else { return nil }
            return GitCommit(id: fields[index], parents: fields[index + 1].split(separator: " ").map(String.init), author: fields[index + 2], email: fields[index + 3], date: Date(timeIntervalSince1970: timestamp), title: fields[index + 5], message: fields[index + 6].trimmingCharacters(in: .newlines), references: fields[index + 7])
        }
    }

    func changedFiles(for commit: GitCommit, at root: URL) throws -> [GitCommitFile] {
        let arguments: [String] = if let parent = commit.parents.first {
            // Merge summaries compare with the first parent, including merge resolutions.
            ["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", parent, commit.id, "--"]
        } else {
            ["diff-tree", "--root", "--no-commit-id", "-r", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", commit.id, "--"]
        }
        return try run(arguments, at: root).split(separator: "\0").compactMap { record in
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { return nil }
            return GitCommitFile(id: String(fields[2]), additions: Int(fields[0]), deletions: Int(fields[1]))
        }
    }

    func create(_ name: String, at root: URL) throws {
        try validate(name, at: root)

        try run(["switch", "--no-guess", "-c", name], at: root)
    }

    func workingChanges(at root: URL) throws -> [GitWorkingFile] {
        let output = try run(["--literal-pathspecs", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames"], at: root)

        return output.split(separator: "\0").flatMap { record -> [GitWorkingFile] in
            guard record.count >= 4 else { return [] }

            let index = record.first!
            let worktree = record.dropFirst().first!
            let path = String(record.dropFirst(3))

            if index == "?" {
                return [GitWorkingFile(path: path, staged: false, status: "?", conflicted: false)]
            }

            let conflict = index == "U" || worktree == "U" || (index == "A" && worktree == "A") || (index == "D" && worktree == "D")

            if conflict {
                return [GitWorkingFile(path: path, staged: false, status: "U", conflicted: true)]
            }

            var files: [GitWorkingFile] = []

            if index != " " {
                files.append(GitWorkingFile(path: path, staged: true, status: String(index), conflicted: false))
            }

            if worktree != " " {
                files.append(GitWorkingFile(path: path, staged: false, status: String(worktree), conflicted: false))
            }

            return files
        }
    }

    func workingDiff(for file: GitWorkingFile, at root: URL) throws -> String {
        var arguments = ["--literal-pathspecs", "-c", "color.ui=false", "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--src-prefix=a/", "--dst-prefix=b/"]

        if file.status == "?" {
            arguments += ["--no-index", "--", "/dev/null", file.path]
        } else {
            if file.staged {
                arguments.append("--cached")
            }

            arguments += ["--", file.path]
        }

        return try run(arguments, at: root, allowedStatuses: file.status == "?" ? [0, 1] : [0])
    }

    func stagedDiff(at root: URL) throws -> String {
        let conflicts = try run(["ls-files", "--unmerged", "-z", "--"], at: root)

        guard conflicts.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Resolve conflicts in your editor, then stage the resolved files."))
        }

        let arguments = ["diff", "--cached", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
                         "--submodule=short", "--full-index", "--unified=1", "--src-prefix=a/", "--dst-prefix=b/", "--"]
        let patch = try run(arguments, at: root, previewByteLimit: 65536)

        guard !patch.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Stage changes before generating a commit message."))
        }

        return patch
    }

    func stage(_ file: GitWorkingFile?, at root: URL) throws {
        // Literal pathspecs handle names containing glob characters or :(...) safely.
        try run(["--literal-pathspecs", "add", "--all", "--", file?.path ?? "."], at: root)
    }

    func unstage(_ file: GitWorkingFile, at root: URL) throws {
        let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"], at: root, allowedStatuses: [0, 1])

        if head.isEmpty {
            // An unborn branch has no tree to reset to. Preserve the working file.
            try run(["--literal-pathspecs", "rm", "--cached", "-f", "--", file.path], at: root)
        } else {
            try run(["--literal-pathspecs", "reset", "--quiet", "HEAD", "--", file.path], at: root)
        }
    }

    func commit(_ message: String, at root: URL) throws {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Enter a commit summary."))
        }

        // Do not add -a: commit exactly the index, leaving unstaged edits alone.
        try run(["commit", "-m", message], at: root)
    }

    func checkout(_ branch: GitBranch, at root: URL) throws {
        try validate(branch.name, at: root)

        if branch.remote != nil {
            // Explicit full reference prevents guessing between remotes or tags.
            try run(["switch", "--no-guess", "--track", "-c", branch.name, branch.ref], at: root)
        } else {
            try run(["switch", "--no-guess", "--", branch.name], at: root)
        }
    }

    func rename(_ branch: GitBranch, to name: String, at root: URL) throws {
        try requireLocal(branch)
        try validate(name, at: root)

        try run(["branch", "-m", "--", branch.name, name], at: root)
    }

    func delete(_ branch: GitBranch, at root: URL) throws {
        try requireLocal(branch)

        // No force deletion: Git protects unmerged branches and other worktrees.
        try run(["branch", "-d", "--", branch.name], at: root)
    }

    func fetch(at root: URL) throws {
        try run(["fetch", "--all", "--prune"], at: root)
    }

    func push(_ branch: String, to remote: String, at root: URL) throws {
        try validate(branch, at: root)

        let remotes = try run(["remote"], at: root).components(separatedBy: "\n")

        guard remotes.contains(remote), !remote.hasPrefix("-") else {
            throw GitOperationError(errorDescription: String(localized: "Choose a configured remote."))
        }

        // Explicit refspec publishes only this branch; never force-push.
        try run(["push", "--set-upstream", "--", remote, "refs/heads/\(branch):refs/heads/\(branch)"], at: root)
    }
}

private extension GitBranchService {
    func requireLocal(_ branch: GitBranch) throws {
        guard branch.remote == nil else {
            throw GitOperationError(errorDescription: String(localized: "Only local branches can be renamed or deleted."))
        }
    }

    func validate(_ name: String, at root: URL) throws {
        guard !name.isEmpty, !name.hasPrefix("-"), name != "HEAD", !name.contains("@{"),
              !name.contains(where: \.isWhitespace)
        else {
            throw GitOperationError(errorDescription: String(localized: "Enter a valid Git branch name."))
        }

        // Validate a full ref to reject checkout shortcuts such as @{-1}.
        do {
            try run(["check-ref-format", "refs/heads/" + name], at: root)
        } catch is GitOperationError {
            throw GitOperationError(errorDescription: String(localized: "Enter a valid Git branch name."))
        }
    }

    @discardableResult
    func run(_ arguments: [String], at root: URL, allowedStatuses: Set<Int32> = [0], previewByteLimit: Int? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = root

        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_SSH_COMMAND"] = "/usr/bin/ssh -oBatchMode=yes -oConnectTimeout=15"
        environment["LC_ALL"] = "C"
        // Finder-launched apps otherwise cannot find common credential helpers.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe

        // Diagnostics must never become part of a patch sent to OpenAI.
        process.standardError = previewByteLimit == nil ? pipe : FileHandle.nullDevice

        try process.run()

        let timeout = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)

        // Drain while the child runs, so large fetch output cannot fill the pipe.
        var data = Data()

        if let limit = previewByteLimit {
            while true {
                let chunk = pipe.fileHandleForReading.availableData

                if chunk.isEmpty { break }

                if data.count <= limit {
                    data.append(chunk)
                }
            }
        } else {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
        }

        process.waitUntilExit()
        timeout.cancel()

        if let limit = previewByteLimit, data.count > limit {
            throw GitOperationError(errorDescription: String(localized: "The staged diff is too large. Stage fewer changes or write the message manually."))
        }

        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)

        guard allowedStatuses.contains(process.terminationStatus), process.terminationReason == .exit else {
            let message = output.isEmpty || previewByteLimit != nil ? String(localized: "Git could not finish. Check repository access and authentication, then retry.") : output

            // Avoid displaying embedded HTTPS credentials from Git diagnostics.
            let redacted = message.replacingOccurrences(of: #"https?://[^\s/@]+(?::[^\s/@]*)?@"#, with: "https://", options: .regularExpression)
            throw GitOperationError(errorDescription: redacted)
        }

        return output
    }
}
