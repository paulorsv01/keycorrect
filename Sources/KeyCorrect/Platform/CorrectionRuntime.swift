import AppKit
import ApplicationServices
import CKeyCorrectCore
import Carbon
import Observation

enum CorrectionStatus: Equatable {
    case running
    case disabled
    case needsAccessibility
    case needsInputMonitoring
    case inputMethod
    case tooSlow
    case needsRelaunch
}

struct AppTarget: Equatable {
    let bundleID: String
    let name: String
}

struct RecentCorrection: Identifiable {
    let id = UUID()
    let typed: String
    let corrected: String
    let word: String
    var reverted: Bool
}

@MainActor
@Observable
final class CorrectionRuntime {
    private(set) var status: CorrectionStatus = .disabled
    private(set) var frontmostApp: AppTarget?
    private(set) var recentCorrections: [RecentCorrection] = []

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: "isEnabled")
            resetTracking()
            if isEnabled { timeouts.removeAll() }
            refreshPermissions()
        }
    }

    var language: String {
        didSet {
            defaults.set(language, forKey: "language")
            updateSpelling(warm: true)
        }
    }

    var acceptedLanguages: [String] {
        didSet {
            defaults.set(acceptedLanguages, forKey: "acceptedLanguages")
            updateSpelling(warm: true)
        }
    }

    private(set) var appOverrides: [String: Bool] {
        didSet {
            defaults.set(appOverrides, forKey: "appOverrides")
            resetTracking()
        }
    }

    var ignoredWords: [String] {
        didSet {
            defaults.set(ignoredWords, forKey: "ignoredWords")
            updateSpelling(warm: false)
        }
    }

    var showRecentCorrections: Bool {
        didSet {
            defaults.set(showRecentCorrections, forKey: "showRecentCorrections")
            if !showRecentCorrections { clearRecentCorrections() }
        }
    }

    var availableLanguages: [String] { spelling.availableLanguages }

    static let builtInAppIDs = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp-Preview",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
        "co.zeit.hyper", "com.superlogical.rex",
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "dev.zed.Zed-Preview",
        "com.sublimetext.3", "com.sublimetext.4", "com.google.android.studio",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.Passwords", "com.apple.keychainaccess", "org.keepassxc.keepassxc",
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.microsoft.rdc.mac",
        "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM",
    ]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let spelling = Spelling()
    @ObservationIgnored private let languageTool = LanguageToolWorker()
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var grammarUndo: (original: String, corrected: String, element: AXUIElement, pid: pid_t, time: DispatchTime)?
    @ObservationIgnored private let injection = EventInjection()
    @ObservationIgnored private let accessibility = AccessibilityFocus()
    @ObservationIgnored private let engine = kc_engine_new()
    @ObservationIgnored private var classifier = KeyboardClassifier()
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var tapSource: CFRunLoopSource?
    @ObservationIgnored private var tapContext: TapContext?
    @ObservationIgnored private var tapHasKeyboard = false
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var inputSourceObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var readySpelling = false
    @ObservationIgnored private var keyboardLayout: KeyboardLayout?
    @ObservationIgnored private var activePID: pid_t = 0
    @ObservationIgnored private var secureInput = false
    @ObservationIgnored private var timeouts: [UInt64] = []
    @ObservationIgnored private var undoPosition: AccessibilityFocus.Position?
    @ObservationIgnored private var pendingRecentID: UUID?
    @ObservationIgnored private var handlingEngine = false
    @ObservationIgnored private var engineNeedsReset = false

    static let ownBundleID = "dev.keycorrect.keycorrect"
    private static let deniedApps = Set(builtInAppIDs.map { $0.lowercased() })
    private static let keyDownMask = CGEventMask(1) << CGEventType.keyDown.rawValue

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: "isEnabled") as? Bool ?? true
        let installed = spelling.availableLanguages
        let languages = Spelling.defaultLanguages(available: installed, preferred: Locale.preferredLanguages)
        language = defaults.string(forKey: "language").flatMap { installed.contains($0) ? $0 : nil } ?? languages.primary
        acceptedLanguages = defaults.stringArray(forKey: "acceptedLanguages") ?? languages.accepted
        let savedOverrides = defaults.dictionary(forKey: "appOverrides") as? [String: Bool] ?? [:]
        var normalizedOverrides: [String: Bool] = [:]
        for id in savedOverrides.keys.sorted() {
            let normalizedID = id.lowercased()
            normalizedOverrides[normalizedID] = savedOverrides[normalizedID] ?? savedOverrides[id]
        }
        appOverrides = normalizedOverrides
        ignoredWords = defaults.stringArray(forKey: "ignoredWords") ?? []
        showRecentCorrections = defaults.object(forKey: "showRecentCorrections") as? Bool ?? true
        if normalizedOverrides != savedOverrides {
            defaults.set(normalizedOverrides, forKey: "appOverrides")
        }
    }

    isolated deinit {
        watchdog?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
        }
        stopTap()
        kc_engine_free(engine)
    }

    func isCorrectionEnabled(in bundleID: String) -> Bool {
        let normalized = bundleID.lowercased()
        guard normalized != Self.ownBundleID else { return false }
        if let override = appOverrides[normalized] {
            return override
        }
        return !Self.deniedApps.contains(normalized) && !normalized.hasPrefix("com.jetbrains.")
    }

    func setAppEnabled(_ enabled: Bool, bundleID: String) {
        let normalized = bundleID.lowercased()
        guard normalized != Self.ownBundleID else { return }
        appOverrides[normalized] = enabled
    }

    func clearRecentCorrections() {
        recentCorrections.removeAll()
        pendingRecentID = nil
    }

    func addIgnoredWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ignoredWords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        ignoredWords.append(trimmed)
    }

    func removeIgnoredWord(_ word: String) {
        ignoredWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
    }

    func start() {
        guard !started else { return }
        started = true
        watchEnvironment()
        refreshPermissions()
    }

    func refreshPermissions() {
        guard started, isEnabled else {
            stopTap()
            status = .disabled
            return
        }
        guard status != .tooSlow || timeouts.count <= 3 else { return }
        guard AXIsProcessTrusted() else {
            stopTap()
            status = .needsAccessibility
            return
        }
        guard engine != nil else {
            stopTap()
            status = .needsRelaunch
            return
        }
        if !readySpelling { configureSpelling(warm: true) }
        refreshTarget()
        refreshLayout()
        refreshSecureInput()

        // A working modifying tap is stronger evidence than the listen-only preflight.
        if tap == nil { startTap() }
        guard let tap else {
            status = CGPreflightListenEventAccess() ? .needsRelaunch : .needsInputMonitoring
            return
        }
        if !CGEvent.tapIsEnabled(tap: tap) {
            resetTracking()
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        guard CGEvent.tapIsEnabled(tap: tap) else {
            stopTap()
            status = CGPreflightListenEventAccess() ? .needsRelaunch : .needsInputMonitoring
            return
        }
        if !tapHasKeyboard { tapHasKeyboard = Self.hasActiveKeyboardTap() }
        guard tapHasKeyboard else {
            status = CGPreflightListenEventAccess() ? .needsRelaunch : .needsInputMonitoring
            return
        }
        status = keyboardLayout == nil ? .inputMethod : .running
    }

    func requestPermission() {
        switch status {
        case .needsAccessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .needsInputMonitoring:
            _ = CGRequestListenEventAccess()
        default:
            break
        }
        refreshPermissions()
    }

    func resume() {
        timeouts.removeAll()
        resetTracking()
        refreshPermissions()
    }

    private func updateSpelling(warm: Bool) {
        resetTracking()
        guard started, isEnabled else {
            readySpelling = false
            return
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        configureSpelling(warm: warm)
        refreshPermissions()
    }

    private func configureSpelling(warm: Bool) {
        spelling.configure(language: language, acceptedLanguages: acceptedLanguages, ignoredWords: ignoredWords, warm: warm)
        readySpelling = true
    }

    private func watchEnvironment() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetTracking()
                self?.refreshTarget()
            }
        }))
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetTracking()
                self?.refreshPermissions()
            }
        }))
        let center = DistributedNotificationCenter.default()
        inputSourceObserver = center.addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetTracking()
                self?.refreshPermissions()
            }
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshTarget()
                if self?.isEnabled == true { self?.refreshPermissions() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func refreshTarget() {
        let active = NSWorkspace.shared.frontmostApplication
        let pid = active?.processIdentifier ?? 0
        if activePID != pid {
            resetTracking()
            activePID = pid
        }
        let target = active.flatMap { app -> AppTarget? in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return AppTarget(bundleID: bundleID, name: app.localizedName ?? bundleID)
        }
        if frontmostApp != target { frontmostApp = target }
    }

    private func refreshLayout() {
        let layout = KeyboardLayout.current()
        if keyboardLayout?.id != layout?.id {
            resetTracking()
        }
        keyboardLayout = layout
    }

    private func refreshSecureInput() {
        let active = IsSecureEventInputEnabled()
        if active != secureInput {
            resetTracking()
            secureInput = active
        }
    }

    private func startTap() {
        let context = TapContext(self)
        let watchedTypes: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = watchedTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { proxy, type, event, context in
                let startedAt = DispatchTime.now()
                guard let context else { return Unmanaged.passUnretained(event) }
                let contextRef = Unmanaged<TapContext>.fromOpaque(context)
                // The tap source runs only on the main run loop, and these borrows stay in this callback.
                nonisolated(unsafe) let event = event
                nonisolated(unsafe) let proxy = proxy
                let swallow = MainActor.assumeIsolated {
                    let owner = contextRef.takeUnretainedValue().owner
                    return owner?.handleEvent(proxy: proxy, type: type, event: event, startedAt: startedAt) == true
                }
                return swallow ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(context).toOpaque()
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return
        }
        tapContext = context
        tap = port
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private static func hasActiveKeyboardTap() -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return false }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return false }
        return taps.prefix(Int(count)).contains {
            $0.tappingProcess == getpid() && $0.processBeingTapped == 0 &&
                $0.tapPoint == .cgSessionEventTap && $0.options == .defaultTap && $0.enabled &&
                $0.eventsOfInterest & keyDownMask != 0
        }
    }

    private func stopTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tapSource = nil
        tap = nil
        tapContext = nil
        tapHasKeyboard = false
        resetTracking()
    }

    private func resetTracking() {
        cancelDraftReview()
        grammarUndo = nil
        if handlingEngine {
            engineNeedsReset = true
        } else {
            kc_engine_reset(engine)
        }
        classifier.reset()
        undoPosition = nil
        pendingRecentID = nil
    }

    private func handleEvent(
        proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, startedAt: DispatchTime
    ) -> Bool {
        switch type {
        case .tapDisabledByTimeout:
            resetTracking()
            let now = Self.monotonicMilliseconds
            timeouts.removeAll { now - $0 >= 60_000 }
            timeouts.append(now)
            if timeouts.count > 3 {
                stopTap()
                status = .tooSlow
            } else if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .tapDisabledByUserInput, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            resetTracking()
            return false
        case .keyDown:
            break
        default:
            return false
        }

        guard event.getIntegerValueField(.eventSourceUserData) != EventInjection.marker else { return false }
        if handlingEngine {
            resetTracking()
            return false
        }
        cancelDraftReview()
        guard status == .running, let engine, let keyboardLayout else { return false }
        refreshSecureInput()
        guard !secureInput else { return false }
        refreshTarget()
        guard let app = frontmostApp, isCorrectionEnabled(in: app.bundleID) else { return false }
        let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        if targetPID > 0 && targetPID != Int64(activePID) {
            resetTracking()
            return false
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let keyboardType = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeyboardType))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let input = classifier.classify(
            keyCode: keyCode, flags: flags, text: Self.unicodeText(of: event),
            isRepeat: isRepeat,
            mayStartComposition: keyboardLayout.mayStartComposition(keyCode: keyCode, flags: flags, keyboardType: keyboardType)
        )
        let isUndo = input == .backspace
        let pendingGrammarUndo = grammarUndo
        grammarUndo = nil
        if isUndo, let pendingGrammarUndo, undoGrammar(pendingGrammarUndo, proxy: proxy) { return true }
        if spelling.usesBrazilianPortuguese, app.bundleID.lowercased() == "net.whatsapp.whatsapp" {
            if let delay = input.draftReviewDelay { scheduleDraftReview(pid: activePID, delay: delay) }
            return false
        }
        let kind: Int
        let text: String
        switch input {
        case .reset:
            resetTracking()
            return false
        case .unreliable:
            (kind, text) = (KC_INPUT_UNRELIABLE, "")
        case .text(let value):
            (kind, text) = (KC_INPUT_TEXT, value)
        case .backspace:
            (kind, text) = (KC_INPUT_BACKSPACE, "")
        case .space:
            (kind, text) = (KC_INPUT_SPACE, "")
        case .enter:
            (kind, text) = (KC_INPUT_RETURN, "")
        }
        if input == .space || input == .enter || isUndo {
            guard KeyboardLayout.current()?.id == keyboardLayout.id else {
                resetTracking()
                return false
            }
        }
        let delivery = Delivery(runtime: self, proxy: proxy, pid: activePID, isUndo: isUndo, startedAt: startedAt)
        handlingEngine = true
        let swallow = withExtendedLifetime(delivery) {
            Array(text.utf8).withUnsafeBufferPointer { bytes in
                kc_engine_handle(engine, UInt32(kind), activePID, startedAt.uptimeNanoseconds / 1_000_000,
                                 bytes.baseAddress, bytes.count, isRepeat, Unmanaged.passUnretained(delivery).toOpaque(),
                                 spelling.usesBrazilianPortuguese && spelling.allowsCorrection(of: "e"),
                                 Self.onSpell, Self.onFocus, Self.onApply)
            }
        }
        handlingEngine = false
        if engineNeedsReset {
            engineNeedsReset = false
            resetTracking()
        } else {
            record(delivery, after: input)
        }
        return swallow
    }

    private func cancelDraftReview() {
        draftTask?.cancel()
        draftTask = nil
    }

    private func scheduleDraftReview(pid: pid_t, delay: Duration) {
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.canReviewDraft(pid: pid),
                  let draft = self.accessibility.draft(pid: pid) else { return }
            let prepared = await self.spelling.prepareDraft(draft.text)
            guard !Task.isCancelled, self.canReviewDraft(pid: pid) else { return }
            let corrected = await self.languageTool.review(prepared, ignored: self.ignoredWords)
            guard !Task.isCancelled, corrected != draft.text, self.canReviewDraft(pid: pid),
                  let fresh = self.accessibility.draft(pid: pid), CFEqual(draft.element, fresh.element),
                  fresh.text == draft.text else { return }
            switch self.accessibility.replaceDraft(fresh, with: corrected) {
            case .applied: break
            case .failed: return
            case .unavailable:
                let edit = Self.draftEdit(from: draft.text, to: corrected)
                guard !edit.insert.contains(where: \.isNewline),
                      self.injection.post(deleteCount: edit.deletes, inserting: edit.insert, pid: pid, canPost: {
                          self.canReviewDraft(pid: pid)
                      }) else { return }
            }
            self.resetTracking()
            self.grammarUndo = (draft.text, corrected, fresh.element, pid, .now())
        }
    }

    private func canReviewDraft(pid: pid_t) -> Bool {
        status == .running && spelling.usesBrazilianPortuguese && activePID == pid &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
    }

    private static func draftEdit(from original: String, to replacement: String) -> (deletes: Int, insert: String) {
        let shared = zip(original, replacement).prefix(while: ==).count
        return (original.count - shared, String(replacement.dropFirst(shared)))
    }

    private func undoGrammar(
        _ change: (original: String, corrected: String, element: AXUIElement, pid: pid_t, time: DispatchTime),
        proxy: CGEventTapProxy
    ) -> Bool {
        guard DispatchTime.now() < change.time + .seconds(10), canReviewDraft(pid: change.pid),
              let current = accessibility.draft(pid: change.pid), CFEqual(current.element, change.element),
              current.text == change.corrected else { return false }
        switch accessibility.replaceDraft(current, with: change.original) {
        case .applied: return true
        case .failed: return false
        case .unavailable: break
        }
        let edit = Self.draftEdit(from: change.corrected, to: change.original)
        return !edit.insert.contains(where: \.isNewline) &&
            injection.post(deleteCount: edit.deletes, inserting: edit.insert, proxy: proxy) {
                self.canReviewDraft(pid: change.pid)
            }
    }

    private static func unicodeText(of event: CGEvent) -> String {
        var units = [UniChar](repeating: 0, count: 21)
        var actual = 0
        return units.withUnsafeMutableBufferPointer {
            event.keyboardGetUnicodeString(maxStringLength: $0.count, actualStringLength: &actual, unicodeString: $0.baseAddress)
            guard (1..<$0.count).contains(actual) else { return "" }
            let decoded = String(decoding: $0.prefix(actual), as: UTF16.self)
            return decoded.unicodeScalars.contains("\u{FFFD}") ? "" : decoded
        }
    }

    private static var monotonicMilliseconds: UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    private func record(_ delivery: Delivery, after input: KeyboardInput) {
        let previousID = pendingRecentID
        pendingRecentID = nil
        undoPosition = nil
        guard let edit = delivery.edit else { return }
        if delivery.isUndo {
            if let previousID, let index = recentCorrections.firstIndex(where: { $0.id == previousID }) {
                recentCorrections[index].reverted = true
            }
        } else {
            if input == .space { undoPosition = delivery.position }
            if showRecentCorrections, !edit.word.isEmpty {
                recentCorrections.insert(edit, at: 0)
                if recentCorrections.count > 10 { recentCorrections.removeLast() }
                if input == .space { pendingRecentID = edit.id }
            }
        }
    }

    @MainActor
    private final class TapContext {
        weak var owner: CorrectionRuntime?
        init(_ owner: CorrectionRuntime) { self.owner = owner }
    }

    @MainActor
    private final class Delivery {
        unowned let runtime: CorrectionRuntime
        let proxy: CGEventTapProxy
        let pid: pid_t
        let isUndo: Bool
        let spellingDeadline: DispatchTime
        let emissionDeadline: DispatchTime
        var position: AccessibilityFocus.Position?
        var focusResult: (expected: String, result: AccessibilityFocus.Result)?
        var edit: RecentCorrection?

        func checkFocus(expected: String) -> AccessibilityFocus.Result {
            if let focusResult, focusResult.expected == expected { return focusResult.result }
            let result = runtime.accessibility.check(
                pid: pid, expected: expected, isUndo: isUndo, undoPosition: isUndo ? runtime.undoPosition : nil,
                emissionDeadline: emissionDeadline
            )
            focusResult = (expected, result)
            return result
        }

        init(runtime: CorrectionRuntime, proxy: CGEventTapProxy, pid: pid_t, isUndo: Bool, startedAt: DispatchTime) {
            self.runtime = runtime
            self.proxy = proxy
            self.pid = pid
            self.isUndo = isUndo
            spellingDeadline = startedAt + .milliseconds(20)
            emissionDeadline = startedAt + .milliseconds(70)
        }
    }

    private static let onSpell: KC_SpellCallback = { context, core, length, raw, rawLength, output, capacity in
        guard let context, let word = decode(core, length), let expected = decode(raw, rawLength),
              let output else { return 0 }
        let deliveryRef = Unmanaged<Delivery>.fromOpaque(context)
        let correction: String? = MainActor.assumeIsolated {
            let delivery = deliveryRef.takeUnretainedValue()
            let spelling = delivery.runtime.spelling
            let corrected = spelling.correction(for: word, deadline: delivery.spellingDeadline)
            if spelling.usesBrazilianPortuguese, spelling.allowsCorrection(of: word),
               PortugueseAgreement.needsContext(word: word, raw: expected),
               case .confirmed(_, let preceding) = delivery.checkFocus(expected: expected),
               let agreed = PortugueseAgreement.correction(
                   word: word, prefix: preceding.prefix, startsDocument: preceding.startsDocument
               ) {
                return agreed
            }
            return corrected
        }
        guard let correction, correction.utf8.count <= capacity else { return 0 }
        let bytes = Array(correction.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            if let start = buffer.baseAddress { output.update(from: start, count: buffer.count) }
        }
        return bytes.count
    }

    private static let onFocus: KC_FocusCallback = { context, bytes, count in
        guard let context, let expected = decode(bytes, count) else { return UInt32(KC_FOCUS_CONTRADICTED) }
        let deliveryRef = Unmanaged<Delivery>.fromOpaque(context)
        return MainActor.assumeIsolated {
            let delivery = deliveryRef.takeUnretainedValue()
            let runtime = delivery.runtime
            guard !IsSecureEventInputEnabled() else { return UInt32(KC_FOCUS_SECURE) }
            guard DispatchTime.now() < delivery.emissionDeadline else { return UInt32(KC_FOCUS_CONTRADICTED) }
            if delivery.isUndo && runtime.undoPosition == nil {
                return UInt32(KC_FOCUS_CONTRADICTED)
            }
            switch delivery.checkFocus(expected: expected) {
            case .confirmed(let position, let preceding):
                delivery.position = position
                if SentenceBoundary.followsSentence(prefix: preceding.prefix, startsDocument: preceding.startsDocument) {
                    return UInt32(KC_FOCUS_SENTENCE_START)
                }
                return UInt32(KC_FOCUS_CONFIRMED)
            case .unavailable:
                return UInt32(KC_FOCUS_UNAVAILABLE)
            case .contradicted:
                return UInt32(KC_FOCUS_CONTRADICTED)
            case .secure:
                return UInt32(KC_FOCUS_SECURE)
            }
        }
    }

    private static let onApply: KC_ApplyCallback = {
        context, deletes, insert, insertCount, undo, original, originalCount, corrected, correctedCount, core, coreCount in
        guard let context, let inserted = decode(insert, insertCount),
              let typed = decode(original, originalCount), let result = decode(corrected, correctedCount),
              let word = decode(core, coreCount) else { return false }
        let deliveryRef = Unmanaged<Delivery>.fromOpaque(context)
        return MainActor.assumeIsolated {
            let delivery = deliveryRef.takeUnretainedValue()
            let runtime = delivery.runtime
            guard DispatchTime.now() < delivery.emissionDeadline,
                  undo == delivery.isUndo, !runtime.engineNeedsReset, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == delivery.pid,
                  let layoutID = runtime.keyboardLayout?.id, KeyboardLayout.current()?.id == layoutID,
                  runtime.injection.post(deleteCount: deletes, inserting: inserted, proxy: delivery.proxy, canPost: {
                      guard let tap = runtime.tap, CGEvent.tapIsEnabled(tap: tap) else { return false }
                      return DispatchTime.now() < delivery.emissionDeadline
                  }) else {
                return false
            }
            delivery.edit = RecentCorrection(typed: typed, corrected: result, word: word, reverted: false)
            return true
        }
    }

    nonisolated private static func decode(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> String? {
        if count == 0 { return "" }
        // The Rust token limit is 512 bytes. An undo focus check also includes the Space.
        guard let bytes, (1...513).contains(count) else { return nil }
        return String(validating: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }
}
