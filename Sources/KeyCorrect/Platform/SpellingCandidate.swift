import CKeyCorrectCore
import Foundation

enum SpellingCandidate {
    struct SentenceContext {
        private let left: [String?]
        private let right: [String?]
        private static let sentenceSeparators: Set<Character> = [".", "!", "?", ";", "\n", "\r", "\r\n"]

        var before: String? { left.first ?? nil }
        var after: String? { right.first ?? nil }

        init(prefix: Substring, suffix: Substring, token: Substring) {
            let leftClause = prefix.split(omittingEmptySubsequences: false, whereSeparator: Self.isSentenceSeparator)
                .last ?? ""
            let rightClause: Substring
            if token.last.map(Self.isSentenceSeparator) == true {
                rightClause = ""
            } else {
                rightClause = suffix.split(omittingEmptySubsequences: false, whereSeparator: Self.isSentenceSeparator)
                    .first ?? ""
            }
            left = leftClause.split(whereSeparator: \.isWhitespace).reversed().prefix(12).map(Self.word)
            right = rightClause.split(whereSeparator: \.isWhitespace).prefix(12).map(Self.word)
        }

        fileprivate func trigrams(containing word: String) -> [String] {
            var keys: [String] = []
            if left.count >= 2, let farther = left[1], let before { keys.append("\(farther) \(before) \(word)") }
            if let before, let after { keys.append("\(before) \(word) \(after)") }
            if right.count >= 2, let farther = right[1], let after { keys.append("\(word) \(after) \(farther)") }
            return keys
        }

        fileprivate var anchors: [(word: String, distance: Int)] {
            var unique: [String: Int] = [:]
            for side in [left, right] {
                for (index, word) in side.enumerated() where index > 0 {
                    if let word, SpellingCandidate.zipf(word) <= 5.4 {
                        unique[word] = min(unique[word] ?? .max, index + 1)
                    }
                }
            }
            return unique.map { (word: $0.key, distance: $0.value) }
        }

        private static func isSentenceSeparator(_ character: Character) -> Bool {
            sentenceSeparators.contains(character)
        }

        private static func word(_ token: Substring) -> String? {
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;()[]“”\""))
            guard !trimmed.isEmpty, trimmed.allSatisfy(\.isLetter) else { return nil }
            return trimmed.lowercased().precomposedStringWithCanonicalMapping
        }
    }

    private static let casualAbbreviations: Set<String> = [
        "blz", "kkk", "msg", "obg", "pq", "tb", "tbm", "tks", "vc", "vcs", "vdd", "vlw",
    ]

    static func protectsDraftForm(_ word: String) -> Bool {
        let lower = word.lowercased()
        return (word.count > 1 && word == word.uppercased() && word != lower)
            || isCasualAbbreviation(word)
    }

    static func isCasualAbbreviation(_ word: String) -> Bool {
        casualAbbreviations.contains(word.lowercased())
    }

    static func hasCommonSpelling(_ word: String) -> Bool {
        zipf(word.lowercased()) >= 3
    }

    static func ranked(for original: String, preferred: String?, guesses: [String], context: SentenceContext) -> String? {
        guard original.count >= 3, original.allSatisfy(\.isLetter), !protectsDraftForm(original) else { return nil }
        let typed = letters(in: original)
        let originalZipf = zipf(original.lowercased())
        struct Candidate {
            let word: String
            let base: Double
        }
        let preferred = preferred?.lowercased()
        let candidates = Set(guesses.map { $0.lowercased() } + (preferred.map { [$0] } ?? []))
            .compactMap { word -> Candidate? in
                let frequency = zipf(word)
                guard word != original.lowercased(), word.allSatisfy(\.isLetter), frequency >= 3,
                      let bonus = typoBonus(typed, letters(in: word)) else { return nil }
                let base = 0.85 * frequency + bonus + (word == preferred ? 0.12 : 0)
                return Candidate(word: word, base: base)
            }
        guard !candidates.isEmpty else { return nil }

        let evidence = [(context.before, true), (context.after, false)].compactMap { neighbour, precedes -> (String, Bool)? in
            guard let neighbour, contextCount(neighbour) >= 5, candidates.contains(where: {
                pairCount($0.word, neighbour: neighbour, precedes: precedes) >= 3
            }) else { return nil }
            return (neighbour, precedes)
        }
        let anchors = context.anchors
        let ranked = candidates.map { candidate in
            let contextual = evidence.reduce(0.0) { sum, side in
                sum + contextLift(candidate.word, neighbour: side.0, precedes: side.1)
            }
            let phrase = context.trigrams(containing: candidate.word).map(contextCount).max() ?? 0
            let phraseBonus = min(0.82, 0.32 * log10(phrase + 1))
            return (word: candidate.word,
                    score: candidate.base + 1.25 * contextual + phraseBonus + topicBonus(candidate.word, anchors: anchors))
        }.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= 0.85 * originalZipf + 0.75 else { return nil }
        let margin = original.count <= 4 ? 0.78 : 0.56
        guard ranked.count == 1 || best.score - ranked[1].score >= margin else { return nil }
        guard original.first?.isUppercase == true, let first = best.word.first else { return best.word }
        return first.uppercased() + best.word.dropFirst()
    }

    private static func zipf(_ word: String) -> Double {
        let bytes = Array(word.utf8)
        return Double(kc_pt_zipf(bytes, bytes.count)) / 100
    }

    private static func contextCount(_ key: String) -> Double {
        let bytes = Array(key.utf8)
        return Double(kc_pt_context_count(bytes, bytes.count))
    }

    private static func pairCount(_ word: String, neighbour: String, precedes: Bool) -> Double {
        contextCount(precedes ? "\(neighbour) \(word)" : "\(word) \(neighbour)")
    }

    private static let corpusSize = max(1, contextCount("*"))

    private static func contextLift(_ word: String, neighbour: String, precedes: Bool) -> Double {
        let background = contextCount(neighbour) / corpusSize
        let count = contextCount(word)
        let pair = pairCount(word, neighbour: neighbour, precedes: precedes)
        // Back off toward the unigram rate when a pair is rare, and limit each side's influence.
        let expected = background * (count + 40)
        return min(1.8, max(-2.0, log10((pair + 40 * background) / expected)))
    }

    private static func topicBonus(_ word: String, anchors: [(word: String, distance: Int)]) -> Double {
        let count = contextCount(word)
        guard count > 0 else { return 0 }
        let matches = anchors.compactMap { anchor -> Double? in
            guard anchor.word != word else { return nil }
            let key = anchor.word < word ? "~\(anchor.word) \(word)" : "~\(word) \(anchor.word)"
            let pair = contextCount(key)
            guard pair >= 2 else { return nil }
            // The export counts neighbours up to 12 words away on each side.
            let expected = 24 * count * contextCount(anchor.word) / corpusSize
            let gain = log10((pair + 3) / (expected + 3))
            return max(0, gain) / pow(Double(anchor.distance) / 2, 0.30)
        }.sorted(by: >)
        return min(2.1, 1.80 * (matches.first ?? 0) + 1.10 * (matches.dropFirst().first ?? 0))
    }

    private static func typoBonus(_ source: [Character], _ candidate: [Character]) -> Double? {
        if source == candidate { return 0.60 }
        guard isOneEdit(source, candidate) else { return nil }
        if candidate.count == source.count + 1 {
            return candidate.starts(with: source) ? 0.57 : 0.28
        }
        if source.count == candidate.count + 1 { return 0.20 }
        if shiftsDoubleLetter(source, candidate) { return 0.55 }
        let differences = zip(source, candidate).filter { $0.0 != $0.1 }.count
        return differences == 2 ? 0.45 : 0
    }

    // AppKit can autocorrect to a different word even when several candidates are equally close.
    static func unambiguous(_ proposed: String, for original: String, guesses: [String]) -> String? {
        let source = letters(in: original)
        let correction = letters(in: proposed)
        guard source.count >= 2, isOneEdit(source, correction) else { return nil }
        let shiftedDouble = shiftsDoubleLetter(source, correction)
        for guess in Set(guesses) where guess != proposed {
            let candidate = letters(in: guess)
            if candidate == source || (isOneEdit(source, candidate)
                && (!shiftedDouble || shiftsDoubleLetter(source, candidate))) { return nil }
        }
        return proposed
    }

    private static func letters(in word: String) -> [Character] {
        Array(word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR")))
    }

    // For example, isoo → isso moves the doubled letter across the syllable boundary.
    private static func shiftsDoubleLetter(_ source: [Character], _ candidate: [Character]) -> Bool {
        guard source.count == candidate.count else { return false }
        let index = zip(source, candidate).prefix(while: ==).count
        guard index > 0, index + 1 < source.count,
              source.dropFirst(index + 1).elementsEqual(candidate.dropFirst(index + 1)) else { return false }
        return source[index] == source[index - 1] && candidate[index] == source[index + 1]
            || source[index] == source[index + 1] && candidate[index] == source[index - 1]
    }

    private static func isOneEdit(_ source: [Character], _ candidate: [Character]) -> Bool {
        let common = zip(source, candidate).prefix(while: ==).count
        if source.count == candidate.count {
            guard common < source.count else { return false }
            if source.dropFirst(common + 1).elementsEqual(candidate.dropFirst(common + 1)) {
                return true
            }
            let next = common + 1
            return next < source.count && source[common] == candidate[next] && source[next] == candidate[common]
                && source.dropFirst(next + 1).elementsEqual(candidate.dropFirst(next + 1))
        }
        if source.count == candidate.count + 1 {
            return source.dropFirst(common + 1).elementsEqual(candidate.dropFirst(common))
        }
        if candidate.count == source.count + 1 {
            return source.dropFirst(common).elementsEqual(candidate.dropFirst(common + 1))
        }
        return false
    }
}
