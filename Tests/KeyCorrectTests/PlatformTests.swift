import CoreGraphics
import Testing
@testable import KeyCorrect

@Test func distinguishesSafeTypingFromShortcutsAndAmbiguousEvents() {
    func classify(
        _ key: UInt16,
        _ text: String,
        flags: CGEventFlags = [],
        repeated: Bool = false
    ) -> KeyboardInput {
        var classifier = KeyboardClassifier()
        return classifier.classify(
            keyCode: key, flags: flags, text: text, isRepeat: repeated
        )
    }

    #expect(classify(0, "a", flags: .maskCommand) == .reset)
    #expect(classify(0, "a", flags: .maskControl) == .reset)
    #expect(classify(0, "a", repeated: true) == .unreliable)
    #expect(classify(0, "ç", flags: .maskAlternate) == .text("ç"))
    #expect(classify(0, "\"v") == .text("\"v"))
    #expect(classify(0, "\u{0007}") == .reset)
    #expect(classify(0, "\u{F701}") == .reset)
    #expect(classify(0, "") == .unreliable)

    #expect(classify(49, " ") == .space)
    #expect(classify(49, " ", repeated: true) == .space)
    #expect(classify(49, "", repeated: true) == .unreliable)
    #expect(classify(49, "\u{00A0}") == .unreliable)
    #expect(classify(49, "  ") == .unreliable)
    #expect(classify(51, "") == .backspace)
    #expect(classify(51, "", flags: .maskAlternate) == .reset)
    #expect(classify(51, "", flags: .maskSecondaryFn) == .reset)
    #expect(classify(51, "", repeated: true) == .unreliable)
    #expect(classify(36, "\r") == .enter)
    #expect(classify(36, "\r", repeated: true) == .enter)
    #expect(classify(36, "") == .unreliable)
    #expect(classify(36, "a") == .unreliable)
    #expect(classify(36, "\u{0003}") == .unreliable)
    #expect(classify(36, "\r", flags: .maskShift) == .reset)
    #expect(classify(76, "\r", flags: [.maskNumericPad, .maskSecondaryFn]) == .enter)
    #expect(classify(76, "\u{0003}", flags: [.maskNumericPad, .maskSecondaryFn], repeated: true) == .enter)
    #expect(classify(76, "a", flags: .maskNumericPad) == .unreliable)
    for key: UInt16 in [48, 53, 117, 123, 124, 125, 126, 115, 119, 116, 121, 122] {
        #expect(classify(key, "") == .reset)
    }
}

@Test func excludesTheComposingSpaceFromTheCommitPath() {
    var classifier = KeyboardClassifier()
    #expect(classifier.classify(
        keyCode: 14, flags: .maskAlternate, text: "´", mayStartComposition: true
    ) == .unreliable)
    #expect(classifier.classify(keyCode: 49, text: " ") == .unreliable)
    #expect(classifier.classify(keyCode: 49, text: " ") == .space)
}

@Test func verifiesWholeWordsAndAllowsOnlyTheDocumentedCaretLag() {
    func focus(
        _ text: String, expected: String = "voce", startsDocument: Bool = true, mayRetry: Bool = true
    ) -> FocusSuffix {
        FocusSuffix.classify(text, startsDocument: startsDocument, expected: expected, mayRetry: mayRetry)
    }

    #expect(focus("voce") == .exact)
    #expect(focus("um voce\u{0302}", expected: "você") == .exact)
    #expect(focus("um voc") == .needsAnotherRead)
    #expect(focus("um vo") == .needsAnotherRead)
    #expect(focus("um vo", mayRetry: false) == .mismatch)
    #expect(focus("um v") == .mismatch)
    #expect(focus("xvoc") == .mismatch)
    #expect(focus("xvoce") == .mismatch)
    #expect(focus("voce", startsDocument: false) == .mismatch)
    #expect(focus("um você ", expected: "você ", mayRetry: false) == .exact)
    #expect(focus("um você", expected: "você ", mayRetry: false) == .mismatch)
    #expect(FocusSuffix.tokenStart(before: 9, in: "um voce\u{0302} ", expected: "você ") == 3)
}

@Test @MainActor func defaultsToAvailablePortugueseAndEnglishDictionaries() {
    let preferred = ["en-US", "pt-BR"]
    let dictionaries = ["en_GB", "pt_PT", "pt_BR"]
    let installed = Spelling.defaultLanguages(available: dictionaries, preferred: preferred)
    #expect(installed.primary == "pt_BR")
    #expect(installed.accepted == ["en_GB"])

    let englishOnly = Spelling.defaultLanguages(available: ["en"], preferred: preferred)
    #expect(englishOnly.primary == "en")
    #expect(englishOnly.accepted.isEmpty)
}

@Test @MainActor func restoresBrazilianPortugueseAccentsThroughSpelling() {
    let spelling = Spelling()
    spelling.configure(language: "pt_BR", acceptedLanguages: ["en"], ignoredWords: ["portugues"], warm: false)
    for (typed, expected) in [
        ("nao", "não"), ("NAO", "NÃO"), ("Voce", "Você"), ("coracao", "coração"),
        ("informaçoes", "informações"), ("abencoavamos", "abençoávamos"),
    ] {
        #expect(spelling.correction(for: typed, deadline: .now() + .seconds(1)) == expected)
    }
    for word in ["não", "esta", "pais", "sabia", "portugues"] {
        #expect(spelling.correction(for: word, deadline: .now() + .seconds(1)) == nil)
    }
}

@Test func usesOnlyConfirmedSentenceSubjectsForPortugueseAgreement() {
    #expect(PortugueseAgreement.needsContext(word: "vai", raw: "vai."))
    #expect(!PortugueseAgreement.needsContext(word: "vai", raw: "(vai)"))
    #expect(!PortugueseAgreement.needsContext(word: "vimos", raw: "vimos"))
    #expect(PortugueseAgreement.correction(word: "vai", prefix: "Nós ", startsDocument: true) == "vamos")
    #expect(PortugueseAgreement.correction(word: "foi", prefix: "Oi! Eu ", startsDocument: false) == "fui")
    #expect(PortugueseAgreement.correction(word: "tem", prefix: "Elas não ", startsDocument: true) == "têm")
    #expect(PortugueseAgreement.correction(word: "vêm", prefix: "Você ", startsDocument: true) == "vem")
    #expect(PortugueseAgreement.correction(word: "vai", prefix: "Para eles ", startsDocument: true) == nil)
    #expect(PortugueseAgreement.correction(word: "vai", prefix: "nós ", startsDocument: false) == nil)
    #expect(PortugueseAgreement.correction(word: "vai", prefix: "A gente ", startsDocument: true) == nil)
    #expect(PortugueseAgreement.correction(word: "esta", prefix: "Você ", startsDocument: true) == nil)
    #expect(PortugueseAgreement.correction(word: "vimos", prefix: "Nós ", startsDocument: true) == nil)
}

@Test func identifiesSentenceStartsWithoutTreatingAbbreviationsAsBoundaries() {
    for prefix in ["", "  ", "Pronto. ", "Tudo bem? ", "Ele disse “sim.” ", "Anterior\n"] {
        #expect(SentenceBoundary.followsSentence(prefix: prefix, startsDocument: true))
    }
    for prefix in ["Sr. ", "Dra. ", "Ex. ", "A. ", "www.exemplo.com. ", "oi, ", "antes "] {
        #expect(!SentenceBoundary.followsSentence(prefix: prefix, startsDocument: true))
    }
    #expect(!SentenceBoundary.followsSentence(prefix: " ", startsDocument: false))
    #expect(!SentenceBoundary.followsSentence(prefix: "truncado. ", startsDocument: false))
    #expect(SentenceBoundary.followsSentence(prefix: " anterior. ", startsDocument: false))
}

@Test func acceptsClearTyposAndPreservesWordsWithCompetingCorrections() {
    #expect(SpellingCandidate.unambiguous("batata", for: "battata", guesses: ["batata"]) == "batata")
    #expect(SpellingCandidate.unambiguous("isso", for: "isoo", guesses: ["isso", "isto", "isco"]) == "isso")
    #expect(SpellingCandidate.unambiguous("liguem", for: "niguem", guesses: ["ninguém", "liguem"]) == nil)
    #expect(SpellingCandidate.unambiguous("obrigado", for: "obirg ado", guesses: ["obrigado"]) == nil)
    #expect(SpellingCandidate.unambiguous("obrigado", for: "obrigdao", guesses: ["obrigado"]) == "obrigado")
    #expect(SpellingCandidate.unambiguous("concretiza", for: "concerteza", guesses: ["concretiza"]) == nil)
}

@Test func appliesOnlyUniqueOrUnambiguousAccentSuggestions() {
    let text = "🙂 esta certo e concerteza "
    let matches = [
        GrammarSuggestion(start: 3, end: 13, replacements: ["está certo", "esta certa", "este certo"]),
        GrammarSuggestion(start: 14, end: 15, replacements: ["é", "ê"]),
        GrammarSuggestion(start: 16, end: 26, replacements: ["com certeza"]),
    ]
    #expect(DraftGrammar.corrected(text, matches: matches, ignored: []) == "🙂 está certo e com certeza ")
    #expect(DraftGrammar.corrected(text, matches: matches, ignored: ["concerteza"]) == "🙂 está certo e concerteza ")
    #expect(DraftGrammar.corrected("https://exemplo.com ", matches: [
        GrammarSuggestion(start: 8, end: 15, replacements: ["exemplos"]),
    ], ignored: []) == "https://exemplo.com ")
}

@Test func armsDraftReviewAfterTextEditsAndLeavesReturnImmediate() {
    for input: KeyboardInput in [.text("o"), .text("."), .space, .backspace] {
        #expect(input.draftReviewDelay == .milliseconds(1800))
    }
    for input: KeyboardInput in [.reset, .unreliable, .enter] {
        #expect(input.draftReviewDelay == nil)
    }
}

@Test @MainActor func preparesWholeDraftWithoutRequiringTrailingPunctuation() async {
    let spelling = Spelling()
    spelling.configure(language: "pt_BR", acceptedLanguages: [], ignoredWords: ["voce"], warm: false)
    #expect(await spelling.prepareDraft("nao e isso") == "Não e isso")
    #expect(await spelling.prepareDraft("Voces vai chegar cedo") == "Vocês vão chegar cedo")
    #expect(await spelling.prepareDraft("voce conhece https://nao.com? e o coracao") ==
        "voce conhece https://nao.com? E o coração")
    #expect(await spelling.prepareDraft("  “coracao”  ") == "  “Coração”  ")
}

@Test func ranksTheSameTypoDifferentlyUsingBothNeighbours() {
    let guesses = ["vou", "você", "voz", "voo", "voa"]
    for (before, after, expected) in [
        ("", " vai chegar cedo?", "você"),
        ("Eu ", " chegar cedo.", "vou"),
        ("O ", " atrasou de novo.", "voo"),
    ] {
        let context = SpellingCandidate.SentenceContext(prefix: before[...], suffix: after[...], token: "voc")
        #expect(SpellingCandidate.ranked(for: "voc", preferred: "vou", guesses: guesses, context: context) == expected)
    }
    let noContext = SpellingCandidate.SentenceContext(prefix: "", suffix: "", token: "voc")
    #expect(SpellingCandidate.ranked(for: "voc", preferred: "vou", guesses: guesses, context: noContext) == "você")
    #expect(SpellingCandidate.ranked(for: "VOC", preferred: "voo", guesses: guesses, context: noContext) == nil)
}

@Test func usesDistantWordsWithinTheSameSentence() {
    let guesses = ["prato", "porto", "perto", "parto", "pato"]
    let unknown = SpellingCandidate.SentenceContext(prefix: "No ", suffix: " que fica ali.", token: "prto")
    let harbour = SpellingCandidate.SentenceContext(
        prefix: "No ", suffix: " que fica depois daquela ponte chegam navios.", token: "prto"
    )
    let nextSentence = SpellingCandidate.SentenceContext(
        prefix: "No ", suffix: " que fica ali. Depois daquela ponte chegam navios.", token: "prto"
    )
    #expect(SpellingCandidate.ranked(for: "prto", preferred: "pato", guesses: guesses, context: harbour) == "porto")
    #expect(SpellingCandidate.ranked(for: "prto", preferred: "pato", guesses: guesses, context: unknown) ==
        SpellingCandidate.ranked(for: "prto", preferred: "pato", guesses: guesses, context: nextSentence))
}
