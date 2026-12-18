//! Blocks of code that fold away behind their first line (#114).
//!
//! Blocks are found the way VS Code finds them in a file it has no grammar for, by indentation alone: a line followed
//! by lines indented deeper starts a block, which runs on to the last of them before the next line indented no deeper
//! than its first. Blank lines among them belong to it; blank lines at its end do not. The line that ends a block by
//! closing it at its first line's indentation (`}`, `)`, `]`, `end`, `</div>`) stays in view, so a folded function
//! shows as its first line, the fold's bar and its `}`.

use std::ops::Range;

use crate::diff::Side;

/// Columns a tab goes on to the next multiple of, as the code views draw tabs.
pub const TAB_WIDTH: usize = 4;

/// Blocks that would hide fewer lines than this are not blocks: a bar in place of so few would save no room.
pub const LEAST: usize = 2;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CodeBlock {
    /// The line it starts on, which stays in view when it folds.
    pub header: usize,
    /// The lines that fold away.
    pub hidden: Range<usize>,
    /// The line after them that closes the block at its first line's indentation, when one does.
    pub closer: Option<usize>,
}

/// A block folded by hand, by the side it is on and the line it starts on there.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct BlockKey {
    pub side: Side,
    pub header: usize,
}

impl CodeBlock {
    /// Its last line: the one that closes it, or else the last that folds away.
    pub fn last_line(&self) -> usize {
        self.closer.unwrap_or(self.hidden.end - 1)
    }

    /// Whether a line is one of its own, from its first line to the one that closes it.
    pub fn holds(&self, line: usize) -> bool {
        self.header <= line && line <= self.last_line()
    }
}

/// The blocks of a text, in order of their first lines.
pub fn find<S: AsRef<str>>(lines: &[S]) -> Vec<CodeBlock> {
    let mut blocks = Vec::new();
    // The lines that may still start a block, each indented deeper than the one before: (line, indentation).
    let mut open: Vec<(usize, usize)> = Vec::new();
    let mut last_text = 0;
    let close = |blocks: &mut Vec<CodeBlock>, start: (usize, usize), next: Option<(usize, usize)>, last_text: usize| {
        let hidden = start.0 + 1..last_text + 1;
        if hidden.len() < LEAST {
            return;
        }
        let closer = next.filter(|&(line, indent)| indent == start.1 && closes(lines[line].as_ref())).map(|(line, _)| line);
        blocks.push(CodeBlock { header: start.0, hidden, closer });
    };
    for (index, line) in lines.iter().enumerate() {
        let Some(indent) = indentation(line.as_ref()) else { continue };
        while let Some(&top) = open.last() {
            if indent > top.1 {
                break;
            }
            open.pop();
            close(&mut blocks, top, Some((index, indent)), last_text);
        }
        open.push((index, indent));
        last_text = index;
    }
    while let Some(top) = open.pop() {
        close(&mut blocks, top, None, last_text);
    }
    blocks.sort_by_key(|b| b.header);
    blocks
}

/// How far a line is indented, in columns, a tab taking it on to the next multiple of `TAB_WIDTH`; None for a line
/// with nothing but white space on it.
pub fn indentation(line: &str) -> Option<usize> {
    let mut columns = 0;
    for b in line.bytes() {
        match b {
            b' ' => columns += 1,
            b'\t' => columns += TAB_WIDTH - columns % TAB_WIDTH,
            0x0B | 0x0C | b'\r' => {}
            _ => return Some(columns),
        }
    }
    None
}

/// Whether a line starts by closing something: `}`, `)`, `]`, the word `end`, or a closing tag.
pub fn closes(line: &str) -> bool {
    match line.trim_start_matches([' ', '\t']).as_bytes() {
        [b'}' | b')' | b']', ..] | [b'<', b'/', ..] | [b'e', b'n', b'd'] => true,
        [b'e', b'n', b'd', next, ..] => !(next.is_ascii_alphanumeric() || *next == b'_' || *next >= 0x80),
        _ => false,
    }
}

/// The block that starts on `line`, from blocks in order.
pub fn starting_at(blocks: &[CodeBlock], line: usize) -> Option<&CodeBlock> {
    blocks.binary_search_by_key(&line, |b| b.header).ok().map(|i| &blocks[i])
}

/// The innermost block whose lines take in `line`, of those `accept` lets through, from blocks in order.
pub fn innermost(blocks: &[CodeBlock], line: usize, accept: impl Fn(&CodeBlock) -> bool) -> Option<&CodeBlock> {
    let end = blocks.partition_point(|b| b.header <= line);
    // Blocks nest, so of those around the line, the one that starts last is the innermost.
    blocks[..end].iter().rev().find(|b| b.holds(line) && accept(b))
}

#[cfg(test)]
mod tests {
    use super::*;

    // The same texts as the Mac's CodeBlockTests.

    fn blocks(text: &str) -> Vec<CodeBlock> {
        find(&text.split('\n').collect::<Vec<_>>())
    }

    fn block(header: usize, hidden: Range<usize>, closer: Option<usize>) -> CodeBlock {
        CodeBlock { header, hidden, closer }
    }

    #[test]
    fn braces_fold_up_to_their_closing_line() {
        // Kotlin: the function and the class fold; the loop holds one line, which a bar would not save room on.
        let kotlin = "class Cart {\n    fun total(): Int {\n        var sum = 0\n        for (item in items) {\n            sum += item.price\n        }\n        return sum\n    }\n}";
        assert_eq!(blocks(kotlin), vec![block(0, 1..8, Some(8)), block(1, 2..7, Some(7))]);
        // Java with the brace on a line of its own, and `} else {`, which closes one block and starts the next.
        let java = "void f(int x)\n{\n    if (x > 0) {\n        a();\n        b();\n    } else {\n        c();\n        d();\n    }\n}";
        assert_eq!(blocks(java), vec![block(1, 2..9, Some(9)), block(2, 3..5, Some(5)), block(5, 6..8, Some(8))]);
        // Swift: a chain of calls folds behind its first line, with nothing to close it.
        assert_eq!(blocks("let total = items\n    .map { $0.price }\n    .reduce(0, +)\nprint(total)"), vec![block(0, 1..3, None)]);
        // Rust: `];` closes too.
        let rust = "fn main() {\n    let v = vec![\n        1,\n        2,\n    ];\n}";
        assert_eq!(blocks(rust), vec![block(0, 1..5, Some(5)), block(1, 2..4, Some(4))]);
    }

    #[test]
    fn indentation_alone_folds_python_and_yaml() {
        // Blank lines inside a block belong to it; those at its end stay in view.
        let python = "def area(r):\n    pi = 3.14\n\n    return pi * r * r\n\n\nclass Shape:\n    pass\n    # end";
        assert_eq!(blocks(python), vec![block(0, 1..4, None), block(6, 7..9, None)]);
        let yaml = "build:\n  steps:\n    - run: make\n    - run: test\n  env:\n    CI: true\nname: app";
        assert_eq!(blocks(yaml), vec![block(0, 1..6, None), block(1, 2..4, None)]);
    }

    #[test]
    fn a_tab_goes_to_the_next_stop_of_four() {
        assert_eq!(blocks("func a() {\n\tx := 1\n    y := 2\n\t  z := 3\n}"), vec![block(0, 1..4, Some(4))]);
        assert_eq!(indentation("  \tq"), Some(4));
        assert_eq!(indentation("\t  x"), Some(6));
        assert_eq!(indentation("\t\t"), None);
        assert_eq!(indentation(""), None);
    }

    #[test]
    fn words_and_tags_close() {
        let text = "def greet(name)\n  puts \"Hi\"\n  puts name\nend\n<div>\n    <p>a</p>\n    <p>b</p>\n</div>";
        assert_eq!(blocks(text), vec![block(0, 1..3, Some(3)), block(4, 5..7, Some(7))]);
        for closing in ["}", ")", "]", "end", "  end;", "</a>", "});"] {
            assert!(closes(closing), "{closing}");
        }
        for other in ["endpoint = 1", "x}", "<a>", "ending", ""] {
            assert!(!closes(other), "{other}");
        }
        // A closing line indented deeper than the first line is inside the block; trailing blank lines are not.
        assert_eq!(blocks("if (x) {\n    a();\n    b();\n    }\n"), vec![block(0, 1..4, None)]);
    }

    #[test]
    fn the_block_around_a_line() {
        let found = blocks("class Cart {\n    fun total(): Int {\n        var sum = 0\n        return sum\n    }\n}");
        assert_eq!(innermost(&found, 2, |_| true).map(|b| b.header), Some(1));
        assert_eq!(innermost(&found, 4, |_| true).map(|b| b.header), Some(1), "its closing line is the block's");
        assert_eq!(innermost(&found, 2, |b| b.header != 1).map(|b| b.header), Some(0));
        assert_eq!(innermost(&found, 5, |_| true).map(|b| b.header), Some(0));
        assert_eq!(innermost(&found, 6, |_| true), None);
        assert_eq!(starting_at(&found, 1).map(|b| b.hidden.clone()), Some(2..4));
        assert_eq!(starting_at(&found, 2), None);
    }
}
