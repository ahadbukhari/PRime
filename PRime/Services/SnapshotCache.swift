import CryptoKit
import Foundation

/// What the last refresh brought, kept on disk so that a launch has something to show at once.
nonisolated struct Snapshot: Codable, Sendable {
    /// One of the open lists. Only its first page is kept, which is what a launch reads again.
    struct List: Codable, Sendable {
        var items: [WorkItem]
        var total: Int
        var hasMore: Bool

        init(_ items: [WorkItem], total: Int, hasMore: Bool) {
            self.items = Array(items.prefix(Self.limit))
            self.total = max(total, items.count)
            self.hasMore = hasMore || items.count > Self.limit
        }

        static let limit = 50
    }

    struct Inbox: Codable, Sendable {
        var items: [InboxNotification]
        var hasOlder: Bool
        var hasMoreUnread: Bool
        var fetchedAt: Date?
    }

    var viewer: Viewer
    var pullRequests: [PRFilter: List]
    var issues: List?
    var repos: [Repo]
    var projects: [Project]
    var runs: [WorkflowRun]
    /// Nil if the inbox was never read.
    var inbox: Inbox?
    var lastUpdated: Date?
}

/// The one snapshot on disk. It belongs to the token it was read with: any other token finds nothing,
/// and the token itself is never written. Reads and writes happen one at a time, in the order asked for,
/// so a write still on its way cannot bring back what was cleared after it.
nonisolated struct SnapshotCache: Sendable {
    /// Raise when the shape of the file changes; older files are then ignored.
    private static let version = 1

    private struct Header: Codable {
        let version: Int
        let owner: Data
    }

    private struct File: Codable {
        let version: Int
        let owner: Data
        let snapshot: Snapshot
    }

    private struct WorkspaceFile: Codable {
        let version: Int
        let owner: Data
        let workspace: WorkspaceSnapshot
    }

    private var workspaceFile: URL { file.deletingLastPathComponent().appending(path: "workspace.json") }

    let file: URL
    /// Shared, so that quitting can wait for it without knowing who wrote.
    private static let queue = DispatchQueue(label: "PRime.snapshot", qos: .userInitiated)

    init(directory: URL = URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "PRime")) {
        file = directory.appending(path: "snapshot.json")
    }

    /// Tells tokens apart without revealing them: a keyed hash, from which the token can't be recovered.
    static func owner(of token: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("PRime snapshot".utf8), using: SymmetricKey(data: Data(token.utf8))))
    }

    /// The snapshot written with this token. Anything else found there is deleted.
    func load(owner: Data) async -> Snapshot? {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                guard let data = try? Data(contentsOf: file) else { return continuation.resume(returning: nil) }
                let decoder = JSONDecoder()
                guard let header = try? decoder.decode(Header.self, from: data),
                      header.version == Self.version, header.owner == owner,
                      let stored = try? decoder.decode(File.self, from: data) else {
                    try? FileManager.default.removeItem(at: file)
                    return continuation.resume(returning: nil)
                }
                continuation.resume(returning: stored.snapshot)
            }
        }
    }

    func save(_ snapshot: Snapshot, owner: Data) {
        write(File(version: Self.version, owner: owner, snapshot: snapshot), to: file)
    }

    func loadWorkspace(owner: Data) async -> WorkspaceSnapshot? {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                guard let data = try? Data(contentsOf: workspaceFile) else {
                    return continuation.resume(returning: nil)
                }
                guard let stored = try? JSONDecoder().decode(WorkspaceFile.self, from: data),
                      stored.version == Self.version, stored.owner == owner else {
                    try? FileManager.default.removeItem(at: workspaceFile)
                    return continuation.resume(returning: nil)
                }
                continuation.resume(returning: stored.workspace)
            }
        }
    }

    func saveWorkspace(_ workspace: WorkspaceSnapshot, owner: Data) {
        write(WorkspaceFile(version: Self.version, owner: owner, workspace: workspace), to: workspaceFile)
    }

    private func write(_ entry: some Encodable & Sendable, to target: URL) {
        Self.queue.async {
            guard let data = try? JSONEncoder().encode(entry) else { return }
            let files = FileManager.default
            let directory = target.deletingLastPathComponent()
            try? files.createDirectory(at: directory, withIntermediateDirectories: true)
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            guard (try? data.write(to: target, options: .atomic)) != nil else { return }
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        }
    }

    func clearWorkspace() {
        Self.queue.sync { try? FileManager.default.removeItem(at: workspaceFile) }
    }

    /// Gone by the time this returns.
    func clear() {
        Self.queue.sync {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: workspaceFile)
        }
    }

    /// Waits for writes still on their way, before the app quits.
    static func flush() {
        queue.sync {}
    }
}
