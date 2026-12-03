import AppKit
import SwiftUI

@main
struct KeyCorrectApp: App {
    @NSApplicationDelegateAdaptor private var delegate: KeyCorrectDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(
                runtime: delegate.runtime,
                loginItem: delegate.loginItem,
                showPermissions: delegate.showPermissions,
                relaunch: delegate.relaunch
            )
        } label: {
            MenuBarIcon(status: delegate.runtime.status)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(
                runtime: delegate.runtime,
                loginItem: delegate.loginItem,
                showPermissions: delegate.showPermissions,
                relaunch: delegate.relaunch
            )
        }
    }
}

@MainActor
final class KeyCorrectDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let runtime = CorrectionRuntime()
    let loginItem = LoginItem()
    private var permissionWindow: NSWindow?
    private var isRelaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        runtime.start()
        if runtime.status.requiresPermission {
            showPermissions()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        loginItem.refresh()
        runtime.refreshPermissions()
    }

    func showPermissions() {
        guard runtime.status.requiresPermission || runtime.status == .needsRelaunch else { return }

        if let permissionWindow {
            NSApp.activate()
            permissionWindow.makeKeyAndOrderFront(nil)
            return
        }

        let content = PermissionView(
            runtime: runtime,
            relaunch: relaunch,
            close: { [weak self] in self?.permissionWindow?.close() }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = "KeyCorrect Setup"
        window.styleMask = [.titled, .closable]
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        permissionWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === permissionWindow {
            permissionWindow = nil
        }
    }

    func relaunch() {
        guard !isRelaunching else { return }
        isRelaunching = true

        Task {
            defer { isRelaunching = false }
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL,
                    configuration: configuration
                )
                NSApp.terminate(nil)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t relaunch KeyCorrect"
                alert.informativeText = error.localizedDescription
                NSApp.activate()
                alert.runModal()
            }
        }
    }
}
