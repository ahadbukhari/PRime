import Foundation

/// One thread in the GitHub notification inbox. Named to stay clear of Foundation's `Notification`.
nonisolated struct InboxNotification: Identifiable, Hashable, Sendable, Codable {
    /// The thread id used by the notifications API.
    let id: String
    var unread: Bool
    let reason: String
    let updatedAt: Date
    let title: String
    /// "PullRequest", "Issue", "Release", "CheckSuite"…
    let subjectType: String
    /// API address of the subject; GitHub sends none for some types.
    let subjectURL: URL?
    /// "owner/name"
    let repo: String

    var itemKind: ItemKind? {
        switch subjectType {
        case "PullRequest": .pullRequest
        case "Issue": .issue
        default: nil
        }
    }

    /// Issue or pull request number, when the subject is one.
    var number: Int? {
        guard itemKind != nil else { return nil }
        return subjectURL.flatMap { Int($0.lastPathComponent) }
    }

    var reference: String {
        number.map { "\(repo) #\($0)" } ?? repo
    }

    /// Where the subject lives on github.com. Built from validated parts rather than taken from the
    /// response, so a notification can only ever open an https GitHub page.
    var webURL: URL? {
        guard isRepositoryName(repo) else { return nil }
        let last = subjectURL?.lastPathComponent ?? ""
        let suffix: String = switch subjectType {
        case "PullRequest": number.map { "/pull/\($0)" } ?? "/pulls"
        case "Issue": number.map { "/issues/\($0)" } ?? "/issues"
        case "Commit": !last.isEmpty && last.allSatisfy(\.isHexDigit) ? "/commit/\(last)" : ""
        case "Release": "/releases"
        case "Discussion": "/discussions"
        case "CheckSuite", "WorkflowRun": "/actions"
        case "RepositoryVulnerabilityAlert", "RepositoryDependabotAlertsThread": "/security"
        case "RepositoryInvitation": "/invitations"
        default: ""
        }
        return URL(string: "https://github.com/\(repo)\(suffix)")
    }

    var typeName: String {
        switch subjectType {
        case "PullRequest": "Pull request"
        case "CheckSuite", "WorkflowRun": "Workflow run"
        case "RepositoryVulnerabilityAlert", "RepositoryDependabotAlertsThread": "Security alert"
        case "RepositoryInvitation": "Invitation"
        default: subjectType
        }
    }

    var reasonName: String {
        switch reason {
        case "approval_requested": "Approval requested"
        case "assign": "Assigned"
        case "author": "Author"
        case "ci_activity": "CI activity"
        case "comment": "Commented"
        case "invitation": "Invitation"
        case "manual": "Subscribed"
        case "mention": "Mentioned"
        case "review_requested": "Review requested"
        case "security_alert": "Security alert"
        case "state_change": "State changed"
        case "subscribed": "Watching"
        case "team_mention": "Team mentioned"
        default: reason.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Reasons worth a macOS alert.
    var isAlertable: Bool {
        reason == "mention" || reason == "team_mention" || reason == "review_requested"
    }

    func matches(_ search: String) -> Bool {
        search.isEmpty || title.localizedCaseInsensitiveContains(search)
            || reference.localizedCaseInsensitiveContains(search)
            || reasonName.localizedCaseInsensitiveContains(search)
            || typeName.localizedCaseInsensitiveContains(search)
    }
}

/// Whether `name` is a plain "owner/name", safe to put into a path.
nonisolated func isRepositoryName(_ name: String) -> Bool {
    let parts = name.split(separator: "/", omittingEmptySubsequences: false)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
    let isSafe = { (part: Substring) in
        !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy(allowed.contains)
    }
    return parts.count == 2 && parts.allSatisfy(isSafe)
}

/// What a macOS alert is about. It travels inside the alert, so a click works even after a relaunch.
nonisolated enum AlertTarget: Codable, Sendable {
    /// A pull request announced as new, with the list it was found in.
    case pullRequest(repo: String, number: Int, filter: PRFilter)
    /// A mention or review request from the inbox.
    case thread(InboxNotification)

    private static let key = "target"

    var userInfo: [AnyHashable: Any] {
        (try? JSONEncoder().encode(self)).map { [Self.key: $0] } ?? [:]
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let data = userInfo[Self.key] as? Data,
              let target = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = target
    }

    var webURL: URL? {
        switch self {
        case .pullRequest(let repo, let number, _):
            isRepositoryName(repo) ? URL(string: "https://github.com/\(repo)/pull/\(number)") : nil
        case .thread(let notification): notification.webURL
        }
    }
}

nonisolated enum ReasonFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Reasons"
    case mentions = "Mentions"
    case reviewRequested = "Review Requested"
    case assigned = "Assigned"
    case ciActivity = "CI Activity"
    case comments = "Comments"
    case authored = "Created by Me"
    case subscribed = "Subscribed"
    case other = "Other"

    var id: String { rawValue }

    private var reasons: Set<String> {
        switch self {
        case .all, .other: []
        case .mentions: ["mention", "team_mention"]
        case .reviewRequested: ["review_requested"]
        case .assigned: ["assign"]
        case .ciActivity: ["ci_activity"]
        case .comments: ["comment"]
        case .authored: ["author"]
        case .subscribed: ["subscribed", "manual"]
        }
    }

    func matches(_ reason: String) -> Bool {
        switch self {
        case .all: true
        case .other: !Self.allCases.contains { $0.reasons.contains(reason) }
        default: reasons.contains(reason)
        }
    }
}
