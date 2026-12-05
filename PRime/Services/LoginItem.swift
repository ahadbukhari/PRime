import Observation
import ServiceManagement

/// Whether macOS opens PRime at login. The system holds the answer, so it is read rather than remembered.
@Observable
final class LoginItem {
    private(set) var status = SMAppService.mainApp.status
    private(set) var error: String?

    /// Registered, though macOS may still be waiting for the user to allow it.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func set(_ on: Bool) {
        error = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    var detail: String {
        if let error { return "macOS refused: \(error)" }
        return status == .requiresApproval
            ? "Waiting for you to allow PRime in System Settings → General → Login Items."
            : "Starts PRime, with its menu bar item, when you log in."
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
