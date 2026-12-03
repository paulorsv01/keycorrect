enum FocusSuffix: Equatable {
    case exact
    case needsAnotherRead
    case mismatch

    static func classify(
        _ observed: String,
        startsDocument: Bool,
        expected: String,
        mayRetry: Bool
    ) -> Self {
        guard !expected.isEmpty else { return .mismatch }
        if hasWholeSuffix(observed, suffix: expected, startsDocument: startsDocument) {
            return .exact
        }
        guard mayRetry else { return .mismatch }

        let minimum = (expected.count + 1) / 2
        for missing in 1...2 where expected.count - missing >= minimum {
            let prefix = String(expected.dropLast(missing))
            if hasWholeSuffix(observed, suffix: prefix, startsDocument: startsDocument) {
                return .needsAnotherRead
            }
        }
        return .mismatch
    }

    static func tokenStart(before caret: Int, in observed: String, expected: String) -> Int? {
        let suffix = observed.suffix(expected.count)
        guard !expected.isEmpty, suffix == expected, caret >= suffix.utf16.count else { return nil }
        return caret - suffix.utf16.count
    }

    private static func hasWholeSuffix(_ observed: String, suffix: String, startsDocument: Bool) -> Bool {
        guard observed.suffix(suffix.count) == suffix else { return false }
        return observed.dropLast(suffix.count).last?.isWhitespace ?? startsDocument
    }
}
