import SwiftUI

enum Appearance: String, CaseIterable {
    case system = "Match System"
    case light = "Light"
    case dark = "Dark"

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

@main
struct PRimeApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var store = AppStore()
    @State private var updater = Updater()
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        Window("PRime", id: "main") {
            RootView(store: store, updater: updater)
                .frame(minWidth: 1000, minHeight: 600)
                .tint(Theme.blue)
                .task { await store.start() }
                #if DEBUG
                .task {
                    let arguments = ProcessInfo.processInfo.arguments
                    if arguments.contains("--demo") && arguments.contains("--fake-update") { await updater.simulateDownload() }
                }
                #endif
                .onChange(of: appearance, initial: true) { NSApp.appearance = appearance.nsAppearance }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 800)
        .commands {
            QuickOpenCommands(store: store)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkFromMenu() }
                    .disabled(updater.isBusy)
            }
        }

        Settings {
            SettingsView(store: store, updater: updater)
                .tint(Theme.blue)
        }

        MenuBarExtra {
            MenuBarView(store: store)
                .tint(Theme.blue)
        } label: {
            MenuBarLabel(store: store)
                // The status item always exists, so update checks start here and alert clicks are handled here.
                .task { updater.start() }
                .handlesAlertClicks(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Quick Open from anywhere in the app, bringing the main window forward first.
private struct QuickOpenCommands: Commands {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Search and Navigate…", action: showSearch)
                .keyboardShortcut("p", modifiers: .command)
                .disabled(!store.isSignedIn)
            Button("Quick Open…", action: showSearch)
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!store.isSignedIn)
        }
    }

    private func showSearch() {
        guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
        showMainWindow(openWindow)
        store.toggleQuickOpen()
    }
}
