import Darwin
import Foundation

struct GrammarSuggestion: Decodable, Sendable {
    let start: Int
    let end: Int
    let replacements: [String]
    let spelling: Bool?

    init(start: Int, end: Int, replacements: [String], spelling: Bool? = nil) {
        self.start = start
        self.end = end
        self.replacements = replacements
        self.spelling = spelling
    }
}

enum DraftGrammar {
    static let maxLength = 1024

    static func corrected(_ text: String, matches: [GrammarSuggestion], ignored: [String]) -> String {
        let source = text as NSString
        let protected = Set(ignored.map { $0.lowercased() })
        let result = NSMutableString(string: text)
        var previousStart = source.length
        for match in matches.sorted(by: { $0.start > $1.start }) {
            guard match.start >= 0, match.end > match.start, match.end <= previousStart else { continue }
            let range = NSRange(location: match.start, length: match.end - match.start)
            guard let bounds = Range(range, in: text) else { continue }
            let original = source.substring(with: range)
            guard !original.split(whereSeparator: \.isWhitespace).contains(where: {
                SpellingCandidate.isCasualAbbreviation(String($0))
            }) else { continue }
            let candidates = Set(match.replacements)
            let matchingLetters = candidates.filter {
                $0.folding(options: .diacriticInsensitive, locale: nil) ==
                    original.folding(options: .diacriticInsensitive, locale: nil)
            }
            let ranked: String?
            if match.spelling == true {
                guard !SpellingCandidate.protectsDraftForm(original) else { continue }
                let context = SpellingCandidate.SentenceContext(
                    prefix: text[..<bounds.lowerBound], suffix: text[bounds.upperBound...], token: text[bounds]
                )
                ranked = SpellingCandidate.ranked(
                    for: original, preferred: match.replacements.first, guesses: match.replacements, context: context
                )
            } else {
                ranked = nil
            }
            guard let replacement = ranked ?? (candidates.count == 1 ? candidates.first :
                    match.spelling != true && matchingLetters.count == 1 ? matchingLetters.first : nil),
                  replacement != original, replacement.utf16.count <= maxLength,
                  !replacement.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !original.split(whereSeparator: \.isWhitespace).contains(where: { protected.contains($0.lowercased()) }),
                  !touchesTechnicalToken(text, at: range) else { continue }
            result.replaceCharacters(in: range, with: replacement)
            previousStart = match.start
        }
        return result as String
    }

    private static func touchesTechnicalToken(_ text: String, at range: NSRange) -> Bool {
        guard let edit = Range(range, in: text) else { return true }
        let prefix = text[..<edit.lowerBound].reversed().prefix { !$0.isWhitespace }.reversed()
        let suffix = text[edit.upperBound...].prefix { !$0.isWhitespace }
        let adjacent = String(prefix) + text[edit] + suffix
        return adjacent.split(whereSeparator: \.isWhitespace).contains {
            let token = $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;()[]"))
            return token.contains("@") || token.contains("#") || token.contains("/") || token.contains(".")
                || token.contains("_") || token.contains(where: \.isNumber)
        }
    }
}

actor LanguageToolWorker {
    private let directory = Bundle.main.resourceURL?.appending(path: "LanguageTool")
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    func review(_ text: String, ignored: [String]) -> String {
        var current = text
        var seen = Set([text])
        for _ in 0..<3 {
            if Task.isCancelled { return text }
            let revised = DraftGrammar.corrected(current, matches: check(current), ignored: ignored)
            guard revised.utf16.count <= DraftGrammar.maxLength, seen.insert(revised).inserted else { break }
            current = revised
        }
        return current
    }

    func check(_ text: String) -> [GrammarSuggestion] {
        guard let directory, text.utf16.count <= DraftGrammar.maxLength else { return [] }
        do {
            if process?.isRunning != true {
                close()
                try launch(in: directory)
            }
            guard let input, let output else { return [] }
            try input.write(contentsOf: Data((Data(text.utf8).base64EncodedString() + "\n").utf8))
            let data = try readResponse(from: output.fileDescriptor)
            return try JSONDecoder().decode([GrammarSuggestion].self, from: data)
        } catch {
            close()
            return []
        }
    }

    private func launch(in directory: URL) throws {
        let child = Process()
        let request = Pipe()
        let response = Pipe()
        child.executableURL = directory.appending(path: "runtime/Contents/Home/bin/java")
        child.arguments = ["-Xmx384m", "-cp", "\(directory.path):\(directory.path)/libs/*", "KeyCorrectGrammar"]
        child.currentDirectoryURL = directory
        child.standardInput = request
        child.standardOutput = response
        child.standardError = FileHandle.nullDevice
        _ = fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.run()
        process = child
        input = request.fileHandleForWriting
        output = response.fileHandleForReading
    }

    private func readResponse(from descriptor: Int32) throws -> Data {
        let deadline = DispatchTime.now().uptimeNanoseconds + 8_000_000_000
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while response.count < 1_048_576 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            var notification = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&notification, 1, Int32((deadline - now) / 1_000_000))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            let chunk = buffer.prefix(count)
            if let end = chunk.firstIndex(of: 10) {
                response.append(contentsOf: chunk[..<end])
                return response
            }
            response.append(contentsOf: chunk)
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func close() {
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        output = nil
    }
}
