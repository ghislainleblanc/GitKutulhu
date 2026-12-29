import Foundation
import Observation

nonisolated struct GitWorkingFile: Identifiable, Sendable, Equatable {
    let path: String
    let staged: Bool
    let status: String
    let conflicted: Bool

    var id: String {
        (staged ? "index:" : "worktree:") + path
    }

    var canReset: Bool {
        !staged && !conflicted && ["M", "D", "T"].contains(status)
    }
}

nonisolated struct GitDiffRow: Sendable {
    let before: String?
    let after: String?
    let oldLine: Int?
    let newLine: Int?
    let changed: Bool

    static func split(_ patch: String) -> [GitDiffRow] {
        split(lines: patch.components(separatedBy: "\n"))
    }

    static func split(lines: [String]) -> [GitDiffRow] {
        var rows: [GitDiffRow] = []
        var removed: [(String, Int)] = []
        var added: [(String, Int)] = []
        var oldLine = 0
        var newLine = 0
        var inHunk = false

        func flush() {
            for index in 0 ..< max(removed.count, added.count) {
                rows.append(GitDiffRow(before: index < removed.count ? removed[index].0 : nil,
                                       after: index < added.count ? added[index].0 : nil,
                                       oldLine: index < removed.count ? removed[index].1 : nil,
                                       newLine: index < added.count ? added[index].1 : nil, changed: true))
            }

            removed = []
            added = []
        }

        for line in lines {
            if line.hasPrefix("@@ ") {
                flush()

                let fields = line.split(separator: " ")

                guard fields.count >= 3,
                      let old = Int(fields[1].dropFirst().prefix { $0 != "," }),
                      let new = Int(fields[2].dropFirst().prefix { $0 != "," })
                else { continue }

                oldLine = old
                newLine = new
                inHunk = true
                rows.append(GitDiffRow(before: line, after: line, oldLine: nil, newLine: nil, changed: false))
            } else if inHunk, line.hasPrefix("-") {
                removed.append((String(line.dropFirst()), oldLine))
                oldLine += 1
            } else if inHunk, line.hasPrefix("+") {
                added.append((String(line.dropFirst()), newLine))
                newLine += 1
            } else if inHunk, line.hasPrefix(" ") {
                flush()
                rows.append(GitDiffRow(before: String(line.dropFirst()), after: String(line.dropFirst()), oldLine: oldLine, newLine: newLine, changed: false))
                oldLine += 1
                newLine += 1
            } else {
                flush()
                rows.append(GitDiffRow(before: line, after: line, oldLine: nil, newLine: nil, changed: false))
            }
        }

        flush()

        return rows
    }
}

nonisolated struct GitDiff: Sendable {
    let patch: String
    let lines: [String]
    let rows: [GitDiffRow]

    static let empty = GitDiff(patch: "", lines: [], rows: [])

    @concurrent
    static func prepare(_ patch: String, replacing previous: String) async -> GitDiff? {
        guard !patch.utf8.elementsEqual(previous.utf8) else { return nil }

        var lines = patch.components(separatedBy: "\n")

        if lines.last == "" {
            lines.removeLast()
        }

        return GitDiff(patch: patch, lines: lines, rows: GitDiffRow.split(lines: lines))
    }
}

@MainActor
@Observable
final class ChangesStore {
    private(set) var files: [GitWorkingFile] = []
    private(set) var diff = GitDiff.empty
    private(set) var isLoading = false
    private(set) var isLoadingDiff = false
    private(set) var error: String?
    private(set) var diffError: String?
    var selectedID: String?
    var message = ""
    private var root: URL?
    private var request = UUID()
    private var diffRequest = UUID()
    private var displayedID: String?
    private var hasLoaded = false
    private let service = GitBranchService()

    var patch: String {
        diff.patch
    }

    var repositoryRoot: URL? {
        root
    }

    var selectedFile: GitWorkingFile? {
        files.first { $0.id == selectedID }
    }

    var stagedCount: Int {
        files.filter(\.staged).count
    }

    var hasConflicts: Bool {
        files.contains(where: \.conflicted)
    }

    var isWorkingTreeClean: Bool {
        root != nil && hasLoaded && error == nil && files.isEmpty
    }

    var canPrepareCommit: Bool {
        !isLoading && error == nil && !hasConflicts && root != nil
    }

    var canStageAll: Bool {
        canPrepareCommit && files.contains { !$0.staged }
    }

    var canUnstageAll: Bool {
        canPrepareCommit && stagedCount > 0
    }

    var canCommit: Bool {
        canPrepareCommit && stagedCount > 0 && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reload(at root: URL?) async {
        let request = UUID()
        self.request = request

        if self.root != root {
            self.root = root
            files = []
            diff = .empty
            selectedID = nil
            message = ""
            diffError = nil
            diffRequest = UUID()
            isLoadingDiff = false
            hasLoaded = false
            error = nil
        }

        if !hasLoaded, !isLoading {
            isLoading = true
        }

        guard let root else {
            if isLoading {
                isLoading = false
            }

            return
        }

        do {
            let files = try await service.workingChanges(at: root)

            guard self.request == request, !Task.isCancelled else { return }

            if error != nil {
                error = nil
            }

            if self.files != files {
                self.files = files
            }

            if !files.contains(where: { $0.id == selectedID }) {
                let nextSelectedID = files.first?.id

                if selectedID != nextSelectedID {
                    selectedID = nextSelectedID
                }
            }
        } catch {
            guard self.request == request, !Task.isCancelled else { return }

            let description = error.localizedDescription

            if self.error != description {
                self.error = description
            }
        }

        hasLoaded = true

        if isLoading {
            isLoading = false
        }

        await loadDiff()
    }

    func loadDiff() async {
        let request = UUID()
        diffRequest = request

        if diffError != nil {
            diffError = nil
        }

        guard let root, let file = selectedFile else {
            if !patch.isEmpty {
                diff = .empty
            }

            if isLoadingDiff {
                isLoadingDiff = false
            }

            return
        }

        let isChangingFile = displayedID != file.id

        if isChangingFile {
            diff = .empty
            displayedID = file.id
            isLoadingDiff = true
        }

        do {
            let patch = try await service.workingDiff(for: file, at: root)

            guard diffRequest == request, !Task.isCancelled, selectedID == file.id else { return }

            let updated = await GitDiff.prepare(patch, replacing: self.patch)

            guard diffRequest == request, !Task.isCancelled, selectedID == file.id else { return }

            if let updated {
                diff = updated
            }
        } catch {
            guard diffRequest == request, !Task.isCancelled, selectedID == file.id else { return }

            if !patch.isEmpty {
                diff = .empty
            }

            let description = error.localizedDescription

            if diffError != description {
                diffError = description
            }
        }

        if isLoadingDiff {
            isLoadingDiff = false
        }
    }
}
