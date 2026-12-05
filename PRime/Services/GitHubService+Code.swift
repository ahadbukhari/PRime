import Foundation

// The folders and files of a repository.

nonisolated private let commitFields = "oid messageHeadline committedDate author { name user { login avatarUrl } }"

nonisolated private extension Query {
    static let folder = """
    query($owner: String!, $name: String!, $ref: String!, $expression: String!, $path: String) {
      repository(owner: $owner, name: $name) {
        tree: object(expression: $expression) { ... on Tree { entries { name path type mode } } }
        head: object(expression: $ref) {
          ... on Commit { oid history(first: 1, path: $path) { totalCount nodes { \(commitFields) } } }
        }
      }
    }
    """

    static let file = """
    query($owner: String!, $name: String!, $expression: String!) {
      repository(owner: $owner, name: $name) {
        object(expression: $expression) { ... on Blob { byteSize isBinary isTruncated text } }
      }
    }
    """

    /// One aliased history per path: the only way to ask for the last commit of several paths at once.
    static func lastCommits(_ paths: [String]) -> String {
        let histories = paths.enumerated().map { index, path in
            // A JSON string is also a valid GraphQL string.
            let literal = (try? JSONEncoder().encode(path)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
            return "p\(index): history(first: 1, path: \(literal)) { nodes { \(commitFields) } }"
        }
        return """
        query($owner: String!, $name: String!, $oid: String!) {
          repository(owner: $owner, name: $name) {
            object(expression: $oid) { ... on Commit { \(histories.joined(separator: "\n")) } }
          }
        }
        """
    }
}

nonisolated private struct CommitDTO: Decodable, Sendable {
    nonisolated struct Author: Decodable, Sendable {
        let name: String?
        let user: ActorDTO?
    }
    let oid: String
    let messageHeadline: String
    let committedDate: Date
    let author: Author?

    var model: CommitSummary {
        CommitSummary(oid: oid, headline: messageHeadline, author: author?.user?.login ?? author?.name ?? "ghost",
                      avatar: author?.user?.avatarUrl, date: committedDate)
    }
}

extension GitHubService {
    static let commitBatchSize = 20

    /// The entries of a folder and the commit last made to it. Entry commits come separately.
    func folder(_ location: CodeLocation) async throws -> CodeListing {
        nonisolated struct Response: Decodable {
            nonisolated struct Entry: Decodable, Sendable {
                let name: String
                let path: String?
                let type: String
                let mode: Int
            }
            nonisolated struct Tree: Decodable { let entries: [Entry]? }
            nonisolated struct Head: Decodable {
                nonisolated struct History: Decodable {
                    let totalCount: Int
                    let nodes: [CommitDTO]
                }
                let oid: String?
                let history: History?
            }
            nonisolated struct Repository: Decodable {
                let tree: Tree?
                let head: Head?
            }
            let repository: Repository
        }
        var variables = ["owner": location.repo.owner, "name": location.repo.name, "ref": location.qualifiedRef,
                         "expression": "\(location.qualifiedRef):\(location.path)"]
        if !location.path.isEmpty { variables["path"] = location.path }
        let repository = try await graphQL(Query.folder, variables, as: Response.self).repository
        guard let head = repository.head, let oid = head.oid else {
            // Only a repository without commits has no HEAD.
            if location.path.isEmpty && location.ref == (location.repo.defaultBranch ?? "HEAD") {
                return CodeListing()
            }
            throw GitHubError.api("The branch “\(location.ref)” no longer exists.")
        }
        guard let entries = repository.tree?.entries else {
            throw GitHubError.api("This folder doesn't exist on \(location.ref).")
        }
        var listing = CodeListing()
        listing.head = oid
        listing.commitCount = head.history?.totalCount ?? 0
        listing.latest = head.history?.nodes.first?.model
        listing.entries = CodeEntry.sorted(entries.map { entry in
            let kind: CodeEntry.Kind = switch entry.type {
            case "tree": .folder
            case "commit": .submodule
            default: entry.mode == 0o120000 ? .symlink : .file
            }
            let path = entry.path ?? (location.path.isEmpty ? entry.name : "\(location.path)/\(entry.name)")
            return CodeEntry(name: entry.name, path: path, kind: kind)
        })
        return listing
    }

    /// The last commit of each of at most `commitBatchSize` paths, as of commit `head`.
    func lastCommits(of paths: [String], in repo: Repo, at head: String) async throws -> [String: CommitSummary] {
        nonisolated struct History: Decodable { let nodes: [CommitDTO] }
        nonisolated struct Response: Decodable {
            nonisolated struct Repository: Decodable { let object: [String: History]? }
            let repository: Repository
        }
        guard !paths.isEmpty else { return [:] }
        let variables = ["owner": repo.owner, "name": repo.name, "oid": head]
        let histories = try await graphQL(Query.lastCommits(paths), variables, as: Response.self).repository.object
        var result: [String: CommitSummary] = [:]
        for (index, path) in paths.enumerated() {
            result[path] = histories?["p\(index)"]?.nodes.first?.model
        }
        return result
    }

    func file(_ location: CodeLocation) async throws -> CodeFile {
        nonisolated struct Response: Decodable {
            nonisolated struct Blob: Decodable {
                let byteSize: Int?
                let isBinary: Bool?
                let isTruncated: Bool?
                let text: String?
            }
            nonisolated struct Repository: Decodable { let object: Blob? }
            let repository: Repository
        }
        let variables = ["owner": location.repo.owner, "name": location.repo.name,
                         "expression": "\(location.qualifiedRef):\(location.path)"]
        guard let blob = try await graphQL(Query.file, variables, as: Response.self).repository.object,
              let size = blob.byteSize else {
            throw GitHubError.api("This file doesn't exist on \(location.ref).")
        }
        var file = CodeFile(size: size, isBinary: blob.isBinary ?? false,
                            isTruncated: blob.isTruncated ?? false, text: blob.text)
        if CodeFile.isImage(location.path), size <= CodeFile.largestImage {
            file.image = try await rawContents(location)
        }
        return file
    }

    private func rawContents(_ location: CodeLocation) async throws -> Data {
        // Names may contain characters such as # or & that would otherwise cut the address short.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        var request = try makeRequest("/repos/\(location.repo.fullName)/contents/\(escaped(location.path))"
            + "?ref=\(escaped(location.qualifiedRef))")
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try validate(response, data)
        return data
    }
}
