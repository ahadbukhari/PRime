import CryptoKit
import Foundation

/// A version, written as the release tag `v1.2.3`, optionally with a build number: `v1.2.3-45`.
nonisolated struct AppVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    let number: String
    let build: Int?

    init(number: String, build: Int?) {
        self.number = number
        self.build = build
    }

    init?(tag: String) {
        guard let match = tag.wholeMatch(of: /v(\d+\.\d+\.\d+)(?:-(\d+))?/) else { return nil }
        self.init(number: String(match.1), build: match.2.flatMap { Int($0) })
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        switch lhs.number.compare(rhs.number, options: .numeric) {
        case .orderedAscending: true
        case .orderedDescending: false
        // Builds only break a tie when both sides name one.
        case .orderedSame: if let left = lhs.build, let right = rhs.build { left < right } else { false }
        }
    }

    var description: String { build.map { "\(number) (build \($0))" } ?? number }
}

/// A build published on the project's GitHub releases page.
nonisolated struct Release: Sendable, Equatable {
    let version: AppVersion
    let download: URL
    let sha256: String
    let page: URL
}

nonisolated struct UpdateError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated struct DownloadProgress: Sendable, Equatable {
    var received: Int64 = 0
    /// Nil when the server does not say how big the file is.
    var total: Int64?

    var fraction: Double? {
        total.flatMap { $0 > 0 ? min(Double(received) / Double($0), 1) : nil }
    }

    var label: String {
        let done = received.formatted(.byteCount(style: .file))
        guard let total, let fraction else { return "\(done) downloaded" }
        return "\(fraction.formatted(.percent.precision(.fractionLength(0)))) · \(done) of \(total.formatted(.byteCount(style: .file)))"
    }
}

nonisolated enum InstallStage: Sendable, Equatable {
    case downloading(DownloadProgress)
    case installing
}

/// Reports the bytes of one download as they arrive.
nonisolated private final class DownloadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (DownloadProgress) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (DownloadProgress) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.observe(\.countOfBytesReceived) { task, _ in
            let expected = task.countOfBytesExpectedToReceive
            report(DownloadProgress(received: task.countOfBytesReceived, total: expected > 0 ? expected : nil))
        }
    }
}

/// Finds, verifies and installs releases. Requests are anonymous: the user's token is never sent.
nonisolated enum Updates {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/ahadbukhari/PRime/releases/latest")!

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        let tag_name: String
        let html_url: URL
        let assets: [Asset]
    }

    /// `nil` while the release has no disk image yet, because it is still being built.
    static func parse(_ data: Data) throws -> Release? {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let version = AppVersion(tag: payload.tag_name) else {
            throw UpdateError("The latest release has an unexpected tag, \(payload.tag_name).")
        }
        guard let image = payload.assets.first(where: { $0.name.hasSuffix(".dmg") }) else {
            return nil
        }
        guard let digest = image.digest, digest.hasPrefix("sha256:") else {
            throw UpdateError("GitHub gave no checksum for the download, so it cannot be verified.")
        }
        return Release(version: version, download: image.browser_download_url,
                       sha256: String(digest.dropFirst("sha256:".count)), page: payload.html_url)
    }

    /// `nil` when there is nothing to download yet.
    @concurrent static func latestRelease() async throws -> Release? {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try parse(data)
        case 404: return nil
        case 403, 429:
            let headers = (response as? HTTPURLResponse).map { RateHeaders($0) }
            let until = headers?.retryAfter.map { Date.now.addingTimeInterval($0) }
                ?? (headers?.remaining == 0 ? headers?.reset : nil)
            let when = until.map { RateLimit.when($0) } ?? "later"
            throw UpdateError("GitHub is limiting requests from this network. Try again \(when).")
        case let status: throw UpdateError("GitHub answered with status \(status ?? 0).")
        }
    }

    /// A download to a temporary file that says how far it has got.
    @concurrent static func download(_ url: URL, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> (URL, URLResponse) {
        try await URLSession.shared.download(from: url, delegate: DownloadObserver(report: progress))
    }

    /// Downloads the release and swaps it in place of `app`. The old copy stays untouched if any step fails.
    @concurrent static func install(_ release: Release, over app: URL, bundleID: String,
                                    stage: @escaping @Sendable (InstallStage) -> Void) async throws {
        let files = FileManager.default
        let parent = app.deletingLastPathComponent()
        guard !app.path.hasPrefix("/Volumes/"), !app.path.contains("/AppTranslocation/"),
              files.isWritableFile(atPath: parent.path) else {
            throw UpdateError("PRime cannot replace itself here. Move it to your Applications folder and try again.")
        }

        // On the same volume as the app, so the final swap is a rename.
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }

        stage(.downloading(DownloadProgress()))
        let (downloaded, response) = try await download(release.download) { stage(.downloading($0)) }
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw UpdateError("The download failed with status \(status).")
        }
        stage(.installing)
        let image = work.appending(path: "update.dmg")
        try files.moveItem(at: downloaded, to: image)

        let hash = SHA256.hash(data: try Data(contentsOf: image, options: .mappedIfSafe))
        guard hash.map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
            throw UpdateError("The download does not match its published checksum.")
        }

        let mount = work.appending(path: "image")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", "attach", image.path, "-nobrowse", "-readonly", "-noautoopen",
                "-mountpoint", mount.path)
        defer { try? run("/usr/bin/hdiutil", "detach", mount.path, "-force") }

        let staged = work.appending(path: "PRime.app")
        try run("/usr/bin/ditto", mount.appending(path: "PRime.app").path, staged.path)
        try run("/usr/bin/codesign", "--verify", "--deep", "--strict", staged.path)

        let info = NSDictionary(contentsOf: staged.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID,
              info?["CFBundleShortVersionString"] as? String == release.version.number,
              release.version.build == nil
                || (info?["CFBundleVersion"] as? String).flatMap({ Int($0) }) == release.version.build else {
            throw UpdateError("The downloaded app is not the release it claims to be.")
        }

        _ = try files.replaceItemAt(app, withItemAt: staged)
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("\(process.executableURL!.lastPathComponent) failed while installing the update.")
        }
    }
}
