enum SentenceBoundary {
    private static let abbreviations: Set<String> = [
        "art", "av", "dr", "dra", "etc", "ex", "fig", "pág", "prof", "profa", "sr", "sra", "srta", "tel",
    ]
    private static let closing: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]", "}"]

    static func followsSentence(prefix: String, startsDocument: Bool) -> Bool {
        guard let end = prefix.lastIndex(where: { !$0.isWhitespace }) else {
            return startsDocument || prefix.contains(where: \.isNewline)
        }
        if prefix[prefix.index(after: end)...].contains(where: \.isNewline) { return true }

        let text = prefix[...end]
        guard let punctuation = text.lastIndex(where: { !closing.contains($0) }) else { return false }
        if text[punctuation] == "!" || text[punctuation] == "?" { return true }
        guard text[punctuation] == "." else { return false }

        let fragment = text[..<punctuation]
        guard let word = fragment.split(whereSeparator: \.isWhitespace).last else { return false }
        guard startsDocument || word.startIndex != prefix.startIndex else { return false }
        let letters = word.drop(while: { "\"'“‘«([{¿¡".contains($0) })
        return letters.count > 1 && !abbreviations.contains(letters.lowercased())
            && !letters.contains(where: { "./@".contains($0) })
    }
}
