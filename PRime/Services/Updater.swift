import AppKit
import Observation

/// Update state shown in Settings, and the alerts that offer a new build.
@Observable
final class Updater {
    enum State: Equatable {
        case idle, checking, upToDate, installing
        case downloading(DownloadProgress)
        case available(Release)
        case failed(String)
    }

    static let automaticKey = "automaticUpdateChecks"

    private(set) var state = State.idle
    let current = AppVersion(
        number: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
        build: (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap { Int($0) } ?? 0
    )

    /// Builds run from Xcode are never replaced.
    #if DEBUG
    let canInstall = false
    #else
    let canInstall = true
    #endif

    private var schedule: Task<Void, Never>?
    private var offered: AppVersion?

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        case .idle, .upToDate, .available, .failed: false
        }
    }

    /// Checks shortly after launch and then every six hours, unless turned off.
    func start() {
        guard canInstall, schedule == nil else { return }
        schedule = Task {
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                if UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true {
                    await check()
                    if case .available(let release) = state, release.version != offered { offer(release) }
                }
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    func check() async {
        guard !isBusy else { return }
        state = .checking
        do {
            if let release = try await Updates.latestRelease(), release.version > current {
                state = .available(release)
            } else {
                state = .upToDate
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// The menu command: always answers with an alert.
    func checkFromMenu() {
        Task {
            await check()
            switch state {
            case .available(let release): offer(release)
            case .upToDate: _ = alert("PRime is up to date", "You have version \(current).", buttons: ["OK"])
            case .failed(let message): _ = alert("Could not check for updates", message, buttons: ["OK"])
            default: break
            }
        }
    }

    func offer(_ release: Release) {
        offered = release.version
        let choice = alert("PRime \(release.version) is available",
                           canInstall ? "You have version \(current). PRime will relaunch after installing."
                                      : "This is a development build, so it will not be replaced.",
                           buttons: canInstall ? ["Install and Relaunch", "Later", "Release Notes"]
                                               : ["Release Notes", "Later"])
        if canInstall, choice == .alertFirstButtonReturn {
            install(release)
        } else if choice == (canInstall ? .alertThirdButtonReturn : .alertFirstButtonReturn) {
            NSWorkspace.shared.open(release.page)
        }
    }

    func install(_ release: Release) {
        guard canInstall, !isBusy else { return }
        state = .downloading(DownloadProgress())
        Task {
            let (stages, feed) = AsyncStream.makeStream(of: InstallStage.self, bufferingPolicy: .bufferingNewest(1))
            // One consumer, so stages are shown in the order they happened.
            let display = Task {
                for await stage in stages {
                    switch stage {
                    case .downloading(let progress): state = .downloading(progress)
                    case .installing: state = .installing
                    }
                }
            }
            do {
                try await Updates.install(release, over: Bundle.main.bundleURL,
                                          bundleID: Bundle.main.bundleIdentifier ?? "") { feed.yield($0) }
                feed.finish()
                await display.value
                try relaunch()
            } catch {
                feed.finish()
                await display.value
                state = .failed(error.localizedDescription)
                _ = alert("The update was not installed", error.localizedDescription, buttons: ["OK"])
            }
        }
    }

    #if DEBUG
    /// Plays through a pretend download, to see the indicator: launch with `--demo --fake-update`.
    func simulateDownload() async {
        let total: Int64 = 24_000_000
        for step in 0...100 {
            state = .downloading(DownloadProgress(received: total * Int64(step) / 100, total: total))
            try? await Task.sleep(for: .milliseconds(600))
        }
        state = .installing
    }
    #endif

    /// Waits in a detached shell for this process to exit, then opens the new copy.
    private func relaunch() throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"while /bin/kill -0 "$0" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open "$1""#,
                           "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try shell.run()
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ message: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate()
        return alert.runModal()
    }
}
