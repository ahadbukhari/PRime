import Foundation

// MARK: - Wire format

nonisolated struct ReactionGroupDTO: Decodable, Sendable {
    nonisolated struct Reactors: Decodable, Sendable { let totalCount: Int }
    let content: String
    let viewerHasReacted: Bool?
    let reactors: Reactors?
}

nonisolated private extension Array where Element == ReactionGroupDTO {
    var models: [Reaction] {
        compactMap { group in
            let count = group.reactors?.totalCount ?? 0
            return count > 0 ? Reaction(content: group.content, count: count, isMine: group.viewerHasReacted ?? false) : nil
        }
    }
}

/// Anyone or anything GitHub can name: user, bot, team.
nonisolated struct NamedDTO: Decodable, Sendable {
    let __typename: String?
    let login: String?
    let name: String?
    let slug: String?
    let avatarUrl: URL?
    var person: Person? { (login ?? name).map { Person(login: $0, avatar: avatarUrl) } }

    /// What to send GitHub to request a review from them.
    var reviewerID: String? {
        if let slug { return ListChoice.teamPrefix + slug }
        guard let login else { return nil }
        return __typename == "Bot" ? "\(login)[bot]" : login
    }
}

nonisolated private func person(_ actor: ActorDTO?) -> Person {
    Person(login: actor?.login ?? "ghost", avatar: actor?.avatarUrl)
}

nonisolated struct CommentDTO: Decodable, Sendable {
    nonisolated struct ReviewRef: Decodable, Sendable { let id: String }

    let id: String
    let author: ActorDTO?
    let body: String?
    let createdAt: Date?
    let state: String?
    let url: URL?
    let authorAssociation: String?
    let reactionGroups: [ReactionGroupDTO]?
    let diffHunk: String?
    let pullRequestReview: ReviewRef?

    var model: ItemComment {
        ItemComment(id: id, author: author?.login ?? "ghost", avatar: author?.avatarUrl, body: body ?? "",
                    createdAt: createdAt ?? .now, reviewState: state, association: authorAssociation,
                    url: url, reactions: reactionGroups?.models ?? [])
    }
}

nonisolated struct ThreadDTO: Decodable, Sendable {
    let id: String
    let path: String
    let line: Int?
    let originalLine: Int?
    let isResolved: Bool
    let isOutdated: Bool
    let diffSide: String?
    let viewerCanReply: Bool?
    let viewerCanResolve: Bool?
    let viewerCanUnresolve: Bool?
    var comments: Nodes<CommentDTO>

    var model: ReviewThread? {
        let items = comments.items
        guard !items.isEmpty else { return nil }
        return ReviewThread(id: id, path: path, line: line ?? originalLine,
                            side: diffSide.flatMap(DiffSide.init) ?? .right, canReply: viewerCanReply ?? false,
                            canResolve: viewerCanResolve ?? false, canUnresolve: viewerCanUnresolve ?? false,
                            isResolved: isResolved,
                            isOutdated: isOutdated, diffHunk: items[0].diffHunk ?? "", comments: items.map(\.model))
    }
}

nonisolated struct TimelineNodeDTO: Decodable, Sendable {
    nonisolated struct Commit: Decodable, Sendable {
        nonisolated struct Author: Decodable, Sendable {
            let name: String?
            let avatarUrl: URL?
            let user: ActorDTO?
        }
        nonisolated struct Rollup: Decodable, Sendable { let state: String }

        let abbreviatedOid: String?
        let messageHeadline: String?
        let committedDate: Date?
        let url: URL?
        let author: Author?
        let statusCheckRollup: Rollup?
    }
    nonisolated struct Source: Decodable, Sendable {
        nonisolated struct Repository: Decodable, Sendable { let nameWithOwner: String }
        let number: Int?
        let title: String?
        let url: URL?
        let repository: Repository?
    }

    let typename: String
    let id: String?
    // Comments and reviews
    let author: ActorDTO?
    let body: String?
    let createdAt: Date?
    let state: String?
    let url: URL?
    let authorAssociation: String?
    let reactionGroups: [ReactionGroupDTO]?
    // Commits
    let commit: Commit?
    // Events
    let actor: ActorDTO?
    let mergeRefName: String?
    let mergeCommit: Commit?
    let stateReason: String?
    let requestedReviewer: NamedDTO?
    let beforeCommit: Commit?
    let afterCommit: Commit?
    let label: LabelDTO?
    let assignee: NamedDTO?
    let previousTitle: String?
    let currentTitle: String?
    let source: Source?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case id, author, body, createdAt, state, url, authorAssociation, reactionGroups, commit, actor, mergeRefName,
             mergeCommit, stateReason, requestedReviewer, beforeCommit, afterCommit, label, assignee,
             previousTitle, currentTitle, source
    }

    func entry(threads: [String: [ReviewThread]]) -> TimelineEntry? {
        guard let id else { return nil }
        switch typename {
        case "IssueComment", "PullRequestReview":
            var comment = ItemComment(id: id, author: author?.login ?? "ghost", avatar: author?.avatarUrl,
                                      body: body ?? "", createdAt: createdAt ?? .now, reviewState: state,
                                      association: authorAssociation, url: url,
                                      reactions: reactionGroups?.models ?? [])
            if typename == "PullRequestReview" {
                comment.threads = threads[id] ?? []
                // A pending review is the viewer's unsubmitted draft; empty "commented" reviews only wrap replies.
                if state == "PENDING" { return nil }
                if comment.body.isEmpty && comment.threads.isEmpty
                    && state != "APPROVED" && state != "CHANGES_REQUESTED" { return nil }
            }
            return .comment(comment)
        case "PullRequestCommit":
            guard let commit else { return nil }
            let author = Person(login: commit.author?.user?.login ?? commit.author?.name ?? "ghost",
                                avatar: commit.author?.user?.avatarUrl ?? commit.author?.avatarUrl)
            return .commit(CommitEntry(id: id, sha: commit.abbreviatedOid ?? "", headline: commit.messageHeadline ?? "",
                                       author: author, date: commit.committedDate ?? .now, url: commit.url,
                                       status: CIStatus(rollup: commit.statusCheckRollup?.state)))
        default:
            guard let kind else { return nil }
            return .event(TimelineEvent(id: id, kind: kind, actor: person(actor), date: createdAt ?? .now))
        }
    }

    private var kind: TimelineEvent.Kind? {
        switch typename {
        case "MergedEvent": .merged(into: mergeRefName ?? "the base branch", sha: mergeCommit?.abbreviatedOid)
        case "ClosedEvent": .closed(notPlanned: stateReason == "NOT_PLANNED")
        case "ReopenedEvent": .reopened
        case "ReviewRequestedEvent": .reviewRequested(requestedReviewer?.person?.login ?? "a team")
        case "HeadRefForcePushedEvent": .forcePushed(from: beforeCommit?.abbreviatedOid, to: afterCommit?.abbreviatedOid)
        case "ReadyForReviewEvent": .readyForReview
        case "ConvertToDraftEvent": .convertedToDraft
        case "LabeledEvent", "UnlabeledEvent":
            label.map { .labeled(IssueLabel(name: $0.name, color: $0.color), added: typename == "LabeledEvent") }
        case "AssignedEvent", "UnassignedEvent":
            assignee?.person.map { .assigned($0.login, added: typename == "AssignedEvent") }
        case "RenamedTitleEvent": .renamed(from: previousTitle ?? "", to: currentTitle ?? "")
        case "CrossReferencedEvent":
            source.flatMap { source in
                source.number.map {
                    .referenced(reference: "\(source.repository?.nameWithOwner ?? "") #\($0)",
                                title: source.title ?? "", url: source.url)
                }
            }
        default: nil
        }
    }
}

/// A list read from its newest end, one page at a time.
nonisolated struct Backlog<T: Decodable & Sendable>: Decodable, Sendable {
    nonisolated struct Page: Decodable, Sendable {
        let hasPreviousPage: Bool
        let startCursor: String?
    }
    let totalCount: Int?
    var pageInfo: Page?
    var nodes: [T?]?

    var items: [T] { nodes?.compactMap { $0 } ?? [] }
    /// Where the next older page ends, if there is one.
    var earlier: String? { pageInfo.flatMap { $0.hasPreviousPage ? $0.startCursor : nil } }

    mutating func prepend(_ older: Backlog) {
        nodes = (older.nodes ?? []) + (nodes ?? [])
        pageInfo = older.pageInfo
    }
}

/// The parts of a detail query that lists don't ask for.
nonisolated struct ConversationDTO: Decodable, Sendable {
    nonisolated struct Request: Decodable, Sendable { let requestedReviewer: NamedDTO? }
    nonisolated struct Review: Decodable, Sendable {
        let author: NamedDTO?
        let state: String
    }
    nonisolated struct Milestone: Decodable, Sendable { let title: String }
    nonisolated struct CommitNode: Decodable, Sendable {
        nonisolated struct Commit: Decodable, Sendable {
            nonisolated struct Rollup: Decodable, Sendable { let contexts: Nodes<Context>? }
            let statusCheckRollup: Rollup?
        }
        let commit: Commit
    }
    /// A check run or a commit status.
    nonisolated struct Context: Decodable, Sendable {
        let id: String?
        // Check run
        let name: String?
        let status: String?
        let conclusion: String?
        let detailsUrl: URL?
        // Commit status
        let context: String?
        let state: String?
        let targetUrl: URL?

        var model: Check? {
            guard let id, let title = name ?? context else { return nil }
            let result = conclusion ?? state ?? status ?? ""
            let health: CIStatus = switch result {
            case "SUCCESS", "NEUTRAL", "SKIPPED": .success
            case "FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED": .failure
            default: .pending
            }
            return Check(id: id, name: title, status: health,
                         outcome: result.replacingOccurrences(of: "_", with: " ").capitalized,
                         url: detailsUrl ?? targetUrl)
        }
    }

    let id: String
    let body: String?
    let createdAt: Date?
    let url: URL?
    let author: ActorDTO?
    let authorAssociation: String?
    let reactionGroups: [ReactionGroupDTO]?
    var timelineItems: Backlog<TimelineNodeDTO>?
    var reviewThreads: Backlog<ThreadDTO>?
    let changedFiles: Int?
    let reviewRequests: Nodes<Request>?
    let latestReviews: Nodes<Review>?
    let assignees: Nodes<ActorDTO>?
    let participants: Nodes<ActorDTO>?
    let milestone: Milestone?
    let checkCommits: Nodes<CommitNode>?
    // Pull requests only: what the viewer may change
    nonisolated struct Access: Decodable, Sendable {
        let viewerPermission: String?
        let isArchived: Bool?
        let autoMergeAllowed: Bool?
    }
    nonisolated struct AutoMergeRequest: Decodable, Sendable {
        let mergeMethod: String
        let enabledBy: ActorDTO?
    }
    let repository: Access?
    let viewerCanUpdate: Bool?
    let viewerCanAssign: Bool?
    let viewerCanLabel: Bool?
    let viewerCanUpdateBranch: Bool?
    let viewerCanEnableAutoMerge: Bool?
    let viewerCanDisableAutoMerge: Bool?
    let autoMergeRequest: AutoMergeRequest?

    private func management(of item: WorkItem) -> PRManagement {
        guard item.kind == .pullRequest, let repository, repository.isArchived != true else { return PRManagement() }
        let isOpen = item.state == .open
        let autoMerge = autoMergeRequest.flatMap { request in
            MergeMethod(rawValue: request.mergeMethod.lowercased()).map {
                AutoMerge(method: $0, enabledBy: request.enabledBy?.login)
            }
        }
        // GitHub lets the triage role and above ask for reviews.
        let canTriage = ["ADMIN", "MAINTAIN", "WRITE", "TRIAGE"].contains(repository.viewerPermission ?? "")
        return PRManagement(
            canEditTitle: viewerCanUpdate ?? false,
            canRequestReviews: isOpen && canTriage,
            canAssign: viewerCanAssign ?? false,
            canLabel: viewerCanLabel ?? false,
            canMarkReady: isOpen && item.isDraftPR && viewerCanUpdate == true,
            canConvertToDraft: isOpen && !item.isDraftPR && viewerCanUpdate == true,
            canUpdateBranch: isOpen && viewerCanUpdateBranch == true,
            canEnableAutoMerge: isOpen && autoMerge == nil && repository.autoMergeAllowed == true
                && viewerCanEnableAutoMerge == true && !item.mergeMethods.isEmpty,
            canDisableAutoMerge: isOpen && autoMerge != nil && viewerCanDisableAutoMerge == true,
            autoMerge: isOpen ? autoMerge : nil)
    }

    var entries: [TimelineEntry] {
        let nodes = timelineItems?.items ?? []
        let reviews = Set(nodes.filter { $0.typename == "PullRequestReview" && $0.state != "PENDING" }.compactMap(\.id))
        var threads: [String: [ReviewThread]] = [:]
        var loose: [TimelineEntry] = []
        for dto in reviewThreads?.items ?? [] {
            guard let thread = dto.model else { continue }
            // A thread whose review fell outside the fetched history stands on its own.
            if let review = dto.comments.items.first?.pullRequestReview?.id, reviews.contains(review) {
                threads[review, default: []].append(thread)
            } else {
                loose.append(.thread(thread))
            }
        }
        return (nodes.compactMap { $0.entry(threads: threads) } + loose).sorted { $0.date < $1.date }
    }

    var reviewers: [Reviewer] {
        var result: [Reviewer] = (reviewRequests?.items ?? []).compactMap {
            guard let named = $0.requestedReviewer, let who = named.person, let id = named.reviewerID else { return nil }
            return Reviewer(person: who, state: "REQUESTED", requestID: id)
        }
        // Someone asked to look again shows as requested, not with their earlier verdict.
        var seen = Set(result.map(\.id))
        for review in latestReviews?.items ?? [] where review.state != "PENDING" {
            guard let who = review.author?.person, let id = review.author?.reviewerID else { continue }
            if seen.insert(who.login).inserted {
                result.append(Reviewer(person: who, state: review.state, requestID: id))
            }
        }
        return result
    }

    func detail(item: WorkItem, files: [ChangedFile]) -> ItemDetail {
        let opening = ItemComment(id: id, author: item.author, avatar: item.authorAvatar, body: item.body,
                                  createdAt: createdAt ?? item.updatedAt, association: authorAssociation,
                                  url: url, reactions: reactionGroups?.models ?? [])
        let contexts = checkCommits?.items.first?.commit.statusCheckRollup?.contexts
        let checks = contexts?.items.compactMap(\.model) ?? []
        var detail = ItemDetail(item: item, timeline: entries, files: files, opening: opening, reviewers: reviewers,
                          assignees: assignees?.items.map { Person(login: $0.login, avatar: $0.avatarUrl) } ?? [],
                          participants: participants?.items.map { Person(login: $0.login, avatar: $0.avatarUrl) } ?? [],
                          checks: checks.sorted { Self.rank($0.status) < Self.rank($1.status) },
                          milestone: milestone?.title, management: management(of: item),
                          isTruncated: timelineItems?.pageInfo?.hasPreviousPage ?? false)
        detail.totalFiles = max(changedFiles ?? 0, files.count)
        if reviewThreads?.earlier != nil {
            detail.unloadedThreads = max(0, (reviewThreads?.totalCount ?? 0) - (reviewThreads?.nodes?.count ?? 0))
        }
        detail.unloadedChecks = max(0, (contexts?.totalCount ?? 0) - (contexts?.nodes?.count ?? 0))
        return detail
    }

    /// Failures first, then what is still running.
    private static func rank(_ status: CIStatus) -> Int {
        switch status {
        case .failure: 0
        case .pending: 1
        case .success: 2
        case .none: 3
        }
    }
}

/// One node, read both as a list item and as a conversation.
nonisolated struct DetailNodeDTO: Decodable, Sendable {
    let item: ItemDTO
    let conversation: ConversationDTO

    init(from decoder: any Decoder) throws {
        item = try ItemDTO(from: decoder)
        conversation = try ConversationDTO(from: decoder)
    }
}

// MARK: - Queries

nonisolated extension Query {
    private static let reactions = "reactionGroups { content viewerHasReacted reactors { totalCount } }"
    private static let actor = "login avatarUrl"
    private static let reviewerFields = """
    __typename
    ... on User { login avatarUrl } ... on Bot { login avatarUrl } ... on Mannequin { login avatarUrl }
    ... on Team { name slug }
    """
    private static let assigneeFields = """
    ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login }
    """

    private static let sharedTimeline = """
    ... on IssueComment { id body createdAt url authorAssociation author { \(actor) } \(reactions) }
    ... on ClosedEvent { id createdAt stateReason actor { \(actor) } }
    ... on ReopenedEvent { id createdAt actor { \(actor) } }
    ... on LabeledEvent { id createdAt actor { \(actor) } label { name color } }
    ... on UnlabeledEvent { id createdAt actor { \(actor) } label { name color } }
    ... on AssignedEvent { id createdAt actor { \(actor) } assignee { \(assigneeFields) } }
    ... on UnassignedEvent { id createdAt actor { \(actor) } assignee { \(assigneeFields) } }
    ... on RenamedTitleEvent { id createdAt actor { \(actor) } previousTitle currentTitle }
    ... on CrossReferencedEvent {
      id createdAt actor { \(actor) }
      source {
        ... on Issue { number title url repository { nameWithOwner } }
        ... on PullRequest { number title url repository { nameWithOwner } }
      }
    }
    """

    private static let sharedTypes = """
    ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
    UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT
    """

    private static let sharedDetail = """
    id number title body url updatedAt createdAt authorAssociation \(reactions)
    author { \(actor) }
    labels(first: 100) { nodes { name color } }
    comments { totalCount }
    assignees(first: 10) { nodes { \(actor) } }
    participants(first: 30) { nodes { \(actor) } }
    milestone { title }
    """

    /// `before` is empty for the newest page, or an argument naming where an older one ends.
    private static func reviewThreads(_ before: String = "") -> String {
        """
        reviewThreads(last: 50\(before)) { totalCount pageInfo { hasPreviousPage startCursor } nodes {
          id path line originalLine isResolved isOutdated diffSide
          viewerCanReply viewerCanResolve viewerCanUnresolve
          comments(first: 30) { pageInfo { hasNextPage endCursor } nodes { \(threadComment) } }
        } }
        """
    }

    private static let threadComment = """
    id body createdAt url diffHunk authorAssociation author { \(actor) } \(reactions)
    pullRequestReview { id }
    """

    private static func pullRequestTimeline(_ before: String = "") -> String {
        """
        timelineItems(last: 100\(before), itemTypes: [\(sharedTypes), PULL_REQUEST_COMMIT, PULL_REQUEST_REVIEW,
                      MERGED_EVENT, REVIEW_REQUESTED_EVENT, HEAD_REF_FORCE_PUSHED_EVENT,
                      READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT]) {
          pageInfo { hasPreviousPage startCursor }
          nodes {
            __typename
            \(sharedTimeline)
            ... on PullRequestReview { id body state createdAt url authorAssociation author { \(actor) } \(reactions) }
            ... on PullRequestCommit { id commit {
              abbreviatedOid messageHeadline committedDate url statusCheckRollup { state }
              author { name avatarUrl user { \(actor) } }
            } }
            ... on MergedEvent { id createdAt actor { \(actor) } mergeRefName mergeCommit: commit { abbreviatedOid } }
            ... on ReviewRequestedEvent { id createdAt actor { \(actor) } requestedReviewer { \(reviewerFields) } }
            ... on HeadRefForcePushedEvent {
              id createdAt actor { \(actor) } beforeCommit { abbreviatedOid } afterCommit { abbreviatedOid }
            }
            ... on ReadyForReviewEvent { id createdAt actor { \(actor) } }
            ... on ConvertToDraftEvent { id createdAt actor { \(actor) } }
          }
        }
        """
    }

    private static func issueTimeline(_ before: String = "") -> String {
        """
        timelineItems(last: 100\(before), itemTypes: [\(sharedTypes)]) {
          pageInfo { hasPreviousPage startCursor }
          nodes { __typename \(sharedTimeline) }
        }
        """
    }

    static let earlierTimeline = """
    query($id: ID!, $before: String!) {
      node(id: $id) {
        ... on PullRequest { \(pullRequestTimeline(", before: $before")) }
        ... on Issue { \(issueTimeline(", before: $before")) }
      }
    }
    """

    static let earlierThreads = """
    query($id: ID!, $before: String!) {
      node(id: $id) { ... on PullRequest { \(reviewThreads(", before: $before")) } }
    }
    """

    static let laterReplies = """
    query($id: ID!, $after: String!) {
      node(id: $id) {
        ... on PullRequestReviewThread { comments(first: 100, after: $after) {
          pageInfo { hasNextPage endCursor } nodes { \(threadComment) }
        } }
      }
    }
    """

    static let itemDetail = """
    query($id: ID!) {
      node(id: $id) {
        __typename
        ... on PullRequest {
          \(sharedDetail)
          state isDraft mergeable additions deletions reviewDecision headRefOid headRefName baseRefName
          repository {
            nameWithOwner mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed
            autoMergeAllowed isArchived viewerPermission
          }
          viewerCanUpdate viewerCanAssign viewerCanLabel viewerCanUpdateBranch
          viewerCanEnableAutoMerge viewerCanDisableAutoMerge
          autoMergeRequest { mergeMethod enabledBy { login } }
          commits(last: 1) { totalCount nodes { commit { statusCheckRollup { state } } } }
          checkCommits: commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 60) { totalCount nodes {
            ... on CheckRun { id name status conclusion detailsUrl }
            ... on StatusContext { id context state targetUrl }
          } } } } } }
          reviewRequests(first: 20) { nodes { requestedReviewer { \(reviewerFields) } } }
          latestReviews(first: 30) { nodes { state author { __typename \(actor) } } }
          changedFiles
          \(reviewThreads())
          \(pullRequestTimeline())
        }
        ... on Issue {
          \(sharedDetail)
          issueState: state
          repository { nameWithOwner }
          \(issueTimeline())
        }
      }
    }
    """

    static let addReaction = """
    mutation($subject: ID!, $content: ReactionContent!) {
      addReaction(input: {subjectId: $subject, content: $content}) { reaction { content } }
    }
    """

    static let removeReaction = """
    mutation($subject: ID!, $content: ReactionContent!) {
      removeReaction(input: {subjectId: $subject, content: $content}) { reaction { content } }
    }
    """

    static let projectInfo = """
    query($id: ID!) {
      node(id: $id) {
        ... on ProjectV2 {
          readme public createdAt
          creator { login avatarUrl }
          repositories(first: 30) { nodes { nameWithOwner } }
        }
      }
    }
    """
}

// MARK: - Calls

extension GitHubService {
    /// Adds as many older pages of history and code threads as `depth` asks for, and every reply of the threads.
    func fill(_ conversation: inout ConversationDTO, to depth: DetailDepth) async throws {
        nonisolated struct Response: Decodable {
            nonisolated struct Node: Decodable {
                let timelineItems: Backlog<TimelineNodeDTO>?
                let reviewThreads: Backlog<ThreadDTO>?
            }
            let node: Node
        }
        let id = conversation.id
        for _ in 1..<max(1, depth.timelinePages) {
            guard let cursor = conversation.timelineItems?.earlier,
                  let older = try await graphQL(Query.earlierTimeline, ["id": id, "before": cursor],
                                                as: Response.self).node.timelineItems else { break }
            conversation.timelineItems?.prepend(older)
        }
        for _ in 1..<max(1, depth.threadPages) {
            guard let cursor = conversation.reviewThreads?.earlier,
                  let older = try await graphQL(Query.earlierThreads, ["id": id, "before": cursor],
                                                as: Response.self).node.reviewThreads else { break }
            conversation.reviewThreads?.prepend(older)
        }
        guard var threads = conversation.reviewThreads?.nodes else { return }
        for index in threads.indices {
            guard var thread = threads[index] else { continue }
            thread.comments = try await allReplies(of: thread)
            threads[index] = thread
        }
        conversation.reviewThreads?.nodes = threads
    }

    /// A thread arrives with its first 30 comments; long ones are read to the end.
    private func allReplies(of thread: ThreadDTO) async throws -> Nodes<CommentDTO> {
        nonisolated struct Response: Decodable {
            nonisolated struct Node: Decodable { let comments: Nodes<CommentDTO> }
            let node: Node
        }
        var comments = thread.comments.nodes ?? []
        var info = thread.comments.pageInfo
        while let page = info, page.hasNextPage, let cursor = page.endCursor {
            let next = try await graphQL(Query.laterReplies, ["id": thread.id, "after": cursor],
                                         as: Response.self).node.comments
            comments += next.nodes ?? []
            info = next.pageInfo
        }
        return Nodes(nodes: comments, totalCount: nil, pageInfo: info)
    }

    func setReaction(_ content: String, on subjectID: String, added: Bool) async throws {
        nonisolated struct Ignored: Decodable {}
        _ = try await graphQL(added ? Query.addReaction : Query.removeReaction,
                              ["subject": subjectID, "content": content], as: Ignored.self)
    }

    func projectInfo(for project: Project) async throws -> ProjectInfo {
        nonisolated struct Response: Decodable {
            nonisolated struct Repository: Decodable { let nameWithOwner: String }
            nonisolated struct Node: Decodable {
                let readme: String?
                let `public`: Bool?
                let createdAt: Date?
                let creator: ActorDTO?
                let repositories: Nodes<Repository>?
            }
            let node: Node
        }
        let node = try await graphQL(Query.projectInfo, ["id": project.id], as: Response.self).node
        return ProjectInfo(readme: node.readme ?? "", isPublic: node.public, createdAt: node.createdAt,
                           creator: node.creator.map { Person(login: $0.login, avatar: $0.avatarUrl) },
                           repositories: node.repositories?.items.map(\.nameWithOwner) ?? [])
    }
}
