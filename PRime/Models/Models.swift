import Foundation

// All models are `nonisolated` so they can be decoded off the main actor.

nonisolated struct Viewer: Hashable, Sendable, Codable {
    let login: String
    let name: String?
    let avatarURL: URL?
}

// MARK: - Work items (pull requests, issues, drafts)

nonisolated enum ItemKind: String, Sendable, Codable {
    case pullRequest, issue, draft
}

nonisolated enum ItemState: String, Sendable, Codable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
}

nonisolated enum CIStatus: String, Sendable, Codable {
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

nonisolated enum ReviewStatus: String, Sendable, Codable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
    case none = "NONE"
}

nonisolated struct IssueLabel: Hashable, Sendable, Identifiable, Codable {
    let name: String
    let color: String
    var id: String { name }
}

nonisolated struct WorkItem: Identifiable, Hashable, Sendable, Codable {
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

nonisolated struct ChangedFile: Identifiable, Hashable, Sendable, Decodable {
    var id: String { filename }
    let filename: String
    let status: String
    let additions: Int
    let deletions: Int
    let patch: String?
    /// The old path of a renamed file.
    var previous_filename: String? = nil
}

nonisolated enum PRFilter: String, CaseIterable, Identifiable, Sendable, Codable {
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
        searchQueries(login: login, state: .open)[0]
    }

    /// One search per query; their results are combined.
    func searchQueries(login: String, state: PRState) -> [String] {
        let base = "is:pr \(state.qualifier) sort:updated-desc "
        let people: [String] = switch self {
        // GitHub drops the request once you review, so past pull requests need both searches.
        case .reviewRequested where state != .open: ["review-requested:@me", "reviewed-by:@me -author:@me"]
        case .reviewRequested: ["review-requested:@me"]
        case .created: ["author:@me"]
        case .assigned: ["assignee:@me"]
        case .myRepos: ["user:\(login)"]
        case .involved: ["involves:@me"]
        }
        return people.map { base + $0 }
    }
}

/// Which pull requests a list shows.
nonisolated enum PRState: String, CaseIterable, Identifiable, Codable, Sendable {
    case open = "Open"
    case merged = "Merged"
    case closed = "Closed"
    case all = "All"

    var id: String { rawValue }

    var qualifier: String {
        switch self {
        case .open: "is:open archived:false"
        case .merged: "is:merged"
        case .closed: "is:closed is:unmerged"
        case .all: ""
        }
    }
}

/// The wording of the commit a merge creates.
nonisolated struct MergeMessage: Sendable {
    var headline: String
    var body: String
}

nonisolated enum MergeMethod: String, CaseIterable, Identifiable, Sendable, Codable {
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

/// The pages of a list loaded so far, and whether GitHub has more.
nonisolated struct ItemPages: Sendable {
    var items: [WorkItem] = []
    /// How many there are in all, loaded or not.
    var total = 0
    var hasMore = false

    /// Adds a page, leaving out anything that moved between pages while they were read.
    mutating func append(_ page: [WorkItem]) {
        let known = Set(items.map(\.id))
        items += page.filter { !known.contains($0.id) }
    }

    /// The number to show: GitHub's while there is more to load.
    var count: Int { hasMore ? max(total, items.count) : items.count }
}

// MARK: - Repositories

nonisolated struct Repo: Identifiable, Hashable, Sendable, Codable {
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

nonisolated struct Project: Identifiable, Hashable, Sendable, Codable {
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

/// The long-form description of a project and the facts around it.
nonisolated struct ProjectInfo: Sendable {
    var readme = ""
    var isPublic: Bool?
    var createdAt: Date?
    var creator: Person?
    var repositories: [String] = []
}
