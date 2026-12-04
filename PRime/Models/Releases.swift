import Foundation

/// A GitHub release, decoded straight from the REST API.
nonisolated struct RepoRelease: Identifiable, Hashable, Sendable, Decodable {
    nonisolated struct Author: Hashable, Sendable, Decodable {
        let login: String
        let avatar_url: URL?
    }
    nonisolated struct Asset: Identifiable, Hashable, Sendable, Decodable {
        let id: Int
        let name: String
        let size: Int
        let download_count: Int
        let browser_download_url: URL
    }

    let id: Int
    let tag_name: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let created_at: Date
    let published_at: Date?
    let html_url: URL
    let author: Author?
    let assets: [Asset]

    var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? tag_name }

    /// The next patch version after `tag`, keeping a leading "v". Nil when the tag is not a version.
    static func tag(after tag: String) -> String? {
        guard let match = tag.firstMatch(of: /^(v?)(\d+)\.(\d+)\.(\d+)/), let patch = Int(match.4) else { return nil }
        return "\(match.1)\(match.2).\(match.3).\(patch + 1)"
    }

    /// Git refuses these in tag names; catching them here gives a clearer message than GitHub's.
    static func isValidTag(_ tag: String) -> Bool {
        !tag.isEmpty && !tag.hasPrefix("-") && !tag.hasPrefix("/") && !tag.hasSuffix("/") && !tag.hasSuffix(".")
            && !tag.contains("..") && !tag.contains(where: { $0.isWhitespace || "~^:?*[\\".contains($0) })
    }
}

nonisolated struct NewRelease: Encodable, Sendable {
    var tag_name: String
    var target_commitish: String
    var name: String
    var body: String
    var draft: Bool
    var prerelease: Bool
    /// GitHub expects the strings "true" or "false" here.
    var make_latest: String
}

nonisolated struct ReleaseNotes: Decodable, Sendable {
    let name: String
    let body: String
}
