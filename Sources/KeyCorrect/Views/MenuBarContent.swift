import AppKit
import SwiftUI

struct MenuBarIcon: View {
    let status: CorrectionStatus

    private static let correctionSymbol: String = {
        let dotted = "textformat.abc.dottedunderline"
        return NSImage(systemSymbolName: dotted, accessibilityDescription: nil) == nil
            ? "textformat.abc"
            : dotted
    }()

    private var symbol: String {
        switch status {
        case .running: Self.correctionSymbol
        case .disabled: "circle.slash"
        case .tooSlow, .inputMethod: "pause.circle"
        case .needsAccessibility, .needsInputMonitoring, .needsRelaunch: "exclamationmark.triangle"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel("KeyCorrect, \(status.title)")
    }
}

struct MenuBarContent: View {
    @Environment(\.openSettings) private var openSettings
    @Bindable var runtime: CorrectionRuntime
    let loginItem: LoginItem
    let showPermissions: @MainActor () -> Void
    let relaunch: @MainActor () -> Void

    private var languages: [String] {
        runtime.availableLanguages.sorted {
            languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending
        }
    }

    var body: some View {
        Text(runtime.status.title)
            .onAppear(perform: loginItem.refresh)
        switch runtime.status {
        case .needsAccessibility, .needsInputMonitoring:
            Button("Set Up Permission…", action: showPermissions)
        case .needsRelaunch:
            Button("Relaunch KeyCorrect", action: relaunch)
        case .tooSlow:
            Button("Resume", action: runtime.resume)
        case .running, .disabled, .inputMethod:
            EmptyView()
        }

        Divider()

        Toggle("Enabled", isOn: $runtime.isEnabled)
        if let app = runtime.frontmostApp, app.bundleID != Bundle.main.bundleIdentifier {
            let title = "Correct in \(app.name)"
            Toggle(isOn: Binding(
                get: { runtime.isCorrectionEnabled(in: app.bundleID) },
                set: { runtime.setAppEnabled($0, bundleID: app.bundleID) }
            )) {
                menuText(title)
            }
        }

        Menu("Language") {
            Picker("Language", selection: $runtime.language) {
                ForEach(languages, id: \.self) { language in
                    menuText(languageName(language)).tag(language)
                }
            }
            .pickerStyle(.inline)
        }
        .disabled(languages.isEmpty)

        let otherLanguages = languages.filter { $0 != runtime.language }
        Menu("Also accept words in") {
            ForEach(otherLanguages, id: \.self) { language in
                Toggle(isOn: Binding(
                    get: { runtime.acceptedLanguages.contains(language) },
                    set: { enabled in
                        if enabled && !runtime.acceptedLanguages.contains(language) {
                            runtime.acceptedLanguages += [language]
                        } else if !enabled {
                            runtime.acceptedLanguages = runtime.acceptedLanguages.filter { $0 != language }
                        }
                    }
                )) {
                    menuText(languageName(language))
                }
            }
        }
        .disabled(otherLanguages.isEmpty)

        if runtime.showRecentCorrections {
            Menu("Recent corrections") {
                if runtime.recentCorrections.isEmpty {
                    Text("No recent corrections")
                } else {
                    ForEach(runtime.recentCorrections.prefix(10)) { correction in
                        correctionMenu(correction)
                    }
                    Divider()
                    Button("Clear", action: runtime.clearRecentCorrections)
                }
            }
        }

        Divider()

        Toggle("Launch at Login", isOn: Binding(
            get: { loginItem.isRegistered },
            set: { loginItem.setEnabled($0) }
        ))
        if loginItem.status == .requiresApproval {
            Button("Approve in System Settings…", action: loginItem.openLoginItems)
        }
        if loginItem.errorMessage != nil {
            Text("Launch at Login failed")
        }

        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",", modifiers: .command)
        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    private func languageName(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    private func correctionMenu(_ correction: RecentCorrection) -> some View {
        let suffix = correction.reverted ? " (reverted)" : ""
        let wordLimit = (30 - suffix.count - " → ".count) / 2
        let title = "\(shortened(correction.typed, limit: wordLimit)) → \(shortened(correction.corrected, limit: wordLimit))\(suffix)"
        return Menu {
            Button {
                runtime.addIgnoredWord(correction.word)
            } label: {
                let word = shortened(correction.word, limit: 14)
                Text("Never correct “\(word)”")
                    .accessibilityLabel("Never correct “\(correction.word)”")
            }
        } label: {
            Text(title)
                .accessibilityLabel("\(correction.typed) → \(correction.corrected)\(suffix)")
        }
    }

    private func menuText(_ title: String) -> some View {
        Text(shortened(title, limit: 30))
            .accessibilityLabel(title)
    }

    private func shortened(_ text: String, limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}
