import Foundation

/// A block of code that folds away behind its first line (#114).
///
/// Blocks are found the way VS Code finds them in a file it has no grammar for, by indentation alone: a line followed
/// by lines indented deeper starts a block, which runs on to the last of them before the next line indented no
/// deeper than its first. Blank lines among them belong to it; blank lines at its end do not. The line that ends a
/// block by closing it at its first line's indentation (`}`, `)`, `]`, `end`, `</div>`) stays in view, so a folded
/// function shows as its first line, the fold's bar and its `}`.
struct CodeBlock: Equatable {
    /// The line it starts on, which stays in view when it folds.
    var header: Int
    /// The lines that fold away.
    var hidden: Range<Int>
    /// The line after them that closes the block at its first line's indentation, when one does.
    var closer: Int?

    /// A block folded by hand, by the side it is on and the line it starts on there.
    struct Key: Hashable {
        var side: Side
        var header: Int
    }

    /// Its lines, from the first to the one that closes it (or the last that folds away).
    var lines: ClosedRange<Int> { header...(closer ?? (hidden.upperBound - 1)) }

    /// Columns a tab goes on to the next multiple of, as the code views draw tabs.
    static let tabWidth = 4

    /// The blocks of a text, in order of their first lines: those that hide at least `Fold.least` lines, since a bar
    /// in place of fewer would save no room.
    static func find(_ lines: [String]) -> [CodeBlock] {
        var blocks: [CodeBlock] = []
        // The lines that may still start a block, each indented deeper than the one before.
        var open: [(line: Int, indent: Int)] = []
        var lastText = -1
        func close(_ start: (line: Int, indent: Int), next: (line: Int, indent: Int)?) {
            let hidden = (start.line + 1)..<(lastText + 1)
            guard hidden.count >= Fold.least else { return }
            let closer = next.flatMap { $0.indent == start.indent && closes(lines[$0.line]) ? $0.line : nil }
            blocks.append(CodeBlock(header: start.line, hidden: hidden, closer: closer))
        }
        for (index, line) in lines.enumerated() {
            guard let indent = indentation(line) else { continue }
            while let top = open.last, indent <= top.indent {
                open.removeLast()
                close(top, next: (index, indent))
            }
            open.append((index, indent))
            lastText = index
        }
        while let top = open.popLast() { close(top, next: nil) }
        return blocks.sorted { $0.header < $1.header }
    }

    /// How far a line is indented, in columns, a tab taking it on to the next multiple of `tabWidth`; nil for a line
    /// with nothing but white space on it.
    static func indentation(_ line: String) -> Int? {
        var columns = 0
        for byte in line.utf8 {
            switch byte {
            case 0x20: columns += 1
            case 0x09: columns += tabWidth - columns % tabWidth
            case 0x0B, 0x0C, 0x0D: continue
            default: return columns
            }
        }
        return nil
    }

    /// Whether a line starts by closing something: `}`, `)`, `]`, the word `end`, or a closing tag.
    static func closes(_ line: String) -> Bool {
        let text = line.utf8.drop { $0 == 0x20 || $0 == 0x09 }
        guard let first = text.first else { return false }
        switch first {
        case UInt8(ascii: "}"), UInt8(ascii: ")"), UInt8(ascii: "]"): return true
        case UInt8(ascii: "<"): return text.dropFirst().first == UInt8(ascii: "/")
        case UInt8(ascii: "e"):
            let word = Array(text.prefix(4))
            guard word.count >= 3, word[1] == UInt8(ascii: "n"), word[2] == UInt8(ascii: "d") else { return false }
            guard word.count == 4 else { return true }
            let next = word[3]
            let identifier = (next >= 0x30 && next <= 0x39) || (next >= 0x41 && next <= 0x5A) || (next >= 0x61 && next <= 0x7A)
                || next == UInt8(ascii: "_") || next >= 0x80
            return !identifier
        default: return false
        }
    }

    /// The block that starts on `line`, from blocks in order.
    static func block(startingAt line: Int, in blocks: [CodeBlock]) -> CodeBlock? {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].header < line { lo = mid + 1 } else { hi = mid }
        }
        return lo < blocks.count && blocks[lo].header == line ? blocks[lo] : nil
    }

    /// The innermost block whose lines take in `line`, of those `accept` lets through, from blocks in order.
    static func innermost(at line: Int, in blocks: [CodeBlock], where accept: (CodeBlock) -> Bool = { _ in true }) -> CodeBlock? {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].header <= line { lo = mid + 1 } else { hi = mid }
        }
        // Blocks nest, so of those around the line, the one that starts last is the innermost.
        for block in blocks[..<lo].reversed() where block.lines.contains(line) && accept(block) { return block }
        return nil
    }
}
