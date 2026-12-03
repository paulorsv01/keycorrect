import CKeyCorrectCore
import Testing

@Test func appliesRustEditsBeforeTheBoundaryAndUndoesOnlySpace() throws {
    let engine = try #require(kc_engine_new())
    defer { kc_engine_free(engine) }
    let field = SimulatedField()
    let context = Unmanaged.passUnretained(field).toOpaque()

    func handle(_ kind: Int, text: String = "") -> Bool {
        Array(text.utf8).withUnsafeBufferPointer { bytes in
            kc_engine_handle(
                engine, UInt32(kind), 42, 100, bytes.baseAddress, bytes.count, false,
                context, SimulatedField.spell, SimulatedField.focus, SimulatedField.apply
            )
        }
    }

    for letter in "voce" {
        _ = handle(KC_INPUT_TEXT, text: String(letter))
        field.text.append(letter)
    }

    #expect(!handle(KC_INPUT_RETURN))
    field.text.append("\n")
    #expect(field.text == "você\n")
    #expect(!handle(KC_INPUT_BACKSPACE))
    field.text.removeLast()
    field.text = ""
    kc_engine_reset(engine)

    for letter in "voce" {
        _ = handle(KC_INPUT_TEXT, text: String(letter))
        field.text.append(letter)
    }
    #expect(!handle(KC_INPUT_SPACE))
    field.text.append(" ")
    #expect(field.text == "você ")
    #expect(handle(KC_INPUT_BACKSPACE))
    #expect(field.text == "voce")
    #expect(!handle(KC_INPUT_SPACE))
    field.text.append(" ")
    #expect(field.text == "voce ")
}

private final class SimulatedField {
    var text = ""

    static let spell: KC_SpellCallback = { _, core, size, out, capacity in
        let corrected = Array("você".utf8)
        guard let core, let out, capacity >= corrected.count,
              decode(core, size) == "voce" else { return 0 }
        corrected.withUnsafeBufferPointer { buffer in
            if let bytes = buffer.baseAddress { out.update(from: bytes, count: buffer.count) }
        }
        return corrected.count
    }

    static let focus: KC_FocusCallback = { context, bytes, size in
        guard let context, let bytes else { return UInt32(KC_FOCUS_UNAVAILABLE) }
        let field = Unmanaged<SimulatedField>.fromOpaque(context).takeUnretainedValue()
        return UInt32(field.text.hasSuffix(decode(bytes, size)) ? KC_FOCUS_CONFIRMED : KC_FOCUS_CONTRADICTED)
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
