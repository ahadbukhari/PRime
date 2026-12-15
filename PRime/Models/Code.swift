import Foundation

// A repository's folders and files, as browsed on the Code tab.

/// A folder or file of a repository on one branch.
nonisolated struct CodeLocation: Hashable, Codable, Sendable {
    let repo: Repo
    /// A branch name, or "HEAD" when the default branch isn't known.
    var ref: String
    /// From the root of the repository, without slashes at either end. Empty for the root itself.
    var path = ""
    var isDirectory = true

    // The repository is matched by name, so refreshed star counts don't lose what was read or the way back.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    private var key: [String] { [repo.fullName, ref, path, isDirectory ? "folder" : "file"] }

    var name: String { path.split(separator: "/").last.map(String.init) ?? repo.name }

    var parent: CodeLocation {
        var parent = self
        parent.path = path.split(separator: "/").dropLast().joined(separator: "/")
        parent.isDirectory = true
        return parent
    }

    /// The folders leading here, outermost first, ending with this location. The root is left out.
    var trail: [CodeLocation] {
        guard !path.isEmpty else { return [] }
        return parent.trail + [self]
    }

    /// How Git names the branch, so that a tag of the same name can't be picked instead.
    var qualifiedRef: String { ref == "HEAD" ? ref : "refs/heads/\(ref)" }

    var webURL: URL {
        if path.isEmpty && ref == (repo.defaultBranch ?? "HEAD") { return repo.url }
        return repo.url.appending(path: "\(isDirectory ? "tree" : "blob")/\(ref)\(path.isEmpty ? "" : "/\(path)")")
    }
}

nonisolated struct CodeEntry: Hashable, Sendable, Identifiable {
    enum Kind: Sendable { case folder, file, symlink, submodule }

    let name: String
    let path: String
    let kind: Kind
    var id: String { path }

    /// GitHub's order: folders (and submodules) first, then files, each by name.
    static func sorted(_ entries: [CodeEntry]) -> [CodeEntry] {
        entries.sorted {
            let first = $0.kind == .folder || $0.kind == .submodule
            let second = $1.kind == .folder || $1.kind == .submodule
            if first != second { return first }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

nonisolated struct CommitSummary: Hashable, Sendable {
    let oid: String
    let headline: String
    let author: String
    var avatar: URL?
    let date: Date

    var shortOID: String { String(oid.prefix(7)) }
}

/// What one folder holds.
nonisolated struct CodeListing: Sendable {
    var entries: [CodeEntry] = []
    /// The branch's head when this was read, so that every later request sees the same files.
    var head = ""
    /// The last commit that touched this folder.
    var latest: CommitSummary?
    var commitCount = 0
    /// The last commit of each entry, by path. Filled in after the names.
    var commits: [String: CommitSummary] = [:]
    var readme: String?

    /// GitHub shows a folder's README under its files.
    var readmeEntry: CodeEntry? {
        let candidates = entries.filter { entry in
            let name = entry.name.lowercased()
            return entry.kind == .file && (name == "readme" || name.hasPrefix("readme."))
        }
        return candidates.first { Self.isMarkdown($0.name) } ?? candidates.first
    }

    static func isMarkdown(_ name: String) -> Bool {
        ["md", "markdown"].contains((name as NSString).pathExtension.lowercased())
    }
}

/// One file's content.
nonisolated struct CodeFile: Equatable, Sendable {
    var size = 0
    var isBinary = false
    /// GitHub sends only the start of very large files.
    var isTruncated = false
    var text: String?
    /// The bytes of a picture, to draw it.
    var image: Data?

    static let largestImage = 5_000_000

    static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "heic", "ico", "icns", "pdf"]
            .contains((path as NSString).pathExtension.lowercased())
    }

    /// The text cut into lines, without the empty one after a final newline.
    var lines: [String] {
        guard let text, !text.isEmpty else { return [] }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}
