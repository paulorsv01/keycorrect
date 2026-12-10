import AppKit
import CKeyCorrectCore

@MainActor
final class Spelling {
    let availableLanguages = NSSpellChecker.shared.availableLanguages
    private let checker = NSSpellChecker.shared
    private let documentTag = NSSpellChecker.uniqueSpellDocumentTag()
    private var language: String?
    private var acceptedLanguages: [String] = []
    private var ignoredWords: Set<String> = []

    isolated deinit {
        checker.closeSpellDocument(withTag: documentTag)
    }

    static func defaultLanguages(available: [String], preferred: [String]) -> (primary: String, accepted: [String]) {
        let localDictionaries = preferred.compactMap { preference in
            available.first { language in
                language.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(preference) == .orderedSame
            } ?? available.first { $0 == languageCode(preference) }
                ?? available.first { languageCode($0) == languageCode(preference) }
        }
        let primary = available.first { $0 == "pt_BR" } ?? localDictionaries.first ?? available.first ?? "pt_BR"
        let preferredEnglish = localDictionaries.first { isEnglish($0) }
        return (primary, preferredEnglish.flatMap { $0 == primary ? nil : [$0] } ?? [])
    }

    func configure(language: String, acceptedLanguages: [String], ignoredWords: [String], warm: Bool) {
        self.language = availableLanguages.contains(language) ? language : nil
        self.acceptedLanguages = acceptedLanguages.filter { $0 != language && availableLanguages.contains($0) }
        self.ignoredWords = Set(ignoredWords.map { $0.lowercased() })
        checker.automaticallyIdentifiesLanguages = false
        checker.setIgnoredWords(ignoredWords, inSpellDocumentWithTag: documentTag)
        if warm, let primary = self.language {
            let sample = primary.hasPrefix("pt") ? "battata" : "mispeling"
            let range = NSRange(location: 0, length: sample.utf16.count)
            _ = misspelling(in: sample, language: primary)
            _ = checker.correction(forWordRange: range, in: sample, language: primary, inSpellDocumentWithTag: documentTag)
            for accepted in self.acceptedLanguages {
                _ = misspelling(in: sample, language: accepted)
            }
        }
    }

    var usesBrazilianPortuguese: Bool { language == "pt_BR" }

    func allowsCorrection(of word: String) -> Bool {
        language != nil && !ignoredWords.contains(word.lowercased())
    }

    func correction(
        for word: String, deadline: DispatchTime, context: SpellingCandidate.SentenceContext? = nil
    ) -> String? {
        guard let language, allowsCorrection(of: word), DispatchTime.now() < deadline else { return nil }
        if usesBrazilianPortuguese {
            // The local index distinguishes unambiguous accents from valid competing forms.
            let bytes = Array(word.utf8)
            var result = [UInt8](repeating: 0, count: 160)
            let count = result.withUnsafeMutableBufferPointer { buffer in
                kc_pt_br_accents(bytes, bytes.count, buffer.baseAddress, buffer.count)
            }
            if count < 0 { return nil }
            if count > 0 {
                let accented = String(decoding: result.prefix(count), as: UTF8.self)
                // In draft review, compare rare accents with other spelling candidates.
                if context == nil || SpellingCandidate.hasCommonSpelling(accented) { return accented }
            }
        }
        let range = NSRange(location: 0, length: word.utf16.count)
        guard misspelling(in: word, language: language) == range else { return nil }

        for accepted in acceptedLanguages {
            // A partial detection from an accepted dictionary is too ambiguous to override.
            guard DispatchTime.now() < deadline, misspelling(in: word, language: accepted) == range else { return nil }
        }
        guard DispatchTime.now() < deadline else { return nil }
        let correction = checker.correction(
            forWordRange: range, in: word, language: language, inSpellDocumentWithTag: documentTag
        )
        guard DispatchTime.now() < deadline else { return nil }
        guard usesBrazilianPortuguese else { return correction }
        guard correction != nil || context != nil, let guesses = checker.guesses(
            forWordRange: range, in: word, language: language, inSpellDocumentWithTag: documentTag
        ), DispatchTime.now() < deadline else { return nil }
        if let context, let ranked = SpellingCandidate.ranked(for: word, preferred: correction, guesses: guesses, context: context) {
            return ranked
        }
        return correction.flatMap { SpellingCandidate.unambiguous($0, for: word, guesses: guesses) }
    }

    func prepareDraft(_ text: String) async -> String {
        var result = ""
        var previousEnd = text.startIndex
        for token in text.split(whereSeparator: \.isWhitespace) {
            await Task.yield()
            guard !Task.isCancelled else { return text }
            result += text[previousEnd..<token.startIndex]
            previousEnd = token.endIndex

            let afterLeading = token.drop(while: { "([{\"'“‘«¿¡".contains($0) })
            let core = afterLeading.reversed().drop(while: { ".,;:!?)]}\"'”’»…".contains($0) }).reversed()
            let word = String(core).precomposedStringWithCanonicalMapping
            guard Self.isDraftWord(word), allowsCorrection(of: word),
                  !SpellingCandidate.isCasualAbbreviation(word) else {
                result += token
                continue
            }

            let sentenceStart = SentenceBoundary.followsSentence(prefix: result, startsDocument: true)
            let lower = word == word.lowercased()
            let title = word.first?.isUppercase == true && word.dropFirst() == word.dropFirst().lowercased()
            let context = (lower || (sentenceStart && title)) && !SpellingCandidate.protectsDraftForm(word)
                ? SpellingCandidate.SentenceContext(prefix: result[...], suffix: text[token.endIndex...], token: token)
                : nil
            var revised = word
            if PortugueseAgreement.needsContext(word: word, raw: String(token)),
               let agreed = PortugueseAgreement.correction(word: word, prefix: result, startsDocument: true) {
                revised = agreed
            } else if word.count > 1, let candidate = correction(
                for: word, deadline: .now() + .milliseconds(35), context: context
            ), Self.isDraftWord(candidate),
               Self.preservesDraftCase(word, candidate: candidate, sentenceStart: sentenceStart) {
                revised = candidate
            }

            if revised == revised.lowercased(), let first = revised.first,
               sentenceStart {
                revised = first.uppercased() + revised.dropFirst()
            }
            if word == revised {
                result += token
            } else {
                result += text[token.startIndex..<afterLeading.startIndex]
                result += revised
                result += afterLeading.suffix(afterLeading.count - core.count)
            }
        }
        result += text[previousEnd...]
        return result.utf16.count <= DraftGrammar.maxLength ? result : text
    }

    private static func preservesDraftCase(_ word: String, candidate: String, sentenceStart: Bool) -> Bool {
        if word == word.lowercased() { return candidate == candidate.lowercased() }
        if sentenceStart, word.first?.isUppercase == true, word != word.uppercased(),
           candidate.first?.isUppercase == true, candidate != candidate.uppercased() { return true }
        return candidate.folding(options: .diacriticInsensitive, locale: nil) ==
            word.folding(options: .diacriticInsensitive, locale: nil)
    }

    private static func isDraftWord(_ word: String) -> Bool {
        guard (1...40).contains(word.count), word == word.lowercased() || word == word.uppercased() ||
              (word.first?.isUppercase == true && word.dropFirst() == word.dropFirst().lowercased()) else {
            return false
        }
        return word.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "'" || $0 == "’" })
            .allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isLetter) }
    }

    private static func isEnglish(_ identifier: String) -> Bool { languageCode(identifier) == "en" }

    private static func languageCode(_ identifier: String) -> String? {
        Locale(identifier: identifier).language.languageCode?.identifier
    }

    private func misspelling(in word: String, language: String) -> NSRange {
        checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                              inSpellDocumentWithTag: documentTag, wordCount: nil)
    }
}
