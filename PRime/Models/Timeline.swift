import Foundation

// Everything shown in the conversation of a pull request or issue.

nonisolated struct Person: Hashable, Sendable, Identifiable {
    let login: String
    var avatar: URL?
    var id: String { login }
}

nonisolated struct Reaction: Hashable, Sendable, Identifiable {
    /// GitHub's name for it: THUMBS_UP, ROCKET…
    let content: String
    var count: Int
    var isMine = false
    var id: String { content }

    static let all = ["THUMBS_UP", "THUMBS_DOWN", "LAUGH", "HOORAY", "CONFUSED", "HEART", "ROCKET", "EYES"]

    static func emoji(_ content: String) -> String {
        switch content {
        case "THUMBS_UP": "👍"
        case "THUMBS_DOWN": "👎"
        case "LAUGH": "😄"
        case "HOORAY": "🎉"
        case "CONFUSED": "😕"
        case "HEART": "❤️"
        case "ROCKET": "🚀"
        case "EYES": "👀"
        default: "•"
        }
    }
}

nonisolated struct ItemComment: Identifiable, Hashable, Sendable {
    let id: String
    let author: String
    let avatar: URL?
    let body: String
    let createdAt: Date
    /// Set for reviews: APPROVED, CHANGES_REQUESTED, COMMENTED…
    var reviewState: String?
    /// OWNER, MEMBER, COLLABORATOR, CONTRIBUTOR…
    var association: String?
    var url: URL?
    var reactions: [Reaction] = []
    /// Inline code comments that were started by this review.
    var threads: [ReviewThread] = []
}

/// A conversation attached to a line of the diff.
nonisolated struct ReviewThread: Identifiable, Hashable, Sendable {
    let id: String
    let path: String
    var line: Int?
    var side = DiffSide.right
    var canReply = false
    var canResolve = false
    var canUnresolve = false
    var isResolved = false
    var isOutdated = false
    var diffHunk = ""
    var comments: [ItemComment]
}

nonisolated struct CommitEntry: Identifiable, Hashable, Sendable {
    let id: String
    let sha: String
    let headline: String
    let author: Person
    let date: Date
    var url: URL?
    var status = CIStatus.none
}

nonisolated struct TimelineEvent: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case merged(into: String, sha: String?)
        case closed(notPlanned: Bool)
        case reopened
        case reviewRequested(String)
        case forcePushed(from: String?, to: String?)
        case readyForReview
        case convertedToDraft
        case labeled(IssueLabel, added: Bool)
        case assigned(String, added: Bool)
        case renamed(from: String, to: String)
        case referenced(reference: String, title: String, url: URL?)
    }

    let id: String
    let kind: Kind
    let actor: Person
    let date: Date
}

nonisolated enum TimelineEntry: Identifiable, Hashable, Sendable {
    case comment(ItemComment)
    case thread(ReviewThread)
    case commit(CommitEntry)
    case event(TimelineEvent)

    var id: String {
        switch self {
        case .comment(let comment): comment.id
        case .thread(let thread): thread.id
        case .commit(let commit): commit.id
        case .event(let event): event.id
        }
    }

    var date: Date {
        switch self {
        case .comment(let comment): comment.createdAt
        case .thread(let thread): thread.comments.first?.createdAt ?? .distantPast
        case .commit(let commit): commit.date
        case .event(let event): event.date
        }
    }

    var isDiscussion: Bool {
        switch self {
        case .comment, .thread: true
        case .commit, .event: false
        }
    }
}

/// Consecutive commits collapse into one block of the timeline.
nonisolated enum TimelineBlock: Identifiable, Hashable, Sendable {
    case single(TimelineEntry)
    case commits([CommitEntry])

    var id: String {
        switch self {
        case .single(let entry): entry.id
        case .commits(let commits): "commits:\(commits.first?.id ?? "")"
        }
    }

    static func group(_ entries: [TimelineEntry]) -> [TimelineBlock] {
        var blocks: [TimelineBlock] = []
        for entry in entries {
            guard case .commit(let commit) = entry else {
                blocks.append(.single(entry))
                continue
            }
            if case .commits(let earlier) = blocks.last {
                blocks[blocks.count - 1] = .commits(earlier + [commit])
            } else {
                blocks.append(.commits([commit]))
            }
        }
        return blocks
    }
}

nonisolated struct Reviewer: Identifiable, Hashable, Sendable {
    let person: Person
    /// APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED or REQUESTED.
    let state: String
    /// What to send GitHub to ask them for a review, or to withdraw the request.
    let requestID: String
    var id: String { person.login }

    init(person: Person, state: String, requestID: String? = nil) {
        self.person = person
        self.state = state
        self.requestID = requestID ?? person.login
    }
}

nonisolated struct Check: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let status: CIStatus
    let outcome: String
    var url: URL?
}

/// How much of a long pull request or issue to fetch. Each "load more" adds a page.
nonisolated struct DetailDepth: Sendable, Equatable {
    /// Pages of 100 changed files.
    var filePages = 3
    /// Pages of 100 timeline events and of 50 code threads, counted back from the newest.
    var timelinePages = 1
    var threadPages = 1

    /// GitHub's file listing stops at 3,000 files.
    static let maxFilePages = 30
}

nonisolated struct ItemDetail: Sendable {
    var item: WorkItem
    var timeline: [TimelineEntry]
    var files: [ChangedFile]
    /// Which files the viewer has ticked off, by path. Nil when GitHub didn't say.
    var viewed: [String: ViewedState]?
    /// The opening description, with its own reactions.
    var opening: ItemComment
    var reviewers: [Reviewer] = []
    var assignees: [Person] = []
    var participants: [Person] = []
    var checks: [Check] = []
    var milestone: String?
    var management = PRManagement()
    /// True when GitHub has more history than was fetched.
    var isTruncated = false
    /// Changed files in the pull request, which may be more than were fetched.
    var totalFiles = 0
    var canLoadMoreFiles = false
    /// Older code threads, and checks, GitHub has beyond those fetched.
    var unloadedThreads = 0
    var unloadedChecks = 0

    var unloadedFiles: Int { max(0, totalFiles - files.count) }

    /// Every code thread, whether it arrived with a review or on its own.
    var threads: [ReviewThread] {
        timeline.flatMap { entry -> [ReviewThread] in
            switch entry {
            case .comment(let comment): comment.threads
            case .thread(let thread): [thread]
            case .commit, .event: []
            }
        }
    }
}
