import XCTest
@testable import DifKit

/// The push dialog's list (#96): the commits, then the files they change with their lines.
@MainActor
final class PushReviewTests: XCTestCase {
    private func commit(_ hash: String, _ subject: String) -> Commit {
        Commit(hash: hash, parents: [], author: "Test Author", email: "test@example.com", date: Date(), refs: [], subject: subject)
    }

    func testTheCommitsThenTheFilesWithTheirLines() {
        var cart = FileChange(path: "src/cart/Cart.kt", kind: .modified)
        cart.additions = 2
        cart.deletions = 1
        var notes = FileChange(path: "docs/notes.md", kind: .added)
        notes.additions = 1
        notes.deletions = 0
        let picture = FileChange(path: "logo.png", kind: .added)
        let list = AppStore.pushItems([commit("b", "Describe the shop"), commit("a", "Add up the cart")], files: [notes, cart, picture])
        XCTAssertEqual(list.items.map(\.title), ["2 commits", "Describe the shop", "Add up the cart", "3 files changed", "notes.md", "Cart.kt", "logo.png"])
        XCTAssertEqual(list.items.map(\.isHeader), [true, false, false, true, false, false, false])
        XCTAssertEqual(list.items[3].lines, .init(added: 3, removed: 1), "all of them together")
        XCTAssertEqual(list.items[5].lines, .init(added: 2, removed: 1))
        XCTAssertEqual(list.items[5].detail, "src/cart")
        XCTAssertNil(list.items[6].lines, "a binary file has no lines")
        XCTAssertEqual(list.hidden, 0)
    }

    func testManyFilesAreCounted() {
        let files = (0..<5).map { FileChange(path: "f\($0).txt", kind: .modified) }
        let list = AppStore.pushItems([commit("a", "One")], files: files, limit: 3)
        XCTAssertEqual(list.items.map(\.title), ["1 commit", "One", "5 files changed", "f0.txt", "f1.txt", "f2.txt"])
        XCTAssertEqual(list.hidden, 2)
        XCTAssertEqual(AppStore.pushItems([commit("a", "One")], files: []).items.count, 2, "no files heading without files")
    }
}
