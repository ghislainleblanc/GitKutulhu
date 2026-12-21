import Foundation
import Testing

struct CommitGraphTests {
    @Test func mergeBranchesConvergeOnOneSharedAncestor() throws {
        let graph = CommitGraph.layout([
            commit("merge", parents: ["left", "right"]),
            commit("left", parents: ["base"]),
            commit("right", parents: ["base"]),
            commit("base"),
        ])

        try #require(graph.count == 4)
        #expect(graph.map(\.lane) == [0, 0, 1, 0])
        #expect(graph.map(\.incoming) == [[], [0], [1], [0]])
        #expect(graph.map(\.outgoing) == [[0, 1], [0], [0], []])
        #expect(graph.map(\.width) == [2, 2, 2, 1])
        #expect(graph[1].passing.elementsEqual([(1, 1)], by: ==))
        #expect(graph[2].passing.elementsEqual([(0, 0)], by: ==))
    }

    @Test func closingFirstLaneShiftsRemainingLanesLeft() throws {
        let graph = CommitGraph.layout([
            commit("merge", parents: ["first", "second", "third"]),
            commit("first"),
            commit("second"),
            commit("third"),
        ])

        try #require(graph.count == 4)
        #expect(graph[0].outgoing == [0, 1, 2])
        #expect(graph[1].passing.elementsEqual([(1, 0), (2, 1)], by: ==))
        #expect(graph[2].passing.elementsEqual([(1, 0)], by: ==))
        #expect(graph.map(\.width) == [3, 3, 2, 1])
        #expect(graph.last?.passing.isEmpty == true)
    }

    @Test func unrelatedTipHasNoIncomingEdgeAndKeepsPendingParentConnected() throws {
        let graph = CommitGraph.layout([
            commit("main", parents: ["root"]),
            commit("orphan"),
            commit("root"),
        ])

        try #require(graph.count == 3)
        #expect(graph[1].lane == 1)
        #expect(graph[1].incoming.isEmpty)
        #expect(graph[1].outgoing.isEmpty)
        #expect(graph[1].passing.elementsEqual([(0, 0)], by: ==))
        #expect(graph[2].incoming == [0])
    }

    @Test func mergeReusesPendingParentInDeclaredOrderAcrossAPageBoundary() throws {
        let page = [commit("tip", parents: ["base"]), commit("merge", parents: ["other", "base"])]
        let boundary = try #require(CommitGraph.layout(page).last)

        #expect(boundary.width == 2)
        #expect(boundary.outgoing == [1, 0])

        let extended = CommitGraph.layout(page + [commit("other"), commit("base")])

        #expect(extended.dropFirst(page.count).map(\.incoming) == [[1], [0]])
    }
}

private extension CommitGraphTests {
    func commit(_ id: String, parents: [String] = []) -> GitCommit {
        GitCommit(id: id, parents: parents, author: "", email: "", date: .distantPast,
                  title: id, message: id, references: "")
    }
}
