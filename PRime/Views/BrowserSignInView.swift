import SwiftUI

/// The button that signs in through the browser, and the code to type there while it waits.
struct BrowserSignInView: View {
    let store: AppStore

    @Environment(\.openURL) private var openURL
    @State private var code: DeviceSignIn.Code?
    @State private var error: String?
    @State private var attempt: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code {
                waiting(code)
            } else {
                Button(action: start) {
                    HStack(spacing: 7) {
                        if attempt != nil { ProgressView().controlSize(.small) }
                        Label("Sign in with GitHub", systemImage: "safari")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ActionStyle(prominent: true))
                .disabled(attempt != nil || store.isConnecting)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { cancel() }
    }

    private func waiting(_ code: DeviceSignIn.Code) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter this code on GitHub. It has been copied for you.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Text(code.userCode)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(code.userCode) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(store.isConnecting ? "Connecting…" : "Waiting for GitHub…").font(.caption)
                Spacer()
                Button("Open GitHub Again") { openURL(code.verificationURL) }.buttonStyle(.link)
                Button("Cancel", action: cancel).buttonStyle(.link).disabled(store.isConnecting)
            }
        }
        .card(padding: 12)
    }

    private func start() {
        error = nil
        attempt = Task {
            do {
                let flow = DeviceSignIn()
                let fresh = try await flow.requestCode()
                try Task.checkCancellation()
                code = fresh
                Pasteboard.copy(fresh.userCode)
                openURL(fresh.verificationURL)
                let credential = try await flow.token(for: fresh)
                try Task.checkCancellation()
                // Out of this task's reach from here: signing in takes this view away, which cancels it.
                let failure = await Task { await store.connect(credential) }.value
                error = failure
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { (code, attempt) = (nil, nil) }
        }
    }

    private func cancel() {
        attempt?.cancel()
        (code, attempt) = (nil, nil)
    }
}
