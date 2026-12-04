import Foundation

nonisolated extension Query {
    static let branches = """
    query($owner: String!, $name: String!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        refs(refPrefix: "refs/heads/", first: 100, after: $cursor) {
          pageInfo { hasNextPage endCursor }
          nodes { name target { ... on Commit { committedDate } } }
        }
      }
    }
    """
}

extension GitHubService {
    /// Branches, most recently committed to first. Capped at 500.
    func branches(of repo: Repo) async throws -> [Branch] {
        nonisolated struct Response: Decodable {
            nonisolated struct Ref: Decodable {
                nonisolated struct Target: Decodable { let committedDate: Date? }
                let name: String
                let target: Target?
            }
            nonisolated struct Repository: Decodable { let refs: Nodes<Ref> }
            let repository: Repository
        }
        var result: [Branch] = []
        var cursor: String?
        for _ in 0..<5 {
            var variables = ["owner": repo.owner, "name": repo.name]
            if let cursor { variables["cursor"] = cursor }
            let refs = try await graphQL(Query.branches, variables, as: Response.self).repository.refs
            result += refs.items.map { Branch(name: $0.name, updated: $0.target?.committedDate) }
            guard let info = refs.pageInfo, info.hasNextPage else { break }
            cursor = info.endCursor
        }
        return result.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    func compare(base: String, head: String, in repo: String) async throws -> BranchComparison {
        nonisolated struct Response: Decodable {
            nonisolated struct Entry: Decodable {
                nonisolated struct Commit: Decodable { let message: String }
                let commit: Commit
            }
            nonisolated struct File: Decodable { let filename: String }
            let ahead_by: Int
            let behind_by: Int
            let commits: [Entry]
            let files: [File]?
        }
        // Branch names may contain characters such as # that would otherwise cut the path short.
        func escaped(_ name: String) -> String {
            name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        }
        let data = try await rest("/repos/\(repo)/compare/\(escaped(base))...\(escaped(head))?per_page=100")
        let response = try decoder.decode(Response.self, from: data)
        let messages = response.commits.map(\.commit.message)
        return BranchComparison(ahead: response.ahead_by, behind: response.behind_by,
                                files: response.files?.count ?? 0,
                                commits: messages.map { String($0.prefix { $0 != "\n" }) },
                                soleMessage: response.ahead_by == 1 ? messages.first : nil)
    }

    func createPullRequest(_ request: NewPullRequest, in repo: String) async throws -> WorkItem {
        nonisolated struct Created: Decodable {
            nonisolated struct User: Decodable {
                let login: String
                let avatar_url: URL?
            }
            let node_id: String
            let number: Int
            let title: String
            let body: String?
            let html_url: URL
            let user: User?
        }
        let data = try await rest("/repos/\(repo)/pulls", method: "POST", body: request)
        let created = try decoder.decode(Created.self, from: data)
        var item = WorkItem(id: created.node_id, kind: .pullRequest, title: created.title)
        item.number = created.number
        item.body = created.body ?? ""
        item.url = created.html_url
        item.repo = repo
        item.author = created.user?.login ?? "ghost"
        item.authorAvatar = created.user?.avatar_url
        item.isDraftPR = request.draft
        item.headBranch = request.head
        item.baseBranch = request.base
        return item
    }
}
