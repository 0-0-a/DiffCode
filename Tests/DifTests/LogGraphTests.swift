import XCTest
@testable import DifKit

/// The lines between the Log's commits (#94).
@MainActor
final class LogGraphTests: XCTestCase {
    private func commit(_ hash: String, _ parents: [String], refs: [String] = []) -> Commit {
        Commit(hash: hash, parents: parents, author: "Test Author", email: "test@example.com", date: Date(), refs: refs, subject: hash)
    }

    /// A merge of a side branch: c merges b into a.
    private var merged: [Commit] {
        [commit("c", ["a", "b"], refs: ["HEAD -> refs/heads/main"]), commit("b", ["r"]), commit("a", ["r"]), commit("r", [])]
    }

    func testEachCommitHasItsRow() {
        let project = Project(url: URL(fileURLWithPath: "/tmp/app"))
        project.commits = merged
        let graph = project.logGraph
        XCTAssertEqual(graph?.lanes, 2)
        XCTAssertEqual(graph?.row("b")?.column, 1, "the side branch in a lane of its own")
        XCTAssertEqual(graph?.row("a")?.column, 0)
        XCTAssertNil(graph?.row("x"))
    }

    func testOnlyCommitsThatJoinUpHaveLines() {
        let project = Project(url: URL(fileURLWithPath: "/tmp/app"))
        project.commits = merged
        project.logQuery = "menu"
        XCTAssertNil(project.logGraph, "a search")
        project.logQuery = "  "
        XCTAssertNotNil(project.logGraph)
        project.logAuthor = LogAuthor(name: "Test Author", email: "test@example.com", commits: 4)
        XCTAssertNil(project.logGraph, "one author's")
        project.logAuthor = nil
        project.commits = []
        XCTAssertNil(project.logGraph)
    }

    /// Worked out again when the commits change, or the labels on them.
    func testANewCommitIsDrawn() {
        let project = Project(url: URL(fileURLWithPath: "/tmp/app"))
        project.commits = merged
        XCTAssertNil(project.logGraph?.row("d"))
        project.commits.insert(commit("d", ["c"]), at: 0)
        XCTAssertEqual(project.logGraph?.row("d")?.column, 0)
        project.commits[0].refs = ["HEAD -> refs/heads/main"]
        XCTAssertEqual(project.logGraph?.row("d")?.commit.refs, ["HEAD -> refs/heads/main"])
    }

    func testTheListKeepsTheLanesToAQuarterOfIt() {
        XCTAssertEqual(LogGraph.shown(needed: 1, width: 300, lane: 14), 1)
        XCTAssertEqual(LogGraph.shown(needed: 9, width: 300, lane: 14), 4)
        XCTAssertEqual(LogGraph.shown(needed: 9, width: 100, lane: 14), 2, "never fewer than 2")
    }
}
