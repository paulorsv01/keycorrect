import CKeyCorrectCore
import Testing
@testable import KeyCorrect

@Test func appliesRustEditsBeforeTheBoundaryAndUndoesOnlySpace() throws {
    let engine = try #require(kc_engine_new())
    defer { kc_engine_free(engine) }
    let field = SimulatedField()
    let context = Unmanaged.passUnretained(field).toOpaque()

    func handle(_ kind: Int, text: String = "") -> Bool {
        Array(text.utf8).withUnsafeBufferPointer { bytes in
            kc_engine_handle(
                engine, UInt32(kind), 42, 100, bytes.baseAddress, bytes.count, false,
                context, true, SimulatedField.spell, SimulatedField.focus, SimulatedField.apply
            )
        }
    }

    for letter in "nao" {
        _ = handle(KC_INPUT_TEXT, text: String(letter))
        field.text.append(letter)
    }

    #expect(!handle(KC_INPUT_RETURN))
    field.text.append("\n")
    #expect(field.text == "não\n")
    #expect(!handle(KC_INPUT_BACKSPACE))
    field.text.removeLast()
    field.text = ""
    kc_engine_reset(engine)

    for letter in "nao" {
        _ = handle(KC_INPUT_TEXT, text: String(letter))
        field.text.append(letter)
    }
    #expect(!handle(KC_INPUT_SPACE))
    field.text.append(" ")
    #expect(field.text == "não ")
    #expect(handle(KC_INPUT_BACKSPACE))
    #expect(field.text == "nao")
    #expect(!handle(KC_INPUT_SPACE))
    field.text.append(" ")
    #expect(field.text == "nao ")
}

private final class SimulatedField {
    var text = ""
    var formatSentences = false

    static let spell: KC_SpellCallback = { _, core, size, _, _, out, capacity in
        guard let core, let out else { return 0 }
        let word = decode(core, size)
        if word == "isoo", let corrected = SpellingCandidate.unambiguous("isso", for: word, guesses: ["isso", "isto", "isco"]) {
            let bytes = Array(corrected.utf8)
            guard bytes.count <= capacity else { return 0 }
            bytes.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress { out.update(from: base, count: buffer.count) }
            }
            return bytes.count
        }
        return max(0, kc_pt_br_accents(core, size, out, capacity))
    }

    static let focus: KC_FocusCallback = { context, bytes, size in
        guard let context, let bytes else { return UInt32(KC_FOCUS_UNAVAILABLE) }
        let field = Unmanaged<SimulatedField>.fromOpaque(context).takeUnretainedValue()
        let expected = decode(bytes, size)
        guard field.text.hasSuffix(expected) else { return UInt32(KC_FOCUS_CONTRADICTED) }
        if field.formatSentences && SentenceBoundary.followsSentence(
            prefix: String(field.text.dropLast(expected.count)), startsDocument: true
        ) { return UInt32(KC_FOCUS_SENTENCE_START) }
        return UInt32(KC_FOCUS_CONFIRMED)
    }

    static let apply: KC_ApplyCallback = { context, deletes, bytes, size, _, _, _, _, _, _, _ in
        guard let context, let bytes else { return false }
        let field = Unmanaged<SimulatedField>.fromOpaque(context).takeUnretainedValue()
        guard deletes <= field.text.count else { return false }
        field.text.removeLast(deletes)
        field.text.append(decode(bytes, size))
        return true
    }

    private static func decode(_ bytes: UnsafePointer<UInt8>, _ size: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: bytes, count: size), as: UTF8.self)
    }
}

@Test func formatsSentencesAndKeepsTheFirstCorrectedWord() throws {
    let engine = try #require(kc_engine_new())
    defer { kc_engine_free(engine) }
    let field = SimulatedField()
    field.formatSentences = true
    let context = Unmanaged.passUnretained(field).toOpaque()
    var clock: UInt64 = 0

    func press(_ kind: Int, text: String = "", delay: UInt64 = 80) {
        clock += delay
        let swallowed = Array(text.utf8).withUnsafeBufferPointer { bytes in
            kc_engine_handle(
                engine, UInt32(kind), 42, clock, bytes.baseAddress, bytes.count, false,
                context, true, SimulatedField.spell, SimulatedField.focus, SimulatedField.apply
            )
        }
        guard !swallowed else { return }
        switch kind {
        case KC_INPUT_SPACE: field.text.append(" ")
        case KC_INPUT_RETURN: field.text.append("\n")
        case KC_INPUT_BACKSPACE: _ = field.text.popLast()
        default: field.text.append(text)
        }
    }

    func type(_ word: String) {
        for letter in word { press(KC_INPUT_TEXT, text: String(letter)) }
    }

    type("nao")
    press(KC_INPUT_SPACE)
    #expect(field.text == "Não ")
    press(KC_INPUT_SPACE)
    #expect(field.text == "Não. ")
    press(KC_INPUT_BACKSPACE)
    #expect(field.text == "Não ")
    type("agora.")
    press(KC_INPUT_SPACE)
    press(KC_INPUT_SPACE)
    #expect(field.text == "Não agora. ")
    type("pronto")
    press(KC_INPUT_RETURN)
    #expect(field.text == "Não agora. Pronto\n")
    type("é")
    press(KC_INPUT_SPACE)
    press(KC_INPUT_SPACE, delay: 600)
    #expect(field.text == "Não agora. Pronto\nÉ  ")
    type("exemplo.com")
    press(KC_INPUT_SPACE)
    #expect(field.text.hasSuffix("exemplo.com "))

    for (typed, expected) in [
        ("nao e isoo", "Não é isso"), ("nao e verdade", "Não é verdade"),
        ("nao e sim", "Não e sim"), ("coracao e alma", "Coração e alma"),
        ("nao, e isso", "Não, e isso"),
    ] {
        kc_engine_reset(engine)
        field.text = ""
        for char in typed {
            if char == " " { press(KC_INPUT_SPACE) } else { press(KC_INPUT_TEXT, text: String(char)) }
        }
        press(KC_INPUT_RETURN)
        #expect(field.text == expected + "\n")
    }
}
