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
                SecureField("Personal access token (ghp_…)", text: $token)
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
    @Bindable var store: AppStore
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some View {
        Form {
            Section("GitHub Account") {
                if store.isSignedIn {
                    LabeledContent("Signed in as", value: store.viewer.map { "@\($0.login)" } ?? "…")
                    Button("Sign Out", role: .destructive) { store.signOut() }
                }
                TokenForm(store: store)
            }

            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }

            Section("Sync & Alerts") {
                Picker("Refresh interval", selection: $store.refreshInterval) {
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                }
                Toggle("Notify me about new pull requests, mentions and review requests", isOn: $store.notificationsEnabled)
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.versionDescription)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 580)
    }
}

private extension Bundle {
    var versionDescription: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (build \(build))"
    }
}
