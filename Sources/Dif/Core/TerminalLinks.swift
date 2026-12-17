import Foundation

/// Web addresses in a terminal's text (#106): the one under the pointer, found in the line it is on as the program
/// wrote it, across the rows the terminal wrapped it over. ⌘-click opens it.
enum TerminalLinks {
    /// A run of cells on one row of the screen.
    struct Span: Equatable {
        var row: Int
        var column: Int
        var count: Int
    }

    /// A link on the screen: where it goes, and the cells it covers, row by row.
    struct Link: Equatable {
        var url: String
        var spans: [Span]
    }

    /// One row of the screen: its cells (the second cell of a wide character as "\0") and whether it runs on into
    /// the next row, a line the terminal wrapped.
    struct Row {
        var cells: [Character]
        var wraps: Bool
    }

    /// The web address the cell at `row`, `column` is part of, if any.
    static func url(atRow row: Int, column: Int, in rows: [Row]) -> Link? {
        guard rows.indices.contains(row) else { return nil }
        var first = row
        while first > 0, rows[first - 1].wraps { first -= 1 }
        var last = row
        while last + 1 < rows.count, rows[last].wraps { last += 1 }
        var cells: [(row: Int, column: Int, character: Character)] = []
        for r in first...last {
            for (c, character) in rows[r].cells.enumerated() { cells.append((r, c, character)) }
        }
        guard let target = cells.firstIndex(where: { $0.row == row && $0.column == column }) else { return nil }
        let text = cells.map(\.character)
        guard let range = findURLs(text).first(where: { $0.contains(target) }) else { return nil }
        var spans: [Span] = []
        for cell in cells[range] {
            if let lastSpan = spans.last, lastSpan.row == cell.row, lastSpan.column + lastSpan.count == cell.column {
                spans[spans.count - 1].count += 1
            } else {
                spans.append(Span(row: cell.row, column: cell.column, count: 1))
            }
        }
        return Link(url: String(text[range]), spans: spans)
    }

    /// The web addresses in `text`, as ranges of its characters: http:// or https:// and what follows up to a space
    /// or a character an address does not hold, less the punctuation that ends a sentence and a closing bracket
    /// opened before the address.
    static func findURLs(_ text: [Character]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func starts(_ at: Int, _ scheme: String) -> Bool {
            scheme.enumerated().allSatisfy { at + $0.offset < text.count && text[at + $0.offset] == $0.element }
        }
        var i = 0
        while i < text.count {
            let scheme: Int
            if starts(i, "https://") { scheme = 8 } else if starts(i, "http://") { scheme = 7 } else { i += 1; continue }
            // Not inside a word: "xhttp://" is no address.
            if i > 0, text[i - 1].isASCII, text[i - 1].isLetter || text[i - 1].isNumber {
                i += scheme
                continue
            }
            var end = i + scheme
            while end < text.count, isURLCharacter(text[end]) { end += 1 }
            while end > i + scheme {
                let lastCharacter = text[end - 1]
                func opened(_ open: Character, _ close: Character) -> Bool {
                    let inside = text[i..<end]
                    return inside.filter { $0 == open }.count < inside.filter { $0 == close }.count
                }
                if ".,;:!?".contains(lastCharacter) || (lastCharacter == ")" && opened("(", ")"))
                    || (lastCharacter == "]" && opened("[", "]")) {
                    end -= 1
                } else {
                    break
                }
            }
            if end > i + scheme { found.append(i..<end) }
            i = max(end, i + scheme)
        }
        return found
    }

    /// A character an address written out in a terminal holds: printable ASCII but for spaces, quotes and the
    /// brackets that usually stand around one.
    private static func isURLCharacter(_ character: Character) -> Bool {
        guard character.isASCII, let value = character.asciiValue, value > 32, value < 127 else { return false }
        return !"<>\"'`{}|\\^".contains(character)
    }
}
