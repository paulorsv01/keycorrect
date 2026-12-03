import SwiftUI

struct PermissionView: View {
    let runtime: CorrectionRuntime
    let relaunch: @MainActor () -> Void
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(runtime.status.title, systemImage: "exclamationmark.shield")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 12) {
                switch runtime.status {
                case .needsAccessibility:
                    Text("Allow KeyCorrect in Accessibility settings so it can apply corrections as you type.")
                case .needsInputMonitoring:
                    Text("Allow KeyCorrect in Input Monitoring settings so it can read the keystrokes it needs to correct words.")
                case .needsRelaunch:
                    Text("Relaunch KeyCorrect to start correcting with the updated permissions.")
                case .running, .disabled, .inputMethod, .tooSlow:
                    EmptyView()
                }
                Text("KeyCorrect processes the word you’re typing on this Mac. When recent corrections are shown, that history stays in memory. Typed text and corrections stay on this Mac.")
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                if runtime.status == .needsRelaunch {
                    Button("Relaunch KeyCorrect", action: relaunch)
                        .keyboardShortcut(.defaultAction)
                } else if runtime.status.requiresPermission {
                    Button("Open System Settings…", action: runtime.requestPermission)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 416)
        .task {
            while runtime.status.requiresPermission {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                runtime.refreshPermissions()
            }
        }
        .onChange(of: runtime.status, initial: true) { _, status in
            if !status.requiresPermission && status != .needsRelaunch {
                close()
            }
        }
    }
}
