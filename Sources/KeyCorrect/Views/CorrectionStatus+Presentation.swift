extension CorrectionStatus {
    var title: String {
        switch self {
        case .running: "Correction is on"
        case .disabled: "Correction is off"
        case .needsAccessibility: "Accessibility required"
        case .needsInputMonitoring: "Input Monitoring required"
        case .inputMethod: "Paused for this input method"
        case .tooSlow: "Paused after slow responses"
        case .needsRelaunch: "Relaunch required"
        }
    }

    var requiresPermission: Bool {
        self == .needsAccessibility || self == .needsInputMonitoring
    }
}
