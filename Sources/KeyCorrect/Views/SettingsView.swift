import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var runtime: CorrectionRuntime
    let loginItem: LoginItem
    let showPermissions: @MainActor () -> Void
    let relaunch: @MainActor () -> Void

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                generalSettings
            }
            Tab("Apps", systemImage: "square.grid.2x2") {
                AppSettingsView(runtime: runtime)
            }
            Tab("Ignored Words", systemImage: "text.badge.xmark") {
                IgnoredWordsView(runtime: runtime)
            }
        }
        .frame(minWidth: 520, idealWidth: 540, minHeight: 420, idealHeight: 450)
        .onAppear(perform: loginItem.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            loginItem.refresh()
        }
    }

    private var generalSettings: some View {
        Form {
            Section("Correction") {
                Toggle("Enabled", isOn: $runtime.isEnabled)
                Toggle("Show recent corrections", isOn: $runtime.showRecentCorrections)
                Text("Up to 10 corrections are kept in memory while this setting is on.")
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                LabeledContent("Status", value: runtime.status.title)
                if runtime.status.requiresPermission {
                    Button("Set Up Permission…", action: showPermissions)
                } else if runtime.status == .needsRelaunch {
                    Button("Relaunch KeyCorrect", action: relaunch)
                }
                Button("Check Again", action: runtime.refreshPermissions)
            }

            Section("Login") {
                Toggle("Launch at Login", isOn: Binding(
                    get: { loginItem.isRegistered },
                    set: { loginItem.setEnabled($0) }
                ))
                if loginItem.status == .requiresApproval {
                    LabeledContent("Status", value: "Approval required")
                    Button("Open Login Items…", action: loginItem.openLoginItems)
                }
                if let error = loginItem.errorMessage {
                    Text(error)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppSettingsView: View {
    let runtime: CorrectionRuntime

    private struct AppEntry: Identifiable {
        let id: String
        let name: String

        init(bundleID: String) {
            id = bundleID.lowercased()
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let bundle = Bundle(url: url)
                name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
            } else {
                name = bundleID
            }
        }
    }

    private var apps: [AppEntry] {
        var bundleIDs = Dictionary(uniqueKeysWithValues: CorrectionRuntime.builtInAppIDs.map {
            ($0.lowercased(), $0)
        })
        for id in runtime.appOverrides.keys where bundleIDs[id] == nil {
            bundleIDs[id] = id
        }
        if let id = runtime.frontmostApp?.bundleID, bundleIDs[id.lowercased()] != nil {
            bundleIDs[id.lowercased()] = id
        }
        return bundleIDs.values
            .map(AppEntry.init(bundleID:))
            .filter { $0.id != CorrectionRuntime.ownBundleID }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    var body: some View {
        Form {
            Section {
                ForEach(apps) { app in
                    Toggle(app.name, isOn: Binding(
                        get: { runtime.isCorrectionEnabled(in: app.id) },
                        set: { runtime.setAppEnabled($0, bundleID: app.id) }
                    ))
                    .help(app.id)
                }
            } header: {
                Text("Correct in These Apps")
            } footer: {
                Text("Correction is off by default in JetBrains apps. To turn it on for a specific app, open that app and use the KeyCorrect menu.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct IgnoredWordsView: View {
    let runtime: CorrectionRuntime
    @State private var draft = ""
    @FocusState private var isEditing: Bool

    private var word: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAddWord: Bool {
        !word.isEmpty && !word.contains(where: \.isWhitespace)
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("Word", text: $draft, prompt: Text("Word to ignore"))
                        .labelsHidden()
                        .focused($isEditing)
                        .onSubmit(addWord)
                    Button("Add", action: addWord)
                        .disabled(!canAddWord)
                }
            }

            Section("Never Correct") {
                if runtime.ignoredWords.isEmpty {
                    Text("No ignored words")
                        .foregroundStyle(.secondary)
                }
                ForEach(runtime.ignoredWords, id: \.self) { word in
                    LabeledContent {
                        Button {
                            runtime.removeIgnoredWord(word)
                        } label: {
                            Label("Remove \(word)", systemImage: "minus.circle")
                                .labelStyle(.iconOnly)
                        }
                        .help("Remove \(word)")
                    } label: {
                        Text(word)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func addWord() {
        guard canAddWord else { return }
        runtime.addIgnoredWord(word)
        draft = ""
        isEditing = true
    }
}
