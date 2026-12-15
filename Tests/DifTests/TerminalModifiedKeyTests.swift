import AppKit
import XCTest
@testable import DifKit

/// Arrow keys with ⇧, ⌥ or ⌃ reach the program as xterm sends them, so ⇧← (Codex's "answer") is told from ←.
final class TerminalModifiedKeyTests: XCTestCase {
    private func key(_ code: Int, _ flags: NSEvent.ModifierFlags, optionAsMeta: Bool = true) -> String? {
        let characters = String(UnicodeScalar(UInt32(code))!)
        return DifTerminalView.modifiedKey(characters, flags: flags.union([.function, .numericPad]), optionAsMeta: optionAsMeta)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    func testShiftOptionAndControlArrowsAreSentAsXtermDoes() {
        XCTAssertEqual(key(NSLeftArrowFunctionKey, .shift), "\u{1b}[1;2D")
        XCTAssertEqual(key(NSRightArrowFunctionKey, .shift), "\u{1b}[1;2C")
        XCTAssertEqual(key(NSUpArrowFunctionKey, .shift), "\u{1b}[1;2A")
        XCTAssertEqual(key(NSDownArrowFunctionKey, .shift), "\u{1b}[1;2B")
        XCTAssertEqual(key(NSUpArrowFunctionKey, .option), "\u{1b}[1;3A")
        XCTAssertEqual(key(NSDownArrowFunctionKey, .control), "\u{1b}[1;5B")
        XCTAssertEqual(key(NSLeftArrowFunctionKey, [.shift, .control]), "\u{1b}[1;6D")
        XCTAssertEqual(key(NSRightArrowFunctionKey, [.shift, .option]), "\u{1b}[1;4C")
        XCTAssertEqual(key(NSHomeFunctionKey, .shift), "\u{1b}[1;2H")
        XCTAssertEqual(key(NSEndFunctionKey, .control), "\u{1b}[1;5F")
    }

    func testKeysThatAlreadyWorkAreLeftAlone() {
        XCTAssertNil(key(NSLeftArrowFunctionKey, []), "a plain arrow follows the program's cursor mode")
        XCTAssertNil(key(NSLeftArrowFunctionKey, .option), "⌥← moves by word, ESC b")
        XCTAssertNil(key(NSRightArrowFunctionKey, .option))
        XCTAssertEqual(key(NSLeftArrowFunctionKey, .option, optionAsMeta: false), "\u{1b}[1;3D")
        XCTAssertNil(key(NSLeftArrowFunctionKey, [.command, .option]), "⌥⌘← switches project tabs")
        XCTAssertNil(key(NSLeftArrowFunctionKey, [.command, .shift]))
        XCTAssertNil(DifTerminalView.modifiedKey("a", flags: .shift, optionAsMeta: true))
        XCTAssertNil(key(NSF5FunctionKey, .shift))
    }
}
