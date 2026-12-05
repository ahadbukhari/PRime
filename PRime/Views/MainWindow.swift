import SwiftUI

/// Brings the main window forward, opening it again if it was closed.
func showMainWindow(_ openWindow: OpenWindowAction) {
    openWindow(id: "main")
    NSApp.activate()
    for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

/// Acts on clicked alerts. Belongs on a view that exists even while every window is closed.
private struct AlertClickHandler: ViewModifier {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.task {
            AlertClicks.shared.handler = { target in
                showMainWindow(openWindow)
                Task { await store.openAlert(target) }
            }
        }
    }
}

extension View {
    func handlesAlertClicks(store: AppStore) -> some View {
        modifier(AlertClickHandler(store: store))
    }
}
