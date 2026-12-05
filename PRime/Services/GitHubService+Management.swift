import Foundation

nonisolated extension Query {
    static let assignableUsers = """
    query($owner: String!, $name: String!, $search: String) {
      repository(owner: $owner, name: $name) {
        assignableUsers(first: 50, query: $search) { nodes { login avatarUrl } }
      }
    }
    """

    static let repoLabels = """
    query($owner: String!, $name: String!, $search: String) {
      repository(owner: $owner, name: $name) {
        labels(first: 100, query: $search, orderBy: {field: NAME, direction: ASC}) { nodes { name color } }
      }
    }
    """

    static let markReady = """
    mutation($id: ID!) {
      markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { id } }
    }
    """

    static let convertToDraft = """
    mutation($id: ID!) {
      convertPullRequestToDraft(input: {pullRequestId: $id}) { pullRequest { id } }
    }
    """

    static let updateBranch = """
    mutation($id: ID!, $head: GitObjectID) {
      updatePullRequestBranch(input: {pullRequestId: $id, expectedHeadOid: $head}) { pullRequest { id } }
    }
    """

    static let enableAutoMerge = """
    mutation($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID, $headline: String, $body: String) {
      enablePullRequestAutoMerge(input: {pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head,
                                         commitHeadline: $headline, commitBody: $body}) { pullRequest { id } }
    }
    """

    static let disableAutoMerge = """
    mutation($id: ID!) {
      disablePullRequestAutoMerge(input: {pullRequestId: $id}) { pullRequest { id } }
    }
    """
}

extension GitHubService {
    // MARK: - What can be chosen

    /// People, teams or labels of the item's repository whose name contains `search`.
    func choices(for list: ManagedList, of item: WorkItem, matching search: String) async throws -> [ListChoice] {
        let parts = item.repo.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return [] }
        var variables = ["owner": parts[0], "name": parts[1]]
        if !search.isEmpty { variables["search"] = search }

        if list == .labels {
            nonisolated struct Response: Decodable {
                nonisolated struct Repository: Decodable { let labels: Nodes<LabelDTO> }
                let repository: Repository
            }
            return try await graphQL(Query.repoLabels, variables, as: Response.self).repository.labels.items
                .map { ListChoice(id: $0.name, title: $0.name, color: $0.color) }
        }

        nonisolated struct Response: Decodable {
            nonisolated struct Repository: Decodable { let assignableUsers: Nodes<ActorDTO> }
            let repository: Repository
        }
        let users = try await graphQL(Query.assignableUsers, variables, as: Response.self).repository.assignableUsers
            .items.map { ListChoice(id: $0.login, title: $0.login, avatar: $0.avatarUrl) }
        guard list == .reviewers else { return users }
        let teams = await teams(of: item.repo).filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
        }
        return teams + users.filter { $0.id != item.author }
    }

    /// Teams with access to the repository. Empty for personal repositories, and when GitHub won't list them.
    private func teams(of repo: String) async -> [ListChoice] {
        nonisolated struct Team: Decodable {
            let name: String
            let slug: String
        }
        guard let data = try? await rest("/repos/\(repo)/teams?per_page=100"),
              let teams = try? decoder.decode([Team].self, from: data) else { return [] }
        return teams.map { ListChoice(id: ListChoice.teamPrefix + $0.slug, title: $0.name) }
    }

    // MARK: - Changes

    func apply(_ change: ListChange, to list: ManagedList, of item: WorkItem) async throws {
        switch list {
        case .reviewers: try await changeReviewers(change, of: item)
        case .assignees: try await changeAssignees(change, of: item)
        case .labels: try await changeLabels(change, of: item)
        }
    }

    private func changeReviewers(_ change: ListChange, of item: WorkItem) async throws {
        func payload(_ ids: [String]) -> [String: [String]] {
            let prefix = ListChoice.teamPrefix
            return ["reviewers": ids.filter { !$0.hasPrefix(prefix) },
                    "team_reviewers": ids.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }]
        }
        let path = "/repos/\(item.repo)/pulls/\(item.number)/requested_reviewers"
        if !change.removed.isEmpty { try await rest(path, method: "DELETE", body: payload(change.removed)) }
        if !change.added.isEmpty { try await rest(path, method: "POST", body: payload(change.added)) }
    }

    private func changeAssignees(_ change: ListChange, of item: WorkItem) async throws {
        nonisolated struct Issue: Decodable {
            nonisolated struct User: Decodable { let login: String }
            let assignees: [User]
        }
        let path = "/repos/\(item.repo)/issues/\(item.number)/assignees"
        // Removing first makes room when the list is full.
        if !change.removed.isEmpty { try await rest(path, method: "DELETE", body: ["assignees": change.removed]) }
        guard !change.added.isEmpty else { return }
        let data = try await rest(path, method: "POST", body: ["assignees": change.added])
        // GitHub reports success even for people it leaves out.
        let assigned = Set(try decoder.decode(Issue.self, from: data).assignees.map { $0.login.lowercased() })
        let ignored = change.added.filter { !assigned.contains($0.lowercased()) }
        if !ignored.isEmpty {
            throw GitHubError.api("GitHub didn't assign \(ignored.formatted(.list(type: .and))).")
        }
    }

    /// Adds and removes one by one rather than replacing the set, so labels others just added survive.
    private func changeLabels(_ change: ListChange, of item: WorkItem) async throws {
        let path = "/repos/\(item.repo)/issues/\(item.number)/labels"
        if !change.added.isEmpty { try await rest(path, method: "POST", body: ["labels": change.added]) }
        for name in change.removed {
            // A label name may contain a slash, which must not split the path.
            let escaped = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
            try await rest("\(path)/\(escaped)", method: "DELETE")
        }
    }

    func setTitle(_ title: String, of item: WorkItem) async throws {
        try await rest("/repos/\(item.repo)/pulls/\(item.number)", method: "PATCH", body: ["title": title])
    }

    func markReadyForReview(_ item: WorkItem) async throws {
        try await mutate(Query.markReady, ["id": item.id])
    }

    func convertToDraft(_ item: WorkItem) async throws {
        try await mutate(Query.convertToDraft, ["id": item.id])
    }

    /// Merges the base branch into the pull request's branch.
    func updateBranch(_ item: WorkItem) async throws {
        var variables = ["id": item.id]
        // GitHub refuses if new commits arrived since this PR was displayed.
        if let sha = item.headSHA { variables["head"] = sha }
        try await mutate(Query.updateBranch, variables)
    }

    func enableAutoMerge(_ item: WorkItem, method: MergeMethod, message: MergeMessage?) async throws {
        var variables = ["id": item.id, "method": method.rawValue.uppercased()]
        if let sha = item.headSHA { variables["head"] = sha }
        if let message {
            if !message.headline.isEmpty { variables["headline"] = message.headline }
            variables["body"] = message.body
        }
        try await mutate(Query.enableAutoMerge, variables)
    }

    func disableAutoMerge(_ item: WorkItem) async throws {
        try await mutate(Query.disableAutoMerge, ["id": item.id])
    }

    private func mutate(_ query: String, _ variables: [String: String]) async throws {
        nonisolated struct Ignored: Decodable {}
        _ = try await graphQL(query, variables, as: Ignored.self)
    }
}
