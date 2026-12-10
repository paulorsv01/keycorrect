import CoreGraphics

@MainActor
final class EventInjection {
    static let marker: Int64 = 0x4B_65_79_43_6F_72
    private let source = CGEventSource(stateID: .privateState)

    init() {
        source?.localEventsSuppressionInterval = 0
        source?.userData = Self.marker
    }

    func post(
        deleteCount: Int, inserting text: String, proxy: CGEventTapProxy, canPost: () -> Bool
    ) -> Bool {
        post(deleteCount: deleteCount, inserting: text, canPost: canPost) { $0.tapPostEvent(proxy) }
    }

    func post(deleteCount: Int, inserting text: String, pid: pid_t, canPost: () -> Bool) -> Bool {
        post(deleteCount: deleteCount, inserting: text, canPost: canPost) { $0.postToPid(pid) }
    }

    private func post(
        deleteCount: Int, inserting text: String, canPost: () -> Bool, emit: (CGEvent) -> Void
    ) -> Bool {
        guard source != nil, 0...65 ~= deleteCount, text.utf8.count <= 512 else { return false }
        var events: [CGEvent] = []
        for _ in 0..<deleteCount {
            guard let pair = makePair(key: 51) else { return false }
            events.append(contentsOf: pair)
        }
        for character in text {
            let units = Array(String(character).utf16)
            guard units.count <= 20, let pair = makePair(key: 0) else { return false }
            for event in pair {
                units.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                }
            }
            events.append(contentsOf: pair)
        }
        guard !events.isEmpty, canPost() else { return false }
        for event in events { emit(event) }
        return true
    }

    private func makePair(key: CGKeyCode) -> [CGEvent]? {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        }
        return [down, up]
    }
}
