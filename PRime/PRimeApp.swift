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
    @State private var store = AppStore()
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        Window("PRime", id: "main") {
            RootView(store: store)
                .frame(minWidth: 1000, minHeight: 600)
                .tint(Theme.blue)
                .task { await store.start() }
                .onChange(of: appearance, initial: true) { NSApp.appearance = appearance.nsAppearance }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 800)

        Settings {
            SettingsView(store: store)
                .tint(Theme.blue)
        }

        MenuBarExtra {
            MenuBarView(store: store)
                .tint(Theme.blue)
        } label: {
            Image(systemName: "arrow.triangle.pull")
            if store.reviewRequestCount > 0 {
                Text("\(store.reviewRequestCount)")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
