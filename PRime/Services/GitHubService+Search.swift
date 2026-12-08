import Foundation

// Searching all of GitHub for the ⌘K panel: one request for repositories, pull requests and issues together.

nonisolated private struct SearchPayload: Encodable {
    let query: String
    let variables: [String: String]
}

extension GitHubService {
    func resolve(_ reference: QuickReference) async throws -> GitHubSearchResults {
        nonisolated struct Response: Decodable {
            let repository: Repository?
            nonisolated struct Repository: Decodable {
                let item: ItemDTO?
            }
        }
        let variables = ["owner": reference.owner, "name": reference.name]
        guard let number = reference.number else {
            nonisolated struct RepoResponse: Decodable { let repository: RepoDTO? }
            let query = """
            query($owner: String!, $name: String!) {
              repository(owner: $owner, name: $name) { \(Query.repoFields) }
            }
            """
            let repo = try await graphQL(query, variables, as: RepoResponse.self).repository?.model
            return GitHubSearchResults(repos: [repo].compactMap { $0 })
        }
        let query = """
        query($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) { item: issueOrPullRequest(number: \(number)) { \(Query.itemFields) } }
        }
        """
        let item = try await graphQL(query, variables, as: Response.self).repository?.item?.model
        return GitHubSearchResults(items: [item].compactMap { $0 }.filter(reference.matches))
    }

    /// Throws `SearchLimited` when GitHub asks to wait.
    func searchEverything(_ text: String) async throws -> GitHubSearchResults {
        nonisolated struct Reference: Decodable { let issueOrPullRequest: ItemDTO? }
        nonisolated struct Response: Decodable {
            let repos: Nodes<RepoDTO>?
            let prs: Nodes<ItemDTO>?
            let issues: Nodes<ItemDTO>?
            let typed: Nodes<ItemDTO>?
            let reference: Reference?
        }
        nonisolated struct Envelope: Decodable {
            nonisolated struct Failure: Decodable { let message: String }
            let data: Response?
            let errors: [Failure]?
        }

        var variables: [String: String] = [:]
        var parts: [String] = []
        let words = text.lowercased().split(separator: " ")
        // Someone who names a kind of item wants only items, searched as written.
        if words.contains(where: { ["is:pr", "is:issue", "type:pr", "type:issue"].contains($0) }) {
            variables["typed"] = text
            parts.append("typed: search(query: $typed, type: ISSUE, first: 12) { nodes { \(Query.itemFields) } }")
        } else {
            variables["repoQuery"] = text
            variables["prQuery"] = "\(text) is:pr"
            variables["issueQuery"] = "\(text) is:issue"
            parts.append("repos: search(query: $repoQuery, type: REPOSITORY, first: 6) { nodes { ... on Repository { \(Query.repoFields) } } }")
            parts.append("prs: search(query: $prQuery, type: ISSUE, first: 6) { nodes { \(Query.itemFields) } }")
            parts.append("issues: search(query: $issueQuery, type: ISSUE, first: 6) { nodes { \(Query.itemFields) } }")
        }
        // "owner/name#12" names one item, which a text search would not find.
        if let match = text.wholeMatch(of: /([A-Za-z0-9_.\-]+)\/([A-Za-z0-9_.\-]+)#([0-9]{1,9})/) {
            variables["owner"] = String(match.1)
            variables["name"] = String(match.2)
            parts.append("reference: repository(owner: $owner, name: $name) { issueOrPullRequest(number: \(match.3)) { \(Query.itemFields) } }")
        }
        let declarations = variables.keys.sorted().map { "$\($0): String!" }.joined(separator: ", ")
        let query = "query(\(declarations)) {\n\(parts.joined(separator: "\n"))\n}"

        var request = try makeRequest("/graphql")
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(SearchPayload(query: query, variables: variables))
        let data: Data, response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch let limit as RateLimit {
            throw SearchLimited(until: limit.until)
        }
        try validate(response, data)
        let envelope = try? decoder.decode(Envelope.self, from: data)
        let messages = (envelope?.errors?.map(\.message) ?? [])
            + [(try? decoder.decode(ErrorBody.self, from: data))?.message].compactMap { $0 }
        guard let found = envelope?.data else {
            throw GitHubError.api(messages.first ?? "Unexpected response from GitHub.")
        }
        var results = GitHubSearchResults()
        results.repos = found.repos?.items.map(\.model) ?? []
        let items = [found.reference?.issueOrPullRequest?.model].compactMap { $0 }
            + ((found.typed?.items ?? []) + (found.prs?.items ?? []) + (found.issues?.items ?? [])).compactMap(\.model)
        var seen: Set<String> = []
        results.items = items.filter { seen.insert($0.id).inserted }
        return results
    }
}
