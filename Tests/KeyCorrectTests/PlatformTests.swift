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
