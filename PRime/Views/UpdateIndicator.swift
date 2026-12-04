import SwiftUI

/// How far the update download has got, as a bar with the amounts under it.
struct DownloadBar: View {
    let progress: DownloadProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(progress.label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Sits above the account in the sidebar while there is an update to talk about.
struct UpdateIndicator: View {
    let updater: Updater

    var body: some View {
        switch updater.state {
        case .available(let release) where updater.canInstall:
            box {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                    Text("PRime \(release.version.number) is available").lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Update") { updater.install(release) }
                        .controlSize(.small)
                        .help("Download, install and relaunch")
                }
            }
        case .downloading(let progress):
            box {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Downloading update", systemImage: "arrow.down.circle")
                    DownloadBar(progress: progress)
                }
            }
        case .installing:
            box {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Installing update…")
                }
            }
        default:
            EmptyView()
        }
    }

    private func box(@ViewBuilder content: () -> some View) -> some View {
        content()
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 10))
            .padding(.horizontal, 10)
            .padding(.top, 6)
    }
}
