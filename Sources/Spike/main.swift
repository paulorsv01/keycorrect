import AppKit
import ApplicationServices
import CoreGraphics
import Dispatch

let language = "pt_BR"
let pairs: [(String, String?)] = [
    ("voce", "você"), ("battata", "batata"), ("esta", nil), ("tambem", "também"),
    ("nao", "não"), ("ate", "até"), ("ola", "olá"), ("amanha", "amanhã"),
    ("coracao", "coração"), ("informacao", "informação"), ("opcao", "opção"),
    ("musica", "música"), ("lapis", "lápis"), ("portugues", "português"),
    ("lingua", "língua"), ("agua", "água"), ("saude", "saúde"), ("numero", "número"),
    ("ultimo", "último"), ("onibus", "ônibus"), ("facil", "fácil"), ("dificil", "difícil"),
    ("acucar", "açúcar"), ("cafe", "café"), ("possivel", "possível"),
    ("parabens", "parabéns"), ("crianca", "criança"), ("Voce", "Você"),
    ("bataata", "batata"), ("batata", nil),
]

print("OS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
let checker = NSSpellChecker.shared
checker.automaticallyIdentifiesLanguages = false
print("explicit_language=\(language) installed=\(checker.availableLanguages.contains(language))")
print("automaticSpellingCorrectionEnabled=\(NSSpellChecker.isAutomaticSpellingCorrectionEnabled)")
let orthography = NSOrthography(dominantScript: "Latn", languageMap: ["Latn": [language]])

func exactRange(_ token: String) -> NSRange {
    NSRange(location: 0, length: token.utf16.count)
}

func direct(_ token: String, _ tag: Int) -> String? {
    checker.correction(forWordRange: exactRange(token), in: token, language: language, inSpellDocumentWithTag: tag)
}

func unified(_ token: String, _ tag: Int) -> String? {
    let range = exactRange(token)
    return checker.check(
        token, range: range, types: NSTextCheckingResult.CheckingType.correction.rawValue,
        options: [.orthography: orthography], inSpellDocumentWithTag: tag,
        orthography: nil, wordCount: nil
    ).first { $0.range == range }?.replacementString
}

func benchmark(_ name: String, _ lookup: (String, Int) -> String?) {
    for reuseTag in [false, true] {
        let sharedTag = NSSpellChecker.uniqueSpellDocumentTag()
        var samples: [Double] = []
        var hits = 0
        for i in 0..<200 {
            let token = pairs[i % pairs.count].0
            let tag = reuseTag ? sharedTag : NSSpellChecker.uniqueSpellDocumentTag()
            let start = DispatchTime.now().uptimeNanoseconds
            if lookup(token, tag) != nil { hits += 1 }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            if !reuseTag { checker.closeSpellDocument(withTag: tag) }
        }
        checker.closeSpellDocument(withTag: sharedTag)
        let sorted = samples.sorted()
        let mode = reuseTag ? "reused-tag" : "fresh-tag"
        print("\(name) \(mode) n=200 hits=\(hits) first_ms=\(samples[0]) p50_ms=\(sorted[99]) p95_ms=\(sorted[189]) max_ms=\(sorted[199])")
    }
}

benchmark("direct", direct)
benchmark("unified", unified)
let tag = NSSpellChecker.uniqueSpellDocumentTag()
for (token, expected) in pairs {
    print("\(token) expected=\(expected ?? "nil") direct=\(direct(token, tag) ?? "nil") unified=\(unified(token, tag) ?? "nil")")
}
checker.closeSpellDocument(withTag: tag)

let englishDictionaries = checker.availableLanguages.filter { $0.hasPrefix("en") }
let pipelineTag = NSSpellChecker.uniqueSpellDocumentTag()

func misspells(_ token: String, in dictionary: String) -> Bool {
    checker.checkSpelling(
        of: token, startingAt: 0, language: dictionary, wrap: false,
        inSpellDocumentWithTag: pipelineTag, wordCount: nil
    ) == exactRange(token)
}

for dictionary in englishDictionaries {
    let checks = ["voce", "Voce", "você", "file", "deploy", "commit"]
        .map { "\($0)=\(misspells($0, in: dictionary))" }
    print("english_spelling \(dictionary) misspelled: \(checks.joined(separator: " "))")
}

let pipelineWords = [
    "voce", "battata", "esta", "file", "deploy", "commit", "Voce", "Thiago", "Joao",
    "tambem", "nao", "ate", "ola", "amanha", "coracao", "informacao", "opcao", "musica",
    "lapis", "portugues", "lingua", "agua", "saude", "numero", "dificil", "acucar",
    "possivel", "crianca", "bataata", "batata",
]
for phase in ["first-pass", "warmed"] {
    var samples: [Double] = []
    var hits = 0
    let secondary = englishDictionaries.first
    for i in 0..<200 {
        let token = pipelineWords[i % pipelineWords.count]
        let start = DispatchTime.now().uptimeNanoseconds
        if misspells(token, in: language), secondary.map({ misspells(token, in: $0) }) ?? true,
           direct(token, pipelineTag) != nil {
            hits += 1
        }
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }
    let sorted = samples.sorted()
    print("pipeline \(phase) n=200 hits=\(hits) primary=\(language) secondary=\(secondary ?? "none") p50_ms=\(sorted[99]) p95_ms=\(sorted[189]) max_ms=\(sorted[199])")
}
checker.closeSpellDocument(withTag: pipelineTag)

print("ax_trusted=\(AXIsProcessTrusted()) listen_preflight=\(CGPreflightListenEventAccess()) post_preflight=\(CGPreflightPostEventAccess())")
let tap = CGEvent.tapCreate(
    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
    eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
    callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil
)
if let tap {
    CGEvent.tapEnable(tap: tap, enable: false)
    CFMachPortInvalidate(tap)
}
print("session_default_tap_created=\(tap != nil)")
