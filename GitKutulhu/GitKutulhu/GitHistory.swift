import Foundation
import Observation

nonisolated struct GitCommit: Identifiable, Sendable {
    let id: String
    let parents: [String]
    let author: String
    let email: String
    let date: Date
    let title: String
    let message: String
    let references: String
}

nonisolated struct GitCommitFile: Identifiable, Sendable {
    let id: String
    let additions: Int?
    let deletions: Int?
}

nonisolated struct CommitGraph: Sendable {
    let lane: Int
    let incoming: [Int]
    let outgoing: [Int]
    let passing: [(Int, Int)]
    let width: Int

    static func layout(_ commits: [GitCommit]) -> [CommitGraph] {
        var lanes: [String] = []

        return commits.map { commit in
            let incoming = lanes.firstIndex(of: commit.id)
            let lane = incoming ?? lanes.count
            let beforeCount = lanes.count

            if incoming != nil {
                lanes.remove(at: lane)
            }

            for parent in commit.parents.reversed() where !lanes.contains(parent) {
                lanes.insert(parent, at: lane)
            }

            // Only lanes to the right of the replaced lane move, all by the same amount.
            let shift = lanes.count - beforeCount
            let passing = (0 ..< beforeCount).compactMap { index -> (Int, Int)? in
                guard index != lane else { return nil }

                return (index, index < lane ? index : index + shift)
            }

            return CommitGraph(lane: lane, incoming: incoming.map { [$0] } ?? [],
                               outgoing: commit.parents.compactMap { lanes.firstIndex(of: $0) },
                               passing: passing, width: max(beforeCount, lane + 1, lanes.count))
        }
    }
}

nonisolated struct GitHistoryPage: Sendable {
    let commits: [GitCommit]
    let graphs: [CommitGraph]
    let width: Int
    let hasMore: Bool

    static let empty = GitHistoryPage(commits: [], graphs: [], width: 0, hasMore: false)

    @concurrent
    static func prepare(_ results: [GitCommit], limit: Int) async -> GitHistoryPage {
        let commits = Array(results.prefix(limit))
        let graphs = CommitGraph.layout(commits)

        return GitHistoryPage(commits: commits, graphs: graphs, width: graphs.map(\.width).max() ?? 0, hasMore: results.count > limit)
    }
}

@MainActor
@Observable
final class HistoryStore {
    private(set) var page = GitHistoryPage.empty
    private(set) var files: [GitCommitFile] = []
    private(set) var isLoading = false
    private(set) var isLoadingFiles = false
    var selectedID: String?
    var error: String?
    var fileError: String?
    private let service = GitBranchService()
    private var generation = UUID()

    var commits: [GitCommit] {
        page.commits
    }

    var hasMore: Bool {
        page.hasMore
    }

    func reload(at root: URL?) async {
        let generation = UUID()
        self.generation = generation
        page = .empty
        files = []
        selectedID = nil
        error = nil
        fileError = nil
        isLoadingFiles = false
        isLoading = false

        guard let root else { return }

        await load(at: root, generation: generation)
    }

    func loadMore(at root: URL) async {
        guard !isLoading, hasMore else { return }

        await load(at: root, generation: generation)
    }

    func loadFiles(at root: URL, commit: GitCommit) async {
        let generation = generation
        files = []
        fileError = nil
        isLoadingFiles = true

        do {
            let result = try await service.changedFiles(for: commit, at: root)

            guard !Task.isCancelled, self.generation == generation, selectedID == commit.id else { return }

            files = result
        } catch {
            guard !Task.isCancelled, self.generation == generation, selectedID == commit.id else { return }

            fileError = error.localizedDescription
        }

        isLoadingFiles = false
    }
}

private extension HistoryStore {
    func load(at root: URL, generation: UUID) async {
        isLoading = true
        error = nil
        let limit = commits.count + 200

        defer {
            if self.generation == generation {
                isLoading = false
            }
        }

        do {
            // Read one consistent prefix. A new commit or a rebase can invalidate
            // every skip offset while the existing page is on screen.
            let results = try await service.history(at: root, skip: 0, limit: limit + 1)

            guard !Task.isCancelled, self.generation == generation else { return }

            let updated = await GitHistoryPage.prepare(results, limit: limit)

            guard !Task.isCancelled, self.generation == generation else { return }

            page = updated

            if !commits.contains(where: { $0.id == selectedID }) {
                selectedID = commits.first?.id
                files = []
                fileError = nil
                isLoadingFiles = false
            }
        } catch {
            guard !Task.isCancelled, self.generation == generation else { return }

            self.error = error.localizedDescription
        }
    }
}
