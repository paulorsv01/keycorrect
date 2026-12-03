import Observation
import ServiceManagement

@MainActor
@Observable
final class LoginItem {
    private let service: SMAppService
    private(set) var status: SMAppService.Status
    private(set) var errorMessage: String?

    init() {
        let service = SMAppService.mainApp
        self.service = service
        status = service.status
    }

    var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    func refresh() {
        let previous = status
        status = service.status
        if status != previous {
            errorMessage = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        refresh()
        errorMessage = nil
        guard enabled != isRegistered else { return }

        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            refresh()
        } catch {
            refresh()
            if enabled != isRegistered {
                errorMessage = enabled
                    ? "Couldn’t turn on Launch at Login."
                    : "Couldn’t turn off Launch at Login."
            }
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
