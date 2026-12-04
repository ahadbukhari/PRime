import Foundation

// Wire formats for GitHub's GraphQL API and their mapping to app models.

nonisolated struct Nodes<T: Decodable & Sendable>: Decodable, Sendable {
    let nodes: [T?]?
    let totalCount: Int?
    let pageInfo: PageInfo?
    var items: [T] { nodes?.compactMap { $0 } ?? [] }
}

nonisolated struct PageInfo: Decodable, Sendable {
    let hasNextPage: Bool
    let endCursor: String?
}

nonisolated struct Count: Decodable, Sendable { let totalCount: Int }

nonisolated struct ActorDTO: Decodable, Sendable {
    let login: String
    let avatarUrl: URL?
}

nonisolated struct LabelDTO: Decodable, Sendable {
    let name: String
    let color: String
}

nonisolated struct ItemDTO: Decodable, Sendable {
    nonisolated struct RepoRef: Decodable, Sendable {
        let nameWithOwner: String
        let mergeCommitAllowed: Bool?
        let squashMergeAllowed: Bool?
        let rebaseMergeAllowed: Bool?
    }
    nonisolated struct CommitNode: Decodable, Sendable {
        nonisolated struct Commit: Decodable, Sendable {
            nonisolated struct Rollup: Decodable, Sendable { let state: String }
            let statusCheckRollup: Rollup?
        }
        let commit: Commit
    }
    nonisolated struct CommentDTO: Decodable, Sendable {
        let id: String
        let author: ActorDTO?
        let body: String
        let createdAt: Date?
        let state: String?
    }

    let typename: String?
    let id: String?
    let number: Int?
    let title: String?
    let body: String?
    let url: URL?
    let state: String?
    let issueState: String?
    let updatedAt: Date?
    let repository: RepoRef?
    let author: ActorDTO?
    let comments: Nodes<CommentDTO>?
    let reviews: Nodes<CommentDTO>?
    let labels: Nodes<LabelDTO>?
    let isDraft: Bool?
    let mergeable: String?
    let additions: Int?
    let deletions: Int?
    let headRefOid: String?
    let headRefName: String?
    let baseRefName: String?
    let reviewDecision: String?
    let commits: Nodes<CommitNode>?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case id, number, title, body, url, state, issueState, updatedAt, repository, author, comments, reviews,
             labels, isDraft, mergeable, additions, deletions, headRefOid, headRefName, baseRefName,
             reviewDecision, commits
    }

    var model: WorkItem? {
        guard let id, let title else { return nil }
        let kind: ItemKind = switch typename {
        case "PullRequest": .pullRequest
        case "DraftIssue": .draft
        default: .issue
        }
        var item = WorkItem(id: id, kind: kind, title: title)
        item.number = number ?? 0
        item.body = body ?? ""
        item.url = url
        item.repo = repository?.nameWithOwner ?? ""
        item.author = author?.login ?? "ghost"
        item.authorAvatar = author?.avatarUrl
        item.state = (state ?? issueState).flatMap(ItemState.init(rawValue:)) ?? .open
        item.updatedAt = updatedAt ?? .now
        item.commentCount = comments?.totalCount ?? 0
        item.labels = labels?.items.map { IssueLabel(name: $0.name, color: $0.color) } ?? []
        item.isDraftPR = isDraft ?? false
        item.mergeable = mergeable ?? "UNKNOWN"
        item.additions = additions ?? 0
        item.deletions = deletions ?? 0
        item.headSHA = headRefOid
        item.commitCount = commits?.totalCount
        item.mergeMethods = MergeMethod.allCases.filter { method in
            switch method {
            case .merge: repository?.mergeCommitAllowed ?? true
            case .squash: repository?.squashMergeAllowed ?? true
            case .rebase: repository?.rebaseMergeAllowed ?? true
            }
        }
        item.headBranch = headRefName
        item.baseBranch = baseRefName
        item.reviewStatus = reviewDecision.flatMap(ReviewStatus.init(rawValue:)) ?? .none
        item.ciStatus = CIStatus(rollup: commits?.items.first?.commit.statusCheckRollup?.state)
        return item
    }

    var timeline: [ItemComment] {
        let all = (comments?.items ?? []) + (reviews?.items ?? []).filter {
            // Skip the empty wrapper reviews GitHub creates for inline comments.
            !$0.body.isEmpty || $0.state == "APPROVED" || $0.state == "CHANGES_REQUESTED"
        }
        return all.map {
            ItemComment(id: $0.id, author: $0.author?.login ?? "ghost", avatar: $0.author?.avatarUrl,
                        body: $0.body, createdAt: $0.createdAt ?? .now, reviewState: $0.state)
        }
        .sorted { $0.createdAt < $1.createdAt }
    }
}

nonisolated struct RepoDTO: Decodable, Sendable {
    nonisolated struct Language: Decodable, Sendable {
        let name: String
        let color: String?
    }
    nonisolated struct Branch: Decodable, Sendable { let name: String }

    let id: String
    let nameWithOwner: String
    let description: String?
    let url: URL
    let isPrivate: Bool
    let isFork: Bool
    let isArchived: Bool
    let stargazerCount: Int
    let forkCount: Int
    let pullRequests: Count
    let issues: Count
    let primaryLanguage: Language?
    let defaultBranchRef: Branch?
    let pushedAt: Date?

    var model: Repo {
        Repo(id: id, fullName: nameWithOwner, description: description ?? "", url: url,
             isPrivate: isPrivate, isFork: isFork, isArchived: isArchived, stars: stargazerCount,
             forks: forkCount, openPRs: pullRequests.totalCount, openIssues: issues.totalCount,
             language: primaryLanguage?.name, languageColor: primaryLanguage?.color,
             defaultBranch: defaultBranchRef?.name, pushedAt: pushedAt)
    }
}

nonisolated struct ProjectDTO: Decodable, Sendable {
    nonisolated struct Owner: Decodable, Sendable { let login: String? }

    let id: String
    let number: Int
    let title: String
    let shortDescription: String?
    let url: URL
    let closed: Bool
    let updatedAt: Date
    let owner: Owner?
    let items: Count

    var model: Project {
        Project(id: id, number: number, title: title, summary: shortDescription ?? "",
                owner: owner?.login ?? "", url: url, isClosed: closed,
                itemCount: items.totalCount, updatedAt: updatedAt)
    }
}

// MARK: - Queries

nonisolated enum Query {
    private static let pullRequestFields = """
    __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
    headRefOid headRefName baseRefName
    repository { nameWithOwner }
    author { login avatarUrl }
    comments { totalCount }
    labels(first: 8) { nodes { name color } }
    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    """

    // `state` is aliased because issues and pull requests use different enum types in the same union.
    private static let issueFields = """
    __typename id number title url issueState: state updatedAt
    repository { nameWithOwner }
    author { login avatarUrl }
    comments { totalCount }
    labels(first: 8) { nodes { name color } }
    """

    /// For selections on a union that may contain either kind.
    private static let itemFields = """
    ... on PullRequest { \(pullRequestFields) }
    ... on Issue { \(issueFields) }
    """

    static let viewer = "query { viewer { login name avatarUrl } }"

    static let search = """
    query($q: String!, $after: String) {
      search(query: $q, type: ISSUE, first: 50, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { \(itemFields) }
      }
    }
    """

    static let repositories = """
    query($cursor: String) {
      viewer {
        repositories(first: 50, after: $cursor,
                     affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
                     ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
                     orderBy: {field: PUSHED_AT, direction: DESC}) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id nameWithOwner description url isPrivate isFork isArchived stargazerCount forkCount pushedAt
            pullRequests(states: OPEN) { totalCount }
            issues(states: OPEN) { totalCount }
            primaryLanguage { name color }
            defaultBranchRef { name }
          }
        }
      }
    }
    """

    static let repoItems = """
    query($owner: String!, $name: String!) {
      repository(owner: $owner, name: $name) {
        pullRequests(first: 50, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(pullRequestFields) } }
        issues(first: 50, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(issueFields) } }
      }
    }
    """

    static let itemDetail = """
    query($id: ID!) {
      node(id: $id) {
        __typename
        ... on PullRequest {
          id number title body url state updatedAt isDraft mergeable additions deletions reviewDecision
          headRefOid headRefName baseRefName
          repository { nameWithOwner mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed }
          author { login avatarUrl }
          labels(first: 8) { nodes { name color } }
          commits(last: 1) { totalCount nodes { commit { statusCheckRollup { state } } } }
          comments(last: 100) { totalCount nodes { id body createdAt author { login avatarUrl } } }
          reviews(last: 50) { nodes { id body state createdAt author { login avatarUrl } } }
        }
        ... on Issue {
          id number title body url issueState: state updatedAt
          repository { nameWithOwner }
          author { login avatarUrl }
          labels(first: 8) { nodes { name color } }
          comments(last: 100) { totalCount nodes { id body createdAt author { login avatarUrl } } }
        }
      }
    }
    """

    private static let projectFields = """
    id number title shortDescription url closed updatedAt
    owner { ... on User { login } ... on Organization { login } }
    items { totalCount }
    """

    static let userProjects = """
    query {
      viewer { projectsV2(first: 50, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(projectFields) } } }
    }
    """

    static let orgProjects = """
    query {
      viewer {
        organizations(first: 30) {
          nodes { projectsV2(first: 30, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(projectFields) } } }
        }
      }
    }
    """

    static let board = """
    query($id: ID!, $cursor: String) {
      node(id: $id) {
        ... on ProjectV2 {
          field(name: "Status") { ... on ProjectV2SingleSelectField { id options { id name color } } }
          items(first: 100, after: $cursor) {
            pageInfo { hasNextPage endCursor }
            nodes {
              id
              fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { optionId } }
              content {
                \(itemFields)
                ... on DraftIssue { __typename id title body updatedAt }
              }
            }
          }
        }
      }
    }
    """

    static let moveCard = """
    mutation($project: ID!, $item: ID!, $field: ID!, $option: String!) {
      updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field,
                                            value: {singleSelectOptionId: $option}}) {
        projectV2Item { id }
      }
    }
    """

    static let clearCardStatus = """
    mutation($project: ID!, $item: ID!, $field: ID!) {
      clearProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field}) {
        projectV2Item { id }
      }
    }
    """
}
