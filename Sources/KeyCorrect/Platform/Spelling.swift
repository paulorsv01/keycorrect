import AppKit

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

    func correction(for word: String, deadline: DispatchTime) -> String? {
        guard let language, !ignoredWords.contains(word.lowercased()), DispatchTime.now() < deadline else { return nil }
        let range = NSRange(location: 0, length: word.utf16.count)
        guard misspelling(in: word, language: language) == range else { return nil }

        for accepted in acceptedLanguages {
            if Self.isBrazilianPortugueseVoce(word, primary: language, secondary: accepted) { continue }
            // A partial detection from an accepted dictionary is too ambiguous to override.
            guard DispatchTime.now() < deadline, misspelling(in: word, language: accepted) == range else { return nil }
        }
        guard DispatchTime.now() < deadline else { return nil }
        let correction = checker.correction(
            forWordRange: range, in: word, language: language, inSpellDocumentWithTag: documentTag
        )
        return DispatchTime.now() < deadline ? correction : nil
    }

    private static func isBrazilianPortugueseVoce(_ word: String, primary: String, secondary: String) -> Bool {
        // Installed English dictionaries recognize the Italian loanword "voce".
        primary == "pt_BR" && isEnglish(secondary) && (word == "voce" || word == "Voce")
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
