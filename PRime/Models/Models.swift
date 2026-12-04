import Foundation

// All models are `nonisolated` so they can be decoded off the main actor.

nonisolated struct Viewer: Hashable, Sendable {
    let login: String
    let name: String?
    let avatarURL: URL?
}

// MARK: - Work items (pull requests, issues, drafts)

nonisolated enum ItemKind: String, Sendable {
    case pullRequest, issue, draft
}

nonisolated enum ItemState: String, Sendable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
}

nonisolated enum CIStatus: String, Sendable {
    case success, failure, pending, none

    init(rollup: String?) {
        switch rollup {
        case "SUCCESS": self = .success
        case "FAILURE", "ERROR": self = .failure
        case "PENDING", "EXPECTED": self = .pending
        default: self = .none
        }
    }
}

nonisolated enum ReviewStatus: String, Sendable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
    case none = "NONE"
}

nonisolated struct IssueLabel: Hashable, Sendable, Identifiable {
    let name: String
    let color: String
    var id: String { name }
}

nonisolated struct WorkItem: Identifiable, Hashable, Sendable {
    let id: String
    var kind: ItemKind
    var number: Int = 0
    var title: String
    var body: String = ""
    var url: URL?
    /// "owner/name". Empty for project draft issues.
    var repo: String = ""
    var author: String = "ghost"
    var authorAvatar: URL?
    var state: ItemState = .open
    var updatedAt: Date = .now
    var commentCount: Int = 0
    var labels: [IssueLabel] = []

    // Pull request only
    var isDraftPR = false
    var mergeable = "UNKNOWN"
    var additions = 0
    var deletions = 0
    var headSHA: String?
    var commitCount: Int?
    /// Merge methods the repository allows (known once details are loaded).
    var mergeMethods = MergeMethod.allCases
    var headBranch: String?
    var baseBranch: String?
    var ciStatus: CIStatus = .none
    var reviewStatus: ReviewStatus = .none
}

nonisolated struct ItemComment: Identifiable, Hashable, Sendable {
    let id: String
    let author: String
    let avatar: URL?
    let body: String
    let createdAt: Date
    /// Set for reviews: APPROVED, CHANGES_REQUESTED, COMMENTED…
    var reviewState: String?
}

nonisolated struct ChangedFile: Identifiable, Hashable, Sendable, Decodable {
    var id: String { filename }
    let filename: String
    let status: String
    let additions: Int
    let deletions: Int
    let patch: String?
}

nonisolated struct ItemDetail: Sendable {
    var item: WorkItem
    var timeline: [ItemComment]
    var files: [ChangedFile]
}

nonisolated enum PRFilter: String, CaseIterable, Identifiable, Sendable {
    case reviewRequested = "Review Requests"
    case created = "Created by Me"
    case assigned = "Assigned to Me"
    case myRepos = "In My Repos"
    case involved = "Involving Me"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .reviewRequested: "eye"
        case .created: "person"
        case .assigned: "person.badge.clock"
        case .myRepos: "tray.full"
        case .involved: "bubble.left.and.bubble.right"
        }
    }

    func searchQuery(login: String) -> String {
        let base = "is:pr is:open archived:false sort:updated-desc "
        return switch self {
        case .reviewRequested: base + "review-requested:@me"
        case .created: base + "author:@me"
        case .assigned: base + "assignee:@me"
        case .myRepos: base + "user:\(login)"
        case .involved: base + "involves:@me"
        }
    }
}

nonisolated enum MergeMethod: String, CaseIterable, Identifiable, Sendable {
    case merge, squash, rebase
    var id: String { rawValue }
    /// Name in the method menu.
    var label: String {
        switch self {
        case .merge: "Create a merge commit"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }

    /// Title of the main merge button.
    var buttonTitle: String {
        self == .merge ? "Merge pull request" : label
    }

    func explanation(commits: Int?) -> String {
        let subject = switch commits {
        case 1?: "The 1 commit"
        case let count?: "The \(count) commits"
        case nil: "The commits"
        }
        return switch self {
        case .merge: "All commits from this branch will be added to the base branch via a merge commit."
        case .squash: "\(subject) from this branch will be combined into one commit in the base branch."
        case .rebase: "\(subject) from this branch will be rebased and added to the base branch."
        }
    }
}

// MARK: - Repositories

nonisolated struct Repo: Identifiable, Hashable, Sendable {
    let id: String
    let fullName: String
    let description: String
    let url: URL
    let isPrivate: Bool
    let isFork: Bool
    let isArchived: Bool
    let stars: Int
    let forks: Int
    let openPRs: Int
    let openIssues: Int
    let language: String?
    let languageColor: String?
    let defaultBranch: String?
    let pushedAt: Date?

    var owner: String { String(fullName.prefix { $0 != "/" }) }
    var name: String { String(fullName.drop { $0 != "/" }.dropFirst()) }
}

// MARK: - GitHub Projects

nonisolated struct Project: Identifiable, Hashable, Sendable {
    let id: String
    let number: Int
    let title: String
    let summary: String
    let owner: String
    let url: URL
    let isClosed: Bool
    let itemCount: Int
    let updatedAt: Date
}

nonisolated struct StatusOption: Identifiable, Hashable, Sendable, Decodable {
    let id: String
    let name: String
    let color: String
}

nonisolated struct ProjectCard: Identifiable, Hashable, Sendable {
    /// The project item id (not the issue / PR id).
    let id: String
    var statusOptionID: String?
    let item: WorkItem
}

nonisolated struct ProjectBoard: Sendable {
    let projectID: String
    let statusFieldID: String?
    let columns: [StatusOption]
    var cards: [ProjectCard]
}
