import Darwin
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

/// A confirmation applies only to these paths and versions of the index and working files.
nonisolated struct GitReset: Sendable, Equatable {
    let root: URL
    let files: [GitWorkingFile]
    fileprivate let index: Data
    fileprivate let versions: [FileVersion?]

    fileprivate struct FileVersion: Equatable, Sendable {
        let inode: ino_t
        let seconds: time_t
        let nanoseconds: Int
    }
}

/// Runs Git away from the main actor. Arguments never pass through a shell.
actor GitBranchService {
    static let stagedDiffByteLimit = 1024 * 1024
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 60) {
        self.timeout = timeout
    }

    func clone(_ source: String, to destination: URL) throws -> GitRepositorySnapshot {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !source.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Enter a repository URL."))
        }

        // Git persists the supplied URL verbatim as remote.origin.url.
        let scheme = source.prefix { $0 != ":" }.lowercased()

        if ["http", "https"].contains(scheme) {
            guard let url = URLComponents(string: source), url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
            else {
                throw GitOperationError(errorDescription: String(localized: "Use a repository URL without credentials or query parameters. Configure authentication with a Git credential helper."))
            }
        }

        // Reject even empty existing folders so a clone never reuses user files.
        guard !FileManager.default.fileExists(atPath: destination.path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil
        else {
            throw GitOperationError(errorDescription: String(localized: "The destination already exists. Choose a different folder name."))
        }

        try run(["clone", "--", source, destination.path], at: destination.deletingLastPathComponent(), mode: .clone)

        return try snapshot(atRoot: destination.resolvingSymlinksInPath().standardizedFileURL)
    }

    func snapshot(at folder: URL) throws -> GitRepositorySnapshot {
        // Only an explicit Open action may discover a repository above the selected folder.
        let root = try worktreeRoot(at: folder, mode: .discover)

        return try readSnapshot(at: root)
    }

    func snapshot(atRoot root: URL) throws -> GitRepositorySnapshot {
        try requireRoot(root)

        return try readSnapshot(at: root)
    }

    func history(at root: URL, skip: Int, limit: Int = 201) throws -> [GitCommit] {
        let head = try head(at: root)
        var arguments = ["log", "--all", "--topo-order", "--max-count=\(limit)", "--skip=\(skip)", "--no-show-signature", "--decorate=short", "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%B%x00%D", "-z"]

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
        try requireRoot(root)
        try validate(name, at: root)

        try run(["switch", "--no-overwrite-ignore", "--no-guess", "-c", name], at: root)
    }

    func workingChanges(at root: URL) throws -> [GitWorkingFile] {
        let output = try run(["--literal-pathspecs", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames"], at: root)

        return output.utf8.split(separator: 0).flatMap { record -> [GitWorkingFile] in
            // XY and the separator occupy exactly three bytes, even if the name
            // begins with a combining character that joins the preceding space.
            guard record.count >= 4 else { return [] }

            let index = String(decoding: record.prefix(1), as: UTF8.self)
            let worktree = String(decoding: record.dropFirst().prefix(1), as: UTF8.self)
            let path = String(decoding: record.dropFirst(3), as: UTF8.self)

            if index == "?" {
                return [GitWorkingFile(path: path, staged: false, status: "?", conflicted: false)]
            }

            let conflict = index == "U" || worktree == "U" || (index == "A" && worktree == "A") || (index == "D" && worktree == "D")

            if conflict {
                return [GitWorkingFile(path: path, staged: false, status: "U", conflicted: true)]
            }

            var files: [GitWorkingFile] = []

            if index != " " {
                files.append(GitWorkingFile(path: path, staged: true, status: index, conflicted: false))
            }

            if worktree != " " {
                files.append(GitWorkingFile(path: path, staged: false, status: worktree, conflicted: false))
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
        try requireResolvedIndex(at: root)

        let arguments = ["diff", "--cached", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
                         "--submodule=short", "--full-index", "--unified=1", "--src-prefix=a/", "--dst-prefix=b/", "--"]
        let patch = try run(arguments, at: root, previewByteLimit: Self.stagedDiffByteLimit)

        guard !patch.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Stage changes before generating a commit message."))
        }

        return patch
    }

    func stage(_ file: GitWorkingFile?, at root: URL) throws {
        try requireRoot(root)

        guard let file else {
            try requireResolvedIndex(at: root)
            try run(["--literal-pathspecs", "add", "--all", "--", "."], at: root)

            return
        }

        // A literal pathspec still recurses if a directory replaced the file.
        let target = root.appendingPathComponent(file.path)
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &directory)
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil

        if file.status == "D", !isLink, !exists || directory.boolValue {
            try run(["update-index", "--force-remove", "--", file.path], at: root)
        } else {
            guard !directory.boolValue || isLink || FileManager.default.fileExists(atPath: target.appendingPathComponent(".git").path) else {
                throw GitOperationError(errorDescription: String(localized: "The file is now a directory. Refresh and select individual files."))
            }

            try run(["--literal-pathspecs", "add", "--all", "--", file.path], at: root)
        }
    }

    func unstage(_ file: GitWorkingFile?, at root: URL) throws {
        try requireRoot(root)
        try requireResolvedIndex(at: root)

        // Path-limited reset uses an empty tree before the first commit and never moves HEAD.
        try run(["--literal-pathspecs", "reset", "--quiet", "--", file?.path ?? "."], at: root)
    }

    func prepareReset(_ files: [GitWorkingFile], at root: URL) throws -> GitReset {
        try requireRoot(root)
        try requireResolvedIndex(at: root)

        guard !files.isEmpty, files.allSatisfy(\.canReset) else { throw invalidReset }

        let current = try workingChanges(at: root)
        let candidates = Dictionary(current.filter(\.canReset).map { (Data($0.path.utf8), $0.status) }, uniquingKeysWith: { _, _ in "" })
        let paths = files.map(\.path)

        guard files.allSatisfy({ candidates[Data($0.path.utf8)] == $0.status }) else { throw invalidReset }

        let index = try run(["--literal-pathspecs", "ls-files", "--stage", "-z", "--"] + paths, at: root)
        let entries = index.utf8.split(separator: 0)

        // Reject gitlinks and directory pathspecs, which could include unconfirmed children.
        guard entries.count == paths.count, entries.allSatisfy({
            $0.starts(with: "100".utf8) || $0.starts(with: "120000 ".utf8)
        }) else { throw invalidReset }

        let versions = try files.map { try resetVersion(of: $0, at: root) }

        return GitReset(root: root, files: files, index: Data(index.utf8), versions: versions)
    }

    func reset(_ reset: GitReset, at root: URL) throws {
        guard reset.root == root, try prepareReset(reset.files, at: root) == reset else { throw invalidReset }

        try run(["--literal-pathspecs", "restore", "--worktree", "--no-recurse-submodules", "--"] + reset.files.map(\.path), at: root)
    }

    func commit(_ message: String, at root: URL) throws {
        try requireRoot(root)

        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Enter a commit summary."))
        }

        try requireResolvedIndex(at: root)

        let before = try head(at: root)
        let branch = try currentBranch(at: root)
        let tree = try line(["write-tree"], at: root)

        do {
            try run(["commit", "-m", message], at: root)
        } catch {
            // A post-commit hook may outlive the deadline after Git advanced HEAD.
            guard let after = try? head(at: root) else { throw uncertainCommit }
            guard after != before else { throw error }

            guard !after.isEmpty,
                  let details = try? run(["log", "-1", "--no-show-signature", "--format=%T%x00%P%x00%B", after, "--"], at: root),
                  let sameBranch = try? currentBranch(at: root) == branch, sameBranch
            else { throw uncertainCommit }

            let fields = details.components(separatedBy: "\0")

            guard fields.count == 3, fields[0] == tree,
                  (fields[1].split(separator: " ").first.map(String.init) ?? "") == before,
                  fields[2].trimmingCharacters(in: .whitespacesAndNewlines) == message.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw uncertainCommit }
        }
    }

    func checkout(_ branch: GitBranch, at root: URL) throws {
        try requireRoot(root)
        try validate(branch.name, at: root)

        if branch.remote != nil {
            // Explicit full reference prevents guessing between remotes or tags.
            try run(["switch", "--no-overwrite-ignore", "--no-guess", "--track", "-c", branch.name, branch.ref], at: root)
        } else {
            try run(["switch", "--no-overwrite-ignore", "--no-guess", "--", branch.name], at: root)
        }
    }

    func rename(_ branch: GitBranch, to name: String, at root: URL) throws {
        try requireRoot(root)
        try requireLocal(branch)
        try validate(name, at: root)

        try run(["branch", "-m", "--", branch.name, name], at: root)
    }

    func delete(_ branch: GitBranch, at root: URL) throws {
        try requireRoot(root)
        try requireLocal(branch)

        // No force deletion: Git protects unmerged branches and other worktrees.
        try run(["branch", "-d", "--", branch.name], at: root)
    }

    func fetch(at root: URL) throws {
        try requireRoot(root)

        try run(["fetch", "--all", "--prune"], at: root, mode: .network)
    }

    func push(_ branch: String, to remote: String, at root: URL) throws {
        try requireRoot(root)
        try validate(branch, at: root)

        let remotes = try run(["remote"], at: root).components(separatedBy: "\n")

        guard !remote.isEmpty, remotes.contains(where: { $0.utf8.elementsEqual(remote.utf8) }), !remote.hasPrefix("-") else {
            throw GitOperationError(errorDescription: String(localized: "Choose a configured remote."))
        }

        guard let current = try currentBranch(at: root), current.utf8.elementsEqual(branch.utf8) else {
            throw GitOperationError(errorDescription: String(localized: "The current branch changed. Review the branch before pushing."))
        }

        try run(["push", "--no-follow-tags", "--set-upstream", "--", remote, "refs/heads/\(branch):refs/heads/\(branch)"], at: root, mode: .network)
    }
}

private extension GitBranchService {
    enum Mode {
        case discover, local, clone, network
    }

    var invalidReset: GitOperationError {
        GitOperationError(errorDescription: String(localized: "Could not reset these changes safely. Refresh and review the files."))
    }

    func resetVersion(of file: GitWorkingFile, at root: URL) throws -> GitReset.FileVersion? {
        // Restoring a deletion must never replace an intervening symlink, file or directory.
        let components = file.path.utf8.split(separator: UInt8(ascii: "/"))
        var path = root.path
        var info = stat()

        for (offset, component) in components.enumerated() {
            path += "/" + String(decoding: component, as: UTF8.self)

            guard lstat(path, &info) == 0 else {
                if errno == ENOENT, file.status == "D" { return nil }

                throw invalidReset
            }

            if offset < components.count - 1, info.st_mode & S_IFMT != S_IFDIR {
                throw invalidReset
            }
        }

        guard file.status != "D", [S_IFREG, S_IFLNK].contains(info.st_mode & S_IFMT) else { throw invalidReset }

        return GitReset.FileVersion(inode: info.st_ino, seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec)
    }

    func readSnapshot(at root: URL) throws -> GitRepositorySnapshot {
        let current = try currentBranch(at: root)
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

        return GitRepositorySnapshot(root: root, currentBranch: current, branches: branches, remotes: remotes)
    }

    func worktreeRoot(at folder: URL, mode: Mode) throws -> URL {
        let path = try line(["rev-parse", "--show-toplevel"], at: folder, mode: mode)

        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    }

    func requireRoot(_ root: URL) throws {
        let actual = try worktreeRoot(at: root, mode: .local)

        guard actual.path == root.standardizedFileURL.path else {
            throw GitOperationError(errorDescription: String(localized: "The repository root changed. Reopen the repository."))
        }
    }

    func currentBranch(at root: URL) throws -> String? {
        let ref = try line(["symbolic-ref", "--quiet", "HEAD"], at: root, allowedStatuses: [0, 1])
        let prefix = "refs/heads/".utf8

        guard ref.utf8.starts(with: prefix) else { return nil }

        return String(decoding: ref.utf8.dropFirst(prefix.count), as: UTF8.self)
    }

    var uncertainCommit: GitOperationError {
        GitOperationError(errorDescription: String(localized: "The commit result is uncertain. Check repository history before committing again."))
    }

    func head(at root: URL) throws -> String {
        try line(["rev-parse", "--verify", "--quiet", "HEAD"], at: root, allowedStatuses: [0, 1])
    }

    func requireResolvedIndex(at root: URL) throws {
        let conflicts = try run(["ls-files", "--unmerged", "-z", "--"], at: root)

        guard conflicts.isEmpty else {
            throw GitOperationError(errorDescription: String(localized: "Resolve conflicts in your editor, then stage the resolved files."))
        }
    }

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

    /// Git appends one LF. Any other newline bytes belong to the value itself.
    func line(_ arguments: [String], at root: URL, allowedStatuses: Set<Int32> = [0], mode: Mode = .local) throws -> String {
        let value = try run(arguments, at: root, allowedStatuses: allowedStatuses, mode: mode)

        guard value.utf8.last == 10 else { return value }

        return String(decoding: value.utf8.dropLast(), as: UTF8.self)
    }

    @discardableResult
    func run(_ arguments: [String], at root: URL, allowedStatuses: Set<Int32> = [0], previewByteLimit: Int? = nil,
             mode: Mode = .local) throws -> String
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = root

        process.environment = try environment(at: root, mode: mode)
        process.standardInput = FileHandle.nullDevice

        let output = Pipe()
        let diagnostics = Pipe()
        process.standardOutput = output
        process.standardError = diagnostics

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        try process.run()

        let deadline = DispatchTime.now() + timeout
        let streams = drain(output, diagnostics, until: deadline, limit: previewByteLimit)

        guard let streams, finished.wait(timeout: deadline) == .success else {
            if process.isRunning {
                let pid = process.processIdentifier
                let target = getpgid(pid) == pid ? -pid : pid
                kill(target, SIGTERM)

                if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    kill(target, SIGKILL)
                }
            }

            process.waitUntilExit()

            throw GitOperationError(errorDescription: String(localized: "Git did not finish in time. Check the repository state."))
        }

        if let limit = previewByteLimit, streams.output.count > limit {
            let size = Int64(limit).formatted(.byteCount(style: .binary))

            throw GitOperationError(errorDescription: String(localized: "The staged diff exceeds \(size). Stage fewer changes or write the message manually."))
        }

        guard allowedStatuses.contains(process.terminationStatus), process.terminationReason == .exit else {
            let text = String(decoding: streams.diagnostics, as: UTF8.self).trimmingCharacters(in: .newlines)

            guard !text.isEmpty, previewByteLimit == nil else {
                throw GitOperationError(errorDescription: String(localized: "Git could not finish. Check repository access and authentication, then retry."))
            }

            let redacted = text.replacingOccurrences(of: #"(?i)(https?://)[^\s/]*@"#, with: "$1", options: .regularExpression)

            throw GitOperationError(errorDescription: redacted)
        }

        return String(decoding: streams.output, as: UTF8.self)
    }

    func environment(at root: URL, mode: Mode) throws -> [String: String] {
        var environment = ProcessInfo.processInfo.environment

        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX"] {
            environment.removeValue(forKey: key)
        }

        if mode == .local || mode == .network {
            // Never let Git rediscover an enclosing repository after a tab loses its .git entry.
            let canonical = root.resolvingSymlinksInPath()

            guard canonical.standardizedFileURL.path == root.standardizedFileURL.path,
                  FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
            else {
                throw GitOperationError(errorDescription: String(localized: "The repository root changed. Reopen the repository."))
            }

            environment["GIT_CEILING_DIRECTORIES"] = canonical.deletingLastPathComponent().path
        }

        if mode == .local || mode == .discover {
            environment["GIT_NO_LAZY_FETCH"] = "1"
        }

        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_SSH_COMMAND"] = "/usr/bin/ssh -oBatchMode=yes -oConnectTimeout=15"
        environment["LC_ALL"] = "C"
        // Finder-launched apps otherwise cannot find common credential helpers.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        return environment
    }

    /// Multiplex the two pipes without blocking on one while Git fills the other.
    /// A hook may inherit either descriptor, so the same deadline also bounds EOF.
    func drain(_ output: Pipe, _ diagnostics: Pipe, until deadline: DispatchTime, limit: Int?) -> (output: Data, diagnostics: Data)? {
        var descriptors = [output, diagnostics].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var data = Data()
        var errors = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)

        while descriptors.contains(where: { $0.fd >= 0 }) {
            let now = DispatchTime.now()

            guard now < deadline else { return nil }

            let milliseconds = Int32(clamping: (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000)
            let result = poll(&descriptors, 2, max(1, milliseconds))

            if result < 0, errno == EINTR { continue }
            guard result > 0 else { return nil }

            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = read(descriptors[index].fd, &buffer, buffer.count)

                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return nil }

                if count == 0 {
                    descriptors[index].fd = -1
                } else if index == 0 {
                    if data.count <= (limit ?? .max) {
                        data.append(contentsOf: buffer.prefix(count))
                    }
                } else if errors.count < 65536 {
                    errors.append(contentsOf: buffer.prefix(count))
                }
            }
        }

        return (data, errors)
    }
}
