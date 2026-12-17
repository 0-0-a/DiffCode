import XCTest
@testable import DifKit

/// Web addresses in the terminal (#106), found as the Windows and Linux terminal finds them.
final class TerminalLinkTests: XCTestCase {
    private func urls(_ text: String) -> [String] {
        let characters = Array(text)
        return TerminalLinks.findURLs(characters).map { String(characters[$0]) }
    }

    /// What a development server prints, and addresses inside sentences, brackets and quotes.
    func testFindsAddressesInText() {
        XCTAssertEqual(urls("  ➜  Local:   http://localhost:5173/"), ["http://localhost:5173/"])
        XCTAssertEqual(urls("Network: http://192.168.1.20:5173/ and https://example.com/a?b=1&c=2#d."),
                       ["http://192.168.1.20:5173/", "https://example.com/a?b=1&c=2#d"])
        XCTAssertEqual(urls("(see https://example.com/docs)"), ["https://example.com/docs"])
        XCTAssertEqual(urls("https://en.wikipedia.org/wiki/Rust_(programming_language)"),
                       ["https://en.wikipedia.org/wiki/Rust_(programming_language)"])
        XCTAssertEqual(urls("[link](https://example.com/x)"), ["https://example.com/x"])
        XCTAssertEqual(urls("open \"https://example.com/q\", then"), ["https://example.com/q"])
        XCTAssertEqual(urls("<https://example.com/>"), ["https://example.com/"])
        // Chinese punctuation after an address ends it.
        XCTAssertEqual(urls("访问 http://localhost:3000/，然后刷新"), ["http://localhost:3000/"])
        XCTAssertEqual(urls("xhttp://example.com http:// https://"), [])
        XCTAssertEqual(urls("ftp://example.com and plain text"), [])
    }

    private func screen(_ lines: [(String, Bool)], columns: Int) -> [TerminalLinks.Row] {
        lines.map { text, wraps in
            var cells = Array(text.prefix(columns))
            cells += Array(repeating: " ", count: columns - cells.count)
            return TerminalLinks.Row(cells: cells, wraps: wraps)
        }
    }

    /// The address under the pointer, with the cells to underline; none beside it.
    func testTheAddressUnderThePointer() {
        let rows = screen([("Local: http://localhost:5173/ ok", false)], columns: 40)
        let link = TerminalLinks.url(atRow: 0, column: 10, in: rows)
        XCTAssertEqual(link?.url, "http://localhost:5173/")
        XCTAssertEqual(link?.spans, [.init(row: 0, column: 7, count: 22)])
        XCTAssertNil(TerminalLinks.url(atRow: 0, column: 3, in: rows))
        XCTAssertNil(TerminalLinks.url(atRow: 0, column: 30, in: rows))
        XCTAssertNil(TerminalLinks.url(atRow: 3, column: 0, in: rows))
    }

    /// A long address the terminal wrapped is one address, whichever of its rows the pointer is on; a row that does
    /// not run on ends it.
    func testAnAddressWrappedOverRows() {
        let rows = screen([("see https://exam", true), ("ple.com/long/pat", true), ("h?q=1 done", false), ("https://next.org", false)],
                          columns: 16)
        let link = TerminalLinks.url(atRow: 1, column: 3, in: rows)
        XCTAssertEqual(link?.url, "https://example.com/long/path?q=1")
        XCTAssertEqual(link?.spans, [.init(row: 0, column: 4, count: 12), .init(row: 1, column: 0, count: 16), .init(row: 2, column: 0, count: 5)])
        XCTAssertEqual(TerminalLinks.url(atRow: 0, column: 6, in: rows), link)
        XCTAssertEqual(TerminalLinks.url(atRow: 3, column: 2, in: rows)?.url, "https://next.org")
        let unwrapped = screen([("see https://exam", false), ("ple.com/long/pat", false)], columns: 16)
        XCTAssertEqual(TerminalLinks.url(atRow: 0, column: 6, in: unwrapped)?.url, "https://exam")
    }

    /// A wide character's second cell is no part of an address.
    func testWideCharactersEndAnAddress() {
        let rows = [TerminalLinks.Row(cells: Array("http://a.com/中\0x"), wraps: false)]
        XCTAssertEqual(TerminalLinks.url(atRow: 0, column: 2, in: rows)?.url, "http://a.com/")
    }
}
