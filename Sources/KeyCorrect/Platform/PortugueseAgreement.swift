enum PortugueseAgreement {
    private struct Forms {
        let firstSingular: String
        let thirdSingular: String
        let firstPlural: String
        let thirdPlural: String

        var all: [String] { [firstSingular, thirdSingular, firstPlural, thirdPlural] }
    }

    private static let groups = [
        Forms(firstSingular: "vou", thirdSingular: "vai", firstPlural: "vamos", thirdPlural: "vão"),
        Forms(firstSingular: "fui", thirdSingular: "foi", firstPlural: "fomos", thirdPlural: "foram"),
        Forms(firstSingular: "estou", thirdSingular: "está", firstPlural: "estamos", thirdPlural: "estão"),
        Forms(firstSingular: "tenho", thirdSingular: "tem", firstPlural: "temos", thirdPlural: "têm"),
        Forms(firstSingular: "venho", thirdSingular: "vem", firstPlural: "vimos", thirdPlural: "vêm"),
        Forms(firstSingular: "era", thirdSingular: "era", firstPlural: "éramos", thirdPlural: "eram"),
        Forms(firstSingular: "posso", thirdSingular: "pode", firstPlural: "podemos", thirdPlural: "podem"),
        Forms(firstSingular: "quero", thirdSingular: "quer", firstPlural: "queremos", thirdPlural: "querem"),
        Forms(firstSingular: "sei", thirdSingular: "sabe", firstPlural: "sabemos", thirdPlural: "sabem"),
        Forms(firstSingular: "gosto", thirdSingular: "gosta", firstPlural: "gostamos", thirdPlural: "gostam"),
        Forms(firstSingular: "preciso", thirdSingular: "precisa", firstPlural: "precisamos", thirdPlural: "precisam"),
    ]
    // "Vimos" is also the past of "ver", so only use it as a replacement.
    private static let conjugations = Dictionary(uniqueKeysWithValues: groups.flatMap { group in
        Set(group.all).filter { $0 != "vimos" }.map { ($0, group) }
    })
    private static let boundaries: Set<Character> = [".", "!", "?", "\n", "\r", "\r\n"]

    static func needsContext(word: String, raw: String) -> Bool {
        conjugations[word] != nil && raw.hasPrefix(word) && raw.dropFirst(word.count).allSatisfy {
            ".,!?;:…".contains($0)
        }
    }

    static func correction(word: String, prefix: String, startsDocument: Bool) -> String? {
        guard let group = conjugations[word] else { return nil }
        let clause: Substring
        if let boundary = prefix.lastIndex(where: { boundaries.contains($0) }) {
            clause = prefix[prefix.index(after: boundary)...]
            // Require whitespace after sentence punctuation, including a newline itself.
            guard prefix[boundary].isNewline || clause.first?.isWhitespace == true else { return nil }
        } else {
            guard startsDocument else { return nil }
            clause = prefix[...]
        }
        var words = clause.split(whereSeparator: \.isWhitespace)
        if let last = words.last, ["não", "nao"].contains(last.lowercased()) {
            words.removeLast()
        }

        let replacement: String
        switch words.map({ $0.lowercased() }) {
        case ["eu"]: replacement = group.firstSingular
        case ["ele"], ["ela"], ["você"], ["voce"], ["a", "gente"]: replacement = group.thirdSingular
        case ["nós"]: replacement = group.firstPlural
        case ["eles"], ["elas"], ["vocês"], ["voces"]: replacement = group.thirdPlural
        default: return nil
        }
        return replacement == word ? nil : replacement
    }
}
