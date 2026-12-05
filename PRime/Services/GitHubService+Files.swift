import Foundation

// Which changed files the viewer has ticked off. Only GraphQL knows this.

nonisolated private extension Query {
    static let viewedFiles = """
    query($id: ID!, $cursor: String) {
      node(id: $id) { ... on PullRequest { files(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { path viewerViewedState }
      } } }
    }
    """

    static let markViewed = """
    mutation($id: ID!, $path: String!) {
      markFileAsViewed(input: {pullRequestId: $id, path: $path}) { clientMutationId }
    }
    """

    static let unmarkViewed = """
    mutation($id: ID!, $path: String!) {
      unmarkFileAsViewed(input: {pullRequestId: $id, path: $path}) { clientMutationId }
    }
    """
}

extension GitHubService {
    /// By path. Covers as many files as the file list does.
    func viewedStates(of item: WorkItem, pages: Int) async throws -> [String: ViewedState] {
        nonisolated struct Response: Decodable {
            nonisolated struct File: Decodable, Sendable {
                let path: String
                let viewerViewedState: ViewedState
            }
            nonisolated struct Node: Decodable { let files: Nodes<File> }
            let node: Node
        }
        var result: [String: ViewedState] = [:]
        var cursor: String?
        for _ in 0..<pages {
            var variables = ["id": item.id]
            if let cursor { variables["cursor"] = cursor }
            let files = try await graphQL(Query.viewedFiles, variables, as: Response.self).node.files
            for file in files.items { result[file.path] = file.viewerViewedState }
            guard let info = files.pageInfo, info.hasNextPage else { break }
            cursor = info.endCursor
        }
        return result
    }

    func setViewed(_ viewed: Bool, path: String, of item: WorkItem) async throws {
        nonisolated struct Ignored: Decodable {}
        _ = try await graphQL(viewed ? Query.markViewed : Query.unmarkViewed,
                              ["id": item.id, "path": path], as: Ignored.self)
    }
}
