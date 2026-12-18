import AppKit
import XCTest
@testable import DifKit

/// Folding code by its structure (#114): the blocks found by indentation, how a fold of one keeps the two sides of a
/// comparison level, how it joins unchanged code folded away (#22), and how the canvas folds and unfolds them. The
/// same texts are tested on Windows and Linux (`code_blocks.rs`).
final class CodeBlockTests: XCTestCase {
    private func blocks(_ text: String) -> [CodeBlock] {
        CodeBlock.find(text.components(separatedBy: "\n"))
    }

    private func block(_ header: Int, _ hidden: Range<Int>, _ closer: Int? = nil) -> CodeBlock {
        CodeBlock(header: header, hidden: hidden, closer: closer)
    }

    func testBracesFoldUpToTheirClosingLine() {
        // Kotlin: the function and the class fold; the loop holds one line, which a bar would not save room on.
        let kotlin = """
            class Cart {
                fun total(): Int {
                    var sum = 0
                    for (item in items) {
                        sum += item.price
                    }
                    return sum
                }
            }
            """
        XCTAssertEqual(blocks(kotlin), [block(0, 1..<8, 8), block(1, 2..<7, 7)])
        // Java with the brace on a line of its own, and `} else {`, which closes one block and starts the next.
        let java = """
            void f(int x)
            {
                if (x > 0) {
                    a();
                    b();
                } else {
                    c();
                    d();
                }
            }
            """
        XCTAssertEqual(blocks(java), [block(1, 2..<9, 9), block(2, 3..<5, 5), block(5, 6..<8, 8)])
        // Swift: a chain of calls folds behind its first line, with nothing to close it.
        XCTAssertEqual(blocks("let total = items\n    .map { $0.price }\n    .reduce(0, +)\nprint(total)"), [block(0, 1..<3)])
        // Rust: `];` closes too.
        let rust = """
            fn main() {
                let v = vec![
                    1,
                    2,
                ];
            }
            """
        XCTAssertEqual(blocks(rust), [block(0, 1..<5, 5), block(1, 2..<4, 4)])
    }

    func testIndentationAloneFoldsPythonAndYAML() {
        // Blank lines inside a block belong to it; those at its end stay in view.
        let python = "def area(r):\n    pi = 3.14\n\n    return pi * r * r\n\n\nclass Shape:\n    pass\n    # end"
        XCTAssertEqual(blocks(python), [block(0, 1..<4), block(6, 7..<9)])
        let yaml = "build:\n  steps:\n    - run: make\n    - run: test\n  env:\n    CI: true\nname: app"
        XCTAssertEqual(blocks(yaml), [block(0, 1..<6), block(1, 2..<4)])
    }

    func testATabGoesToTheNextStopOfFour() {
        XCTAssertEqual(blocks("func a() {\n\tx := 1\n    y := 2\n\t  z := 3\n}"), [block(0, 1..<4, 4)])
        XCTAssertEqual(CodeBlock.indentation("  \tq"), 4)
        XCTAssertEqual(CodeBlock.indentation("\t  x"), 6)
        XCTAssertNil(CodeBlock.indentation("\t\t"))
        XCTAssertNil(CodeBlock.indentation(""))
    }

    func testWordsAndTagsClose() {
        let text = "def greet(name)\n  puts \"Hi\"\n  puts name\nend\n<div>\n    <p>a</p>\n    <p>b</p>\n</div>"
        XCTAssertEqual(blocks(text), [block(0, 1..<3, 3), block(4, 5..<7, 7)])
        for closing in ["}", ")", "]", "end", "  end;", "</a>", "});"] { XCTAssertTrue(CodeBlock.closes(closing), closing) }
        for other in ["endpoint = 1", "x}", "<a>", "ending", ""] { XCTAssertFalse(CodeBlock.closes(other), other) }
        // A closing line indented deeper than the first line is inside the block; trailing blank lines are not.
        XCTAssertEqual(blocks("if (x) {\n    a();\n    b();\n    }\n"), [block(0, 1..<4)])
    }

    func testTheBlockAroundALine() {
        let found = blocks("class Cart {\n    fun total(): Int {\n        var sum = 0\n        return sum\n    }\n}")
        XCTAssertEqual(CodeBlock.innermost(at: 2, in: found)?.header, 1)
        XCTAssertEqual(CodeBlock.innermost(at: 4, in: found)?.header, 1, "its closing line is the block's")
        XCTAssertEqual(CodeBlock.innermost(at: 2, in: found, where: { $0.header != 1 })?.header, 0)
        XCTAssertEqual(CodeBlock.innermost(at: 5, in: found)?.header, 0)
        XCTAssertNil(CodeBlock.innermost(at: 6, in: found))
        XCTAssertEqual(CodeBlock.block(startingAt: 1, in: found)?.hidden, 2..<4)
        XCTAssertNil(CodeBlock.block(startingAt: 2, in: found))
    }

    // MARK: Folds

    /// The old and new `total`: one line of the loop became two.
    private static let old = ["fun total(): Int {", "    var sum = 0", "    for (item in items) {", "        sum += item.price",
                              "    }", "    return sum", "}", "fun count() = items.size"]
    private static let new = ["fun total(): Int {", "    var sum = 0", "    for (item in items) {",
                              "        sum += item.price * item.quantity", "        log(sum)", "    }", "    return sum", "}",
                              "fun count() = items.size"]

    private func comparison(tail: [String] = []) -> DiffDocument {
        DiffDocument(left: TextBuffer(lines: Self.old + tail), right: TextBuffer(lines: Self.new + tail),
                     hunks: [Hunk(leftStart: 3, leftCount: 1, rightStart: 3, rightCount: 2)], language: .detect(path: "Cart.kt"))
    }

    private func parts(_ doc: DiffDocument, _ mode: CodeCanvasView.Mode, _ keys: Set<CodeBlock.Key>) -> [Fold.Part] {
        Fold.blockParts(doc, mode: mode, folded: keys) { CodeBlock.find(doc.buffer($0).lines) }
    }

    func testAFoldedBlockKeepsBothSidesLevel() {
        let doc = comparison()
        let right = CodeBlock.Key(side: .right, header: 0)
        // The new side's body, and alongside it the old side's: from the line after the first to the `}`.
        let blockParts = parts(doc, .sideBySide, [right])
        XCTAssertEqual(blockParts, [Fold.Part(rows: [1..<6, 1..<7], lines: 1..<7, block: right)])
        let folds = Fold.merged([], blockParts, doc: doc, mode: .sideBySide)
        XCTAssertEqual(folds.map(\.rows), [[1..<6, 1..<7]])
        XCTAssertEqual(folds.first?.change, .modified, "the change inside colours the bar")
        let layout = WrapLayout()
        layout.build(doc, mode: .sideBySide, folds: folds)
        // Each side: its first line, the bar, its `}` and the next function.
        XCTAssertEqual(layout.paneTotal(.left), 4)
        XCTAssertEqual(layout.paneTotal(.right), 4)
        XCTAssertEqual(layout.total, 4)
        XCTAssertEqual(layout.foldBar(.left, row: 1), 0)
        XCTAssertEqual(layout.foldBar(.right, row: 1), 0)
        XCTAssertEqual(layout.top(.left, 6), 2)
        XCTAssertEqual(layout.top(.right, 7), 2)
        XCTAssertEqual(layout.panePositions(doc, forUnit: 3).left, layout.panePositions(doc, forUnit: 3).right)
        // Folded on the old side too, the same rows: one fold of two parts, both of which its bar opens.
        let both = Fold.merged([], parts(doc, .sideBySide, [right, CodeBlock.Key(side: .left, header: 0)]), doc: doc, mode: .sideBySide)
        XCTAssertEqual(both.map(\.rows), [[1..<6, 1..<7]])
        XCTAssertEqual(both.first?.outerParts.count, 2)
    }

    func testAFoldedBlockInTheOtherViews() {
        let doc = comparison()
        let right = CodeBlock.Key(side: .right, header: 0)
        // Unified: the rows after the first line's, the removed line among them, up to the `}`'s.
        let unified = Fold.merged([], parts(doc, .unified, [right]), doc: doc, mode: .unified)
        XCTAssertEqual(unified.map(\.rows), [[1..<8, 1..<8]])
        XCTAssertEqual(unified.map(\.lines), [1..<7])
        XCTAssertEqual(unified.first?.change, .modified)
        // A file on its own folds on its only side; the left side's blocks are not there.
        let plain = DiffDocument(left: .empty, right: TextBuffer(lines: Self.new), hunks: [], language: .detect(path: "Cart.kt"), isPlainFile: true)
        XCTAssertEqual(parts(plain, .single, [right, CodeBlock.Key(side: .left, header: 0)]),
                       [Fold.Part(rows: [1..<7, 1..<7], lines: 1..<7, block: right)])
        // A block that is not there any more folds nothing.
        XCTAssertEqual(parts(plain, .single, [CodeBlock.Key(side: .right, header: 1)]), [])
    }

    func testABlockJoinsUnchangedCodeAroundIt() {
        // Thirty unchanged lines after the change, with a function among them, fold away with three kept.
        let tail = ["fun later() {", "    one()", "    two()", "}"] + (0..<26).map { "val v\($0) = \($0)" }
        let doc = comparison(tail: tail)
        let unchanged = Fold.folds(doc, mode: .sideBySide, context: 3, expanded: [])
        XCTAssertEqual(unchanged.map(\.lines), [8..<39])
        let later = CodeBlock.Key(side: .right, header: 9)
        let folds = Fold.merged(unchanged, parts(doc, .sideBySide, [later]), doc: doc, mode: .sideBySide)
        XCTAssertEqual(folds.map(\.rows), [[7..<38, 8..<39]])
        XCTAssertNil(folds.first?.change)
        XCTAssertTrue(folds.first?.holdsBlocks == true)
        // Its bar opens the unchanged code and leaves the function folded inside it.
        XCTAssertEqual(folds.first?.outerParts.map(\.block), [nil])
        // Apart, they stay two folds.
        let total = Fold.merged(unchanged, parts(doc, .sideBySide, [CodeBlock.Key(side: .right, header: 0)]), doc: doc, mode: .sideBySide)
        XCTAssertEqual(total.map(\.rows), [[1..<6, 1..<7], [7..<38, 8..<39]])
    }

    // MARK: The canvas

    @MainActor
    private func canvas(showing doc: DiffDocument, mode: CodeCanvasView.Mode) -> (CodeScrollContainer, CodeCanvasView, NSWindow) {
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        container.show(doc, mode: mode, preserveScroll: false)
        container.canvas.flush()
        return (container, container.canvas, window)
    }

    @MainActor
    func testTheCanvasFoldsBlocksOfAFile() {
        let lines = ["class Cart {", "    fun total(): Int {", "        var sum = 0", "        for (item in items) {",
                     "            sum += item.price", "        }", "        return sum", "    }", "}"]
        let doc = DiffDocument(left: .empty, right: TextBuffer(lines: lines), hunks: [], language: .detect(path: "Cart.kt"), isPlainFile: true)
        let (container, canvas, window) = canvas(showing: doc, mode: .single)
        defer { window.close() }
        let full = canvas.documentSize(viewport: CGSize(width: 900, height: 10)).height
        XCTAssertEqual(canvas.folds, [], "nothing folds by itself")

        // The caret inside `total`: ⌘- folds it and the caret goes to the end of its first line.
        canvas.selection = TextSelection(pane: .right, anchor: TextPosition(row: 4, column: 2), head: TextPosition(row: 4, column: 2))
        canvas.foldBlockAtCaret()
        XCTAssertEqual(canvas.folds.map(\.lines), [2..<7])
        XCTAssertEqual(canvas.selection?.head, TextPosition(row: 1, column: 22))
        XCTAssertLessThan(canvas.documentSize(viewport: CGSize(width: 900, height: 10)).height, full)
        XCTAssertEqual(canvas.lineStepping(from: 1, by: 1), 7, "down passes over the fold")
        // Again: the class around it.
        canvas.foldBlockAtCaret()
        XCTAssertEqual(canvas.folds.map(\.lines), [1..<8])
        XCTAssertEqual(canvas.selection?.head, TextPosition(row: 0, column: 12))
        // ⌘= on the class's line unfolds the class; `total` is still folded inside.
        canvas.unfoldBlockAtCaret()
        XCTAssertEqual(canvas.folds.map(\.lines), [2..<7])

        // A caret put inside a fold, a search hit or a line jumped to opens it.
        canvas.selection = TextSelection(pane: .right, anchor: TextPosition(row: 3, column: 0), head: TextPosition(row: 3, column: 0))
        XCTAssertEqual(canvas.folds, [])
        canvas.foldAllBlocks()
        XCTAssertEqual(canvas.folds.map(\.lines), [1..<8])
        XCTAssertEqual(canvas.selection?.head, TextPosition(row: 0, column: 12), "out of what folded")
        XCTAssertTrue(canvas.unfold(line: 4, side: .right))
        XCTAssertEqual(canvas.folds, [], "the search hit's blocks open, and so the line shows")
        canvas.foldAllBlocks()
        canvas.unfoldAllBlocks()
        XCTAssertEqual(canvas.folds, [])
        XCTAssertEqual(canvas.documentSize(viewport: CGSize(width: 900, height: 10)).height, full)

        // A click on the arrow beside a line number folds its block, and another unfolds it.
        canvas.selection = nil
        container.layoutSubtreeIfNeeded()
        canvas.flush()
        guard let point = canvas.arrowPoint(line: 1, side: .right) else { return XCTFail("no arrow for `total`") }
        func click() {
            let location = canvas.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                type == .leftMouseDown ? canvas.handleMouseDown(event) : canvas.handleMouseUp(event)
            }
        }
        click()
        XCTAssertEqual(canvas.folds.map(\.lines), [2..<7])
        XCTAssertEqual(canvas.selection, nil, "the arrow selects nothing")
        click()
        XCTAssertEqual(canvas.folds, [])
        XCTAssertNil(canvas.arrowPoint(line: 2, side: .right), "a line that starts no block has no arrow")

        // Another file starts with nothing folded; the same file again keeps its folds.
        canvas.toggleBlock(at: 1, pane: .right)
        container.show(doc, mode: .single, preserveScroll: true)
        XCTAssertEqual(canvas.folds.map(\.lines), [2..<7])
        container.show(doc, mode: .single, preserveScroll: false)
        XCTAssertEqual(canvas.folds, [])
    }

    @MainActor
    func testFoldsFollowEdits() throws {
        let lines = ["fun a() {", "    one()", "    two()", "}", "fun b() {", "    three()", "    four()", "}"]
        let doc = DiffDocument(left: .empty, right: TextBuffer(lines: lines), hunks: [], language: .detect(path: "a.kt"), isPlainFile: true)
        doc.editing = EditInfo(fingerprint: TextCodec.fingerprint(Data((lines.joined(separator: "\n") + "\n").utf8)))
        let (_, canvas, window) = canvas(showing: doc, mode: .single)
        defer { window.close() }
        canvas.editor = try XCTUnwrap(EditorSession(document: doc, root: URL(fileURLWithPath: "/tmp"), path: "a.kt", ignoreWhitespace: false))
        canvas.toggleBlock(at: 4, pane: .right)
        XCTAssertEqual(canvas.folds.map(\.lines), [5..<7])
        // A line typed in above: the fold moves down with its block.
        canvas.placeCaret(line: 0, column: 0)
        canvas.insertText("// note\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(canvas.folds.map(\.lines), [6..<8])
    }

    @MainActor
    func testTheCanvasFoldsBlocksOfAComparison() {
        let (_, canvas, window) = canvas(showing: comparison(), mode: .sideBySide)
        defer { window.close() }
        canvas.toggleBlock(at: 0, pane: .right)
        XCTAssertEqual(canvas.folds.map(\.rows), [[1..<6, 1..<7]])
        XCTAssertEqual(canvas.folds.first?.change, .modified)
        // With unchanged code folded too, the two join where they meet and part again.
        canvas.foldsUnchanged = true
        XCTAssertEqual(canvas.folds.map(\.rows), [[1..<6, 1..<7]], "the change's context reaches the block")
        canvas.foldsUnchanged = false
        // The old side's `total` went with it: a click on its arrow, which shows it folded, opens the fold.
        canvas.toggleBlock(at: 0, pane: .left)
        XCTAssertEqual(canvas.folds, [])
        XCTAssertEqual(canvas.foldedBlocks, [])
        canvas.toggleBlock(at: 0, pane: .right)
        // A search hit on the old side inside the fold opens it.
        XCTAssertTrue(canvas.unfold(line: 3, side: .left))
        XCTAssertEqual(canvas.folds, [])
        // In the unified view, a fold covers the old side's lines inside the block as well.
        canvas.setMode(.unified)
        canvas.toggleBlock(at: 0, pane: .right)
        XCTAssertEqual(canvas.folds.map(\.rows), [[1..<8, 1..<8]])
        canvas.unfoldAllBlocks()
        XCTAssertEqual(canvas.folds, [])
    }
}
