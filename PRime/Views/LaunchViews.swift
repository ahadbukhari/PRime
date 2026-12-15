import SwiftUI

private let newTokenURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:org,project&description=PRime")!
private let tokenScopes = ["repo", "read:org", "project"]

/// The sign-in screen: what PRime is on the left, the two steps to connect on the right.
struct ConnectView: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 0) {
            introduction.frame(width: 330)
            steps.frame(width: 470)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.surface)
        .clipShape(.rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.14), radius: 30, y: 14)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Image(.appMark)
                    .resizable()
                    .frame(width: 76, height: 76)
                    .accessibilityHidden(true)
                Text("Welcome to PRime").font(.system(size: 23, weight: .bold))
                Text("GitHub, in one native Mac app.")
                    .foregroundStyle(.white.opacity(0.72))
            }
            VStack(alignment: .leading, spacing: 15) {
                feature("arrow.triangle.pull", .green, "Review and merge pull requests")
                feature("tray.fill", .red, "Keep up with your inbox")
                feature("play.fill", .orange, "Watch workflow runs")
                feature("rectangle.split.3x1.fill", .pink, "Plan with project boards")
            }
        }
        .foregroundStyle(.white)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // The app icon's own backdrop.
        .background(LinearGradient(colors: [Color(hex: "2B2E48"), Color(hex: "0E0F1B")],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func feature(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 11) {
            IconTile(symbol: symbol, color: color, size: 26)
            Text(text).font(.system(size: 13, weight: .medium))
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Connect to GitHub").font(.system(size: 20, weight: .bold))
            ConnectionPreference(store: store)
            if !DeviceSignIn.appClientID.isEmpty {
                BrowserSignInView(store: store)
                Text("Or connect with a token")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            step(1, "Create a classic token") {
                HStack(spacing: 6) {
                    Text("with the scopes").foregroundStyle(.secondary)
                    ForEach(tokenScopes, id: \.self) { Pill(text: $0, color: .blue) }
                }
                .font(.system(size: 12))
                Link(destination: newTokenURL) {
                    Label("Create Token on GitHub", systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(ActionStyle())
            }
            step(2, "Paste it here") {
                TokenForm(store: store, focusOnAppear: true)
            }

        }
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ number: Int, _ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Theme.blue.gradient, in: .circle)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 14, weight: .semibold)).padding(.top, 3)
                content()
            }
        }
    }

}

struct ConnectionPreference: View {
    let store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Stay signed in on this Mac", isOn: Binding {
                store.rememberConnection
            } set: { remembered in
                Task { await store.setRememberConnection(remembered) }
            })
                .disabled(store.isConnecting)
            Text("Saves your GitHub credentials in an owner-only file. Other apps running as you can read it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = store.connectionNotice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            if store.canRetryConnection {
                Button("Retry Saved Connection") { Task { await store.restoreConnection() } }
                    .disabled(store.isConnecting)
            }
        }
    }
}

/// The token field and its Connect button, used when signing in and in Settings.
struct TokenForm: View {
    let store: AppStore
    var focusOnAppear = false
    /// Adds the explanation that the sign-in screen gives in its own steps.
    var showsHelp = false
    var onSuccess: () -> Void = {}
    @State private var token = ""
    @State private var error: String?
    @State private var reveals = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: connect) {
                HStack(spacing: 7) {
                    if store.isConnecting { ProgressView().controlSize(.small) }
                    Text(store.isConnecting ? "Connecting…" : "Connect")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ActionStyle(prominent: true))
            .disabled(token.isEmpty || store.isConnecting)
            if showsHelp {
                Text("Use a classic token with the **repo**, **read:org** and **project** scopes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Create a token on GitHub…", destination: newTokenURL).font(.caption)
            }
        }
        .onAppear { if focusOnAppear { focused = true } }
    }

    private var field: some View {
        HStack(spacing: 9) {
            Image(systemName: "key.fill").foregroundStyle(.secondary)
            Group {
                if reveals {
                    TextField("ghp_…", text: $token)
                } else {
                    SecureField("Paste your GitHub token", text: $token)
                }
            }
            .textFieldStyle(.plain)
            .focused($focused)
            .onSubmit(connect)
            .accessibilityLabel("GitHub token")
            Button(reveals ? "Hide Token" : "Show Token", systemImage: reveals ? "eye.slash" : "eye") {
                reveals.toggle()
                focused = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(focused ? Theme.blue : Color.primary.opacity(0.18), lineWidth: focused ? 2 : 1)
        }
    }

    private func connect() {
        guard !token.isEmpty, !store.isConnecting else { return }
        Task {
            error = await store.connect(token: token)
            if error == nil {
                token = ""
                onSuccess()
            }
        }
    }
}
