/// Expand GitHub shortcodes only for display. Keep the original text for Git operations.
enum CommitEmoji {
    private static let aliases: [Substring: Substring] = Dictionary(uniqueKeysWithValues:
        CommitEmojiData.table.split(separator: "\n").map { line in
            let pair = line.split(separator: " ", maxSplits: 1)
            return (pair[0], pair[1])
        }
    )

    static func display(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: ":")) else { return text }
        var result = ""
        var copied = text.startIndex
        var opening: String.Index?
        for index in text.indices where text[index] == ":" {
            if let start = opening, let emoji = aliases[text[text.index(after: start)..<index]] {
                result.append(contentsOf: text[copied..<start])
                result.append(contentsOf: emoji)
                copied = text.index(after: index)
                opening = nil
            } else {
                opening = index
            }
        }
        guard copied != text.startIndex else { return text }
        result.append(contentsOf: text[copied...])
        return result
    }
}
