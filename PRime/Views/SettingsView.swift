import SwiftUI

private let newTokenURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:org,project&description=PRime")!

struct TokenForm: View {
    let store: AppStore
    var onSuccess: () -> Void = {}
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("Paste your GitHub token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(connect)
                Button(action: connect) {
                    if store.isConnecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Connect")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(token.isEmpty || store.isConnecting)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            Text("Use a classic token with the **repo**, **read:org** and **project** scopes. It is stored only in your macOS Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Link("Create a token on GitHub…", destination: newTokenURL).font(.caption)
        }
    }

    private func connect() {
        Task {
            error = await store.connect(token: token)
            if error == nil {
                token = ""
                onSuccess()
            }
        }
    }
}

struct ConnectView: View {
    let store: AppStore

    var body: some View {
        VStack(spacing: 18) {
            Image(.appMark)
                .resizable()
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
                .accessibilityHidden(true)
            Text("Welcome to PRime").font(.largeTitle.bold())
            Text("Your repositories, pull requests, issues and projects in one native app.")
                .foregroundStyle(.secondary)
            TokenForm(store: store)
                .card(padding: 18)
                .frame(maxWidth: 460)
                .padding(.top, 8)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SettingsView: View {
    let store: AppStore
    let updater: Updater
    @AppStorage("settingsTab") private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                SettingsPane { GeneralSettings(store: store) }
            }
            Tab("Account", systemImage: "person.crop.circle", value: SettingsTab.account) {
                SettingsPane { AccountSettings(store: store) }
            }
            Tab("Updates", systemImage: "arrow.down.circle", value: SettingsTab.updates) {
                SettingsPane { UpdateSettings(updater: updater) }
            }
        }
    }
}

private enum SettingsTab: String {
    case general, account, updates
}

/// One settings tab. The window takes the height of its contents.
private struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) { content }
            .padding(22)
            .frame(width: 540, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.canvas)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            FieldGroup { content }
        }
    }
}

/// An icon tile, what the setting does, and its control on the right.
private struct SettingsRow<Control: View>: View {
    let symbol: String
    let color: Color
    let title: String
    var detail = ""
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, color: color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control.fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

private struct GeneralSettings: View {
    @Bindable var store: AppStore
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some View {
        SettingsSection(title: "Appearance") {
            SettingsRow(symbol: "circle.lefthalf.filled", color: .indigo, title: "Theme") {
                Picker("Theme", selection: $appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        SettingsSection(title: "Sync") {
            SettingsRow(symbol: "arrow.clockwise", color: .blue, title: "Refresh interval",
                        detail: "For a full refresh. New notifications are picked up in about a minute.") {
                Picker("Refresh interval", selection: $store.refreshInterval) {
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                }
                .labelsHidden()
            }
        }
        SettingsSection(title: "Alerts") {
            SettingsRow(symbol: "bell.badge.fill", color: .red, title: "Notifications",
                        detail: "New pull requests, mentions and review requests.") {
                Toggle("Notifications", isOn: $store.notificationsEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }
}

private struct AccountSettings: View {
    let store: AppStore

    var body: some View {
        if store.isSignedIn {
            FieldGroup {
                HStack(spacing: 12) {
                    Avatar(url: store.viewer?.avatarURL, login: store.viewer?.login ?? "?", size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.viewer?.name ?? store.viewer?.login ?? "Connecting…")
                            .font(.system(size: 15, weight: .semibold))
                        Text(store.isDemo ? "Demo data" : store.viewer.map { "@\($0.login)" } ?? "")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Sign Out", role: .destructive) { store.signOut() }
                        .buttonStyle(ActionStyle(color: .red))
                }
                .padding(14)
            }
        }
        SettingsSection(title: store.isSignedIn ? "Replace token" : "Connect to GitHub") {
            TokenForm(store: store).padding(14)
        }
    }
}

private struct UpdateSettings: View {
    let updater: Updater
    @AppStorage(Updater.automaticKey) private var automaticUpdates = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 14) {
            Image(.appMark)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("PRime").font(.system(size: 20, weight: .bold))
                Text("Version \(updater.current.description)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        SettingsSection(title: "Updates") {
            SettingsRow(symbol: "clock.arrow.circlepath", color: .teal, title: "Check automatically",
                        detail: updater.canInstall ? "After launch and every six hours."
                            : "Only packaged builds update themselves.") {
                Toggle("Check automatically", isOn: $automaticUpdates)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!updater.canInstall)
            }
            SettingsRow(symbol: "arrow.down", color: .green, title: "Status", detail: status) {
                if case .available(let release) = updater.state {
                    Button(updater.canInstall ? "Install and Relaunch" : "View Release") {
                        if updater.canInstall { updater.install(release) } else { openURL(release.page) }
                    }
                    .buttonStyle(ActionStyle(prominent: true))
                } else if case .downloading(let progress) = updater.state {
                    DownloadBar(progress: progress).frame(width: 170)
                } else if updater.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Check Now") { Task { await updater.check() } }
                        .buttonStyle(ActionStyle())
                }
            }
        }
    }

    private var status: String {
        switch updater.state {
        case .idle: "Updates come from GitHub releases."
        case .checking: "Checking…"
        case .upToDate: "PRime is up to date."
        case .available(let release): "Version \(release.version) is available."
        case .downloading: "Downloading the update…"
        case .installing: "Installing…"
        case .failed(let message): message
        }
    }
}
