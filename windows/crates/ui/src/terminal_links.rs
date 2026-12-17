//! Web addresses in a terminal's text (#106): the one under the pointer, found in the line it is on as the
//! program wrote it, across the rows the terminal wrapped it over. Ctrl+click (⌘-click on the Mac) opens it.

/// A link on the screen: where it goes, and the cells it covers, row by row (row, first column, columns).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Link {
    pub url: String,
    pub spans: Vec<(usize, usize, usize)>,
}

/// The web address the cell at `row`, `col` is part of, if any. `rows` holds each row of the screen: its cells (the
/// second cell of a wide character as '\0') and whether it runs on into the next row, a line the terminal wrapped.
pub fn url_at(rows: &[(Vec<char>, bool)], row: usize, col: usize) -> Option<Link> {
    if row >= rows.len() {
        return None;
    }
    let mut first = row;
    while first > 0 && rows[first - 1].1 {
        first -= 1;
    }
    let mut last = row;
    while last + 1 < rows.len() && rows[last].1 {
        last += 1;
    }
    let cells: Vec<(usize, usize, char)> =
        (first..=last).flat_map(|r| rows[r].0.iter().enumerate().map(move |(c, &ch)| (r, c, ch))).collect();
    let target = cells.iter().position(|&(r, c, _)| r == row && c == col)?;
    let text: Vec<char> = cells.iter().map(|&(_, _, ch)| ch).collect();
    let (start, end) = find_urls(&text).into_iter().find(|&(start, end)| (start..end).contains(&target))?;
    let mut spans: Vec<(usize, usize, usize)> = Vec::new();
    for &(r, c, _) in &cells[start..end] {
        match spans.last_mut() {
            Some((sr, sc, w)) if *sr == r && *sc + *w == c => *w += 1,
            _ => spans.push((r, c, 1)),
        }
    }
    Some(Link { url: text[start..end].iter().collect(), spans })
}

/// The web addresses in `text`, as ranges of its characters: http:// or https:// and what follows up to a space or
/// a character an address does not hold, less the punctuation that ends a sentence and a closing bracket opened
/// before the address.
pub fn find_urls(text: &[char]) -> Vec<(usize, usize)> {
    let mut found = Vec::new();
    let starts = |at: usize, scheme: &str| scheme.chars().enumerate().all(|(k, c)| text.get(at + k) == Some(&c));
    let mut i = 0;
    while i < text.len() {
        let scheme = if starts(i, "https://") {
            8
        } else if starts(i, "http://") {
            7
        } else {
            i += 1;
            continue;
        };
        // Not inside a word: "xhttp://" is no address.
        if i > 0 && text[i - 1].is_ascii_alphanumeric() {
            i += scheme;
            continue;
        }
        let mut end = i + scheme;
        while end < text.len() && is_url_char(text[end]) {
            end += 1;
        }
        loop {
            if end == i + scheme {
                break;
            }
            let last = text[end - 1];
            let opened = |open: char, close: char| {
                let inside = &text[i..end];
                inside.iter().filter(|&&c| c == open).count() < inside.iter().filter(|&&c| c == close).count()
            };
            if ".,;:!?".contains(last) || (last == ')' && opened('(', ')')) || (last == ']' && opened('[', ']')) {
                end -= 1;
            } else {
                break;
            }
        }
        if end > i + scheme {
            found.push((i, end));
        }
        i = end.max(i + scheme);
    }
    found
}

/// A character an address written out in a terminal holds: printable ASCII but for spaces, quotes and the
/// brackets that usually stand around one.
fn is_url_char(c: char) -> bool {
    c.is_ascii_graphic() && !"<>\"'`{}|\\^".contains(c)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn urls(text: &str) -> Vec<String> {
        let chars: Vec<char> = text.chars().collect();
        find_urls(&chars).into_iter().map(|(s, e)| chars[s..e].iter().collect()).collect()
    }

    /// What a development server prints, and addresses inside sentences, brackets and quotes.
    #[test]
    fn finds_addresses_in_text() {
        assert_eq!(urls("  ➜  Local:   http://localhost:5173/"), ["http://localhost:5173/"]);
        assert_eq!(urls("Network: http://192.168.1.20:5173/ and https://example.com/a?b=1&c=2#d."), [
            "http://192.168.1.20:5173/",
            "https://example.com/a?b=1&c=2#d"
        ]);
        assert_eq!(urls("(see https://example.com/docs)"), ["https://example.com/docs"]);
        assert_eq!(urls("https://en.wikipedia.org/wiki/Rust_(programming_language)"), [
            "https://en.wikipedia.org/wiki/Rust_(programming_language)"
        ]);
        assert_eq!(urls("[link](https://example.com/x)"), ["https://example.com/x"]);
        assert_eq!(urls("open \"https://example.com/q\", then"), ["https://example.com/q"]);
        assert_eq!(urls("<https://example.com/>"), ["https://example.com/"]);
        // Chinese punctuation after an address ends it.
        assert_eq!(urls("访问 http://localhost:3000/，然后刷新"), ["http://localhost:3000/"]);
        assert!(urls("xhttp://example.com http:// https://").is_empty());
        assert!(urls("ftp://example.com and plain text").is_empty());
    }

    fn screen(lines: &[(&str, bool)], columns: usize) -> Vec<(Vec<char>, bool)> {
        lines
            .iter()
            .map(|&(text, wraps)| {
                let mut cells: Vec<char> = text.chars().collect();
                cells.resize(columns, ' ');
                (cells, wraps)
            })
            .collect()
    }

    /// The address under the pointer, with the cells to underline; none beside it.
    #[test]
    fn the_address_under_the_pointer() {
        let rows = screen(&[("Local: http://localhost:5173/ ok", false)], 40);
        let link = url_at(&rows, 0, 10).unwrap();
        assert_eq!(link.url, "http://localhost:5173/");
        assert_eq!(link.spans, [(0, 7, 22)]);
        assert!(url_at(&rows, 0, 3).is_none());
        assert!(url_at(&rows, 0, 30).is_none());
        assert!(url_at(&rows, 3, 0).is_none());
    }

    /// A long address the terminal wrapped is one address, whichever of its rows the pointer is on; a row that
    /// does not run on ends it.
    #[test]
    fn an_address_wrapped_over_rows() {
        let rows = screen(&[("see https://exam", true), ("ple.com/long/pat", true), ("h?q=1 done", false), ("https://next.org", false)], 16);
        let link = url_at(&rows, 1, 3).unwrap();
        assert_eq!(link.url, "https://example.com/long/path?q=1");
        assert_eq!(link.spans, [(0, 4, 12), (1, 0, 16), (2, 0, 5)]);
        assert_eq!(url_at(&rows, 0, 6), Some(link));
        assert_eq!(url_at(&rows, 3, 2).unwrap().url, "https://next.org");
        // The same text without the wrap: the address stops at the row's end.
        let rows = screen(&[("see https://exam", false), ("ple.com/long/path", false)], 16);
        assert_eq!(url_at(&rows, 0, 6).unwrap().url, "https://exam");
    }

    /// A wide character's second cell is no part of an address.
    #[test]
    fn wide_characters_end_an_address() {
        let rows = vec![("http://a.com/中\0x".chars().collect::<Vec<char>>(), false)];
        assert_eq!(url_at(&rows, 0, 2).unwrap().url, "http://a.com/");
    }
}
