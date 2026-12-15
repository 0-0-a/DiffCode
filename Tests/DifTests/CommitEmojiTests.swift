import XCTest
@testable import DifKit

final class CommitEmojiTests: XCTestCase {
    func testShortcodes() {
        XCTAssertEqual(CommitEmoji.display("fix: :bug::sparkles: 修复\n:+1: :heart: :technologist:"), "fix: 🐛✨ 修复\n👍 ❤️ 🧑‍💻")
        XCTAssertEqual(CommitEmoji.display(":unknown: :thumbsup: :unfinished"), ":unknown: 👍 :unfinished")
        XCTAssertEqual(CommitEmoji.display(":bug:bug:"), "🐛bug:")
        for raw in ["", "✨ 原文", "https://host:8080/a 12:34:56", ":unknown:", "a::missing_alias:"] {
            XCTAssertEqual(CommitEmoji.display(raw), raw)
        }
    }
}
