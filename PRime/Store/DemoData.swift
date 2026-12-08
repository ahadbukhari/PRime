#if DEBUG
import Foundation

/// Sample content for previewing the UI without a token: launch with `--demo`.
enum DemoData {
    static let viewer = Viewer(login: "octocat", name: "Mona Octocat", avatarURL: nil)

    private static func ago(_ hours: Double) -> Date { .now.addingTimeInterval(-hours * 3600) }

    private static func pr(_ n: Int, _ title: String, _ repo: String, ci: CIStatus,
                           review: ReviewStatus, hours: Double, draft: Bool = false) -> WorkItem {
        var item = WorkItem(id: "pr\(n)", kind: .pullRequest, title: title)
        item.number = n
        item.repo = repo
        item.author = "hubot"
        item.ciStatus = ci
        item.reviewStatus = review
        item.isDraftPR = draft
        item.additions = n * 3
        item.deletions = n
        item.commentCount = n % 5
        item.updatedAt = ago(hours)
        item.headBranch = "feature/branch-\(n)"
        item.baseBranch = "main"
        item.mergeable = "MERGEABLE"
        item.commitCount = 1
        item.body = "## Summary\nThis change improves **performance** and fixes `a bug`.\n\n- [x] Tests added\n- Docs updated\n\n```swift\nlet answer = 42\n```"
        return item
    }

    private static func issue(_ n: Int, _ title: String, _ repo: String, label: String, color: String) -> WorkItem {
        var item = WorkItem(id: "is\(n)", kind: .issue, title: title)
        item.number = n
        item.repo = repo
        item.author = "octocat"
        item.labels = [IssueLabel(name: label, color: color)]
        item.updatedAt = ago(Double(n))
        return item
    }

    private static let samplePRs = [
        pr(142, "Add offline caching for repository list", "octocat/pulse", ci: .success, review: .reviewRequired, hours: 1),
        pr(87, "Fix crash when token expires during refresh", "octocat/pulse", ci: .failure, review: .changesRequested, hours: 5),
        pr(311, "Redesign settings screen", "acme/website", ci: .pending, review: .approved, hours: 26),
        pr(12, "Experiment: new diff renderer", "acme/tools", ci: .none, review: .none, hours: 80, draft: true)
    ]

    static let pullRequests: [PRFilter: [WorkItem]] = [
        .reviewRequested: Array(samplePRs.prefix(2)),
        .created: Array(samplePRs.suffix(2)),
        .assigned: [samplePRs[1]],
        .myRepos: Array(samplePRs.prefix(2)),
        .involved: samplePRs
    ]

    private static let pastPRs: [WorkItem] = [
        past(pr(128, "Cache avatars between launches", "octocat/pulse", ci: .success, review: .approved, hours: 50), .merged),
        past(pr(302, "Update dependencies", "acme/website", ci: .success, review: .approved, hours: 140), .merged),
        past(pr(74, "Try a web view for diffs", "octocat/pulse", ci: .failure, review: .none, hours: 300), .closed)
    ]

    private static func past(_ item: WorkItem, _ state: ItemState) -> WorkItem {
        var item = item
        item.state = state
        return item
    }

    static func history(_ key: HistoryKey) -> [WorkItem] {
        let open: [WorkItem]
        let past: [WorkItem]
        switch key.scope {
        case .filter(let filter):
            open = pullRequests[filter] ?? []
            past = pastPRs
        case .repo(let name):
            open = samplePRs.filter { $0.repo == name }
            past = pastPRs.filter { $0.repo == name }
        case .repoIssues(let name):
            open = issues.filter { $0.repo == name }
            past = name == "octocat/pulse"
                ? [Self.past(issue(23, "Keep the repository list in sync", name, label: "bug", color: "d73a4a"), .closed)]
                : []
        }
        let items = switch key.state {
        case .open: open
        case .merged: past.filter { $0.state == .merged }
        case .closed: past.filter { $0.state == .closed }
        case .all: (open + past).sorted { $0.updatedAt > $1.updatedAt }
        }
        let author = key.filters.author == "@me" ? viewer.login : key.filters.author
        return items.filter { item in
            (author.isEmpty || item.author.caseInsensitiveCompare(author) == .orderedSame)
                && key.filters.assignee.isEmpty
                && (key.filters.label.isEmpty || item.labels.contains { $0.name.caseInsensitiveCompare(key.filters.label) == .orderedSame })
        }
    }

    static let issues = [
        issue(54, "Menu bar icon is blurry on external display", "octocat/pulse", label: "bug", color: "d73a4a"),
        issue(61, "Support multiple accounts", "octocat/pulse", label: "enhancement", color: "a2eeef"),
        issue(9, "Write onboarding documentation", "acme/website", label: "documentation", color: "0075ca")
    ]

    /// Two sample lists have one more entry than arrived at first, to show "Load more".
    static let openPaging: [OpenList: OpenPaging] = [
        .issues: OpenPaging(total: issues.count + 1, hasMore: true),
        .pulls(.reviewRequested): OpenPaging(total: 3, hasMore: true)
    ]

    static func more(_ list: OpenList) -> [WorkItem] {
        switch list {
        case .issues: [issue(3, "Remember the window size", "octocat/pulse", label: "enhancement", color: "a2eeef")]
        case .pulls: [samplePRs[2]]
        }
    }

    private static func repo(_ name: String, _ text: String, _ language: String, _ color: String,
                             prs: Int, issues: Int, stars: Int, isPrivate: Bool, hours: Double) -> Repo {
        Repo(id: name, fullName: name, description: text, url: URL(string: "https://github.com/\(name)")!,
             isPrivate: isPrivate, isFork: false, isArchived: false, stars: stars, forks: stars / 6,
             openPRs: prs, openIssues: issues, language: language, languageColor: color,
             defaultBranch: "main", pushedAt: ago(hours))
    }

    static let repos = [
        repo("octocat/pulse", "Native macOS client for GitHub", "Swift", "#F05138", prs: 2, issues: 2, stars: 128, isPrivate: false, hours: 1),
        repo("acme/website", "Marketing site and documentation", "TypeScript", "#3178c6", prs: 1, issues: 1, stars: 14, isPrivate: true, hours: 30),
        repo("acme/tools", "Internal developer tooling", "Python", "#3572A5", prs: 1, issues: 0, stars: 3, isPrivate: true, hours: 90),
        repo("octocat/dotfiles", "My machine setup", "Shell", "#89e051", prs: 0, issues: 0, stars: 7, isPrivate: false, hours: 400)
    ]

    static let projects = [
        Project(id: "p1", number: 1, title: "Pulse Roadmap", summary: "What ships next", owner: "octocat",
                url: URL(string: "https://github.com/users/octocat/projects/1")!, isClosed: false,
                itemCount: 5, updatedAt: ago(2)),
        Project(id: "p2", number: 4, title: "Website Relaunch", summary: "Q1 redesign", owner: "acme",
                url: URL(string: "https://github.com/orgs/acme/projects/4")!, isClosed: false,
                itemCount: 5, updatedAt: ago(48))
    ]

    private static func run(_ id: Int, _ title: String, _ repo: String, _ workflow: String,
                            status: String, conclusion: String?, hours: Double) -> WorkflowRun {
        WorkflowRun(id: id, name: workflow, display_title: title, run_number: id, run_attempt: 1, event: "push",
                    status: status, conclusion: conclusion, head_branch: "main", head_sha: "9f2c1ab4de",
                    html_url: URL(string: "https://github.com/\(repo)/actions")!,
                    actor: .init(login: "octocat", avatar_url: nil), repository: .init(full_name: repo),
                    created_at: ago(hours), run_started_at: ago(hours), updated_at: ago(hours - 0.05))
    }

    static let runs = [
        run(231, "Add offline caching for repository list", "octocat/pulse", "CI", status: "in_progress", conclusion: nil, hours: 0.2),
        run(230, "Fix crash when token expires", "octocat/pulse", "CI", status: "completed", conclusion: "failure", hours: 5),
        run(88, "Redesign settings screen", "acme/website", "Deploy", status: "completed", conclusion: "success", hours: 26),
        run(41, "Nightly checks", "acme/tools", "Nightly", status: "completed", conclusion: "cancelled", hours: 50)
    ]

    private static func notification(_ id: Int, _ type: String, _ title: String, _ repo: String,
                                     reason: String, path: String?, hours: Double, unread: Bool = true) -> InboxNotification {
        InboxNotification(id: "\(id)", unread: unread, reason: reason, updatedAt: ago(hours), title: title,
                          subjectType: type,
                          subjectURL: path.map { URL(string: "https://api.github.com/repos/\(repo)/\($0)")! },
                          repo: repo)
    }

    static func releases(in repo: Repo) -> [RepoRelease] {
        func release(_ id: Int, _ tag: String, _ notes: String, draft: Bool, hours: Double,
                     assets: [RepoRelease.Asset]) -> RepoRelease {
            RepoRelease(id: id, tag_name: tag, name: nil, body: notes, draft: draft, prerelease: false,
                    created_at: ago(hours), published_at: draft ? nil : ago(hours), html_url: repo.url,
                    author: .init(login: "octocat", avatar_url: nil), assets: assets)
        }
        return [
            release(2, "v1.3.0", "## What's Changed\n- Offline caching", draft: true, hours: 3, assets: []),
            release(1, "v1.2.0", "## What's Changed\n- Faster refresh\n- Fixed token expiry", draft: false, hours: 90,
                    assets: [.init(id: 1, name: "\(repo.name)-1.2.0.dmg", size: 4_200_000, download_count: 37,
                                   browser_download_url: repo.url)]),
        ]
    }

    static let notifications = [
        notification(1001, "PullRequest", samplePRs[0].title, "octocat/pulse", reason: "review_requested", path: "pulls/142", hours: 0.5),
        notification(1002, "Issue", issues[0].title, "octocat/pulse", reason: "mention", path: "issues/54", hours: 2),
        notification(1003, "CheckSuite", "CI workflow run failed for main branch", "octocat/pulse", reason: "ci_activity", path: nil, hours: 5),
        notification(1004, "PullRequest", samplePRs[2].title, "acme/website", reason: "team_mention", path: "pulls/311", hours: 26),
        notification(1005, "Issue", issues[2].title, "acme/website", reason: "assign", path: "issues/9", hours: 30, unread: false),
        notification(1006, "Release", "v2.0.0", "acme/tools", reason: "subscribed", path: "releases/1", hours: 49),
        notification(1007, "PullRequest", samplePRs[1].title, "octocat/pulse", reason: "comment", path: "pulls/87", hours: 70, unread: false),
        notification(1008, "Discussion", "Which diff renderer should we use?", "acme/tools", reason: "mention", path: nil, hours: 96, unread: false)
    ]

    /// The sample pull request or issue a sample notification points at.
    static func subject(of notification: InboxNotification) -> WorkItem? {
        (samplePRs + issues).first { $0.repo == notification.repo && $0.number == notification.number }
    }

    static let workflows = [
        Workflow(id: 1, name: "CI", path: ".github/workflows/ci.yml", state: "active"),
        Workflow(id: 2, name: "Deploy", path: ".github/workflows/deploy.yml", state: "active"),
        Workflow(id: 3, name: "Nightly", path: ".github/workflows/nightly.yml", state: "active"),
    ]

    /// Only Deploy and Nightly can be started by hand.
    static func dispatchInputs(for workflow: Workflow) -> [DispatchInput]? {
        switch workflow.id {
        case 2: [DispatchInput(name: "environment", description: "Where to deploy", isRequired: true, type: "choice",
                               options: ["staging", "production"], defaultValue: "staging"),
                 DispatchInput(name: "dry_run", description: "Build without publishing", type: "boolean", defaultValue: "true")]
        case 3: []
        default: nil
        }
    }

    static func artifacts(for run: WorkflowRun) -> [WorkflowArtifact] {
        guard !run.state.isActive else { return [] }
        return [
            WorkflowArtifact(id: 1, name: "build-products", size_in_bytes: 18_400_000, expired: false,
                             expires_at: .now.addingTimeInterval(60 * 86_400)),
            WorkflowArtifact(id: 2, name: "test-results", size_in_bytes: 240_000, expired: true, expires_at: nil),
        ]
    }

    static func jobs(for run: WorkflowRun) -> [WorkflowJob] {
        let outcome = run.conclusion
        return [
            WorkflowJob(id: 1, name: "build", status: "completed", conclusion: "success", started_at: ago(5), completed_at: ago(4.97),
                        steps: [.init(number: 1, name: "Set up job", status: "completed", conclusion: "success"),
                                .init(number: 2, name: "Build", status: "completed", conclusion: "success")]),
            WorkflowJob(id: 2, name: "test", status: run.status ?? "completed", conclusion: outcome, started_at: ago(4.97),
                        completed_at: outcome == nil ? nil : ago(4.9),
                        steps: [.init(number: 1, name: "Set up job", status: "completed", conclusion: "success"),
                                .init(number: 2, name: "Run tests", status: run.status ?? "completed", conclusion: outcome)])
        ]
    }

    /// One of each kind the Files tab has to cope with.
    private static let sampleFiles: [ChangedFile] = {
        func file(_ name: String, _ patch: String?, status: String = "modified", from old: String? = nil) -> ChangedFile {
            let lines = patch?.split(separator: "\n") ?? []
            return ChangedFile(filename: name, status: status, additions: lines.count { $0.hasPrefix("+") },
                               deletions: lines.count { $0.hasPrefix("-") }, patch: patch, previous_filename: old)
        }
        let cache = """
        @@ -1,4 +1,6 @@
         import Foundation
        -let limit = 10
        +let limit = 100
        +// Evict the oldest entry first
        +let policy = "lru"
         
         struct Cache {}
        """
        let client = #"""
        @@ -10,9 +10,12 @@ actor APIClient {
             private let session: URLSession
         
        -    func fetch(_ path: String) async throws -> Data {
        -        let url = URL(string: base + path)!
        -        return try await session.data(from: url).0
        +    /* Cached answers are reused for a minute,
        +       so a busy list doesn't ask twice. */
        +    func fetch(_ path: String, maxAge: TimeInterval = 60) async throws -> Data {
        +        if let hit = cache[path], hit.age < maxAge { return hit.data }
        +        guard let url = URL(string: "\(base)\(path)") else { throw APIError.badPath }
        +        let (data, _) = try await session.data(from: url) // A deliberately long comment, to show how a line that doesn't fit wraps in either layout.
        +        return data
             }
         }
        @@ -40,3 +43,3 @@ enum APIError: Error {
             case badPath
        -    case offline
        +    case offline(since: Date)
         }
        """#
        let panel = """
        @@ -0,0 +1,9 @@
        +import { useState } from "react";
        +
        +// Settings, one section at a time.
        +export function Panel({ title }: { title: string }) {
        +  const [open, setOpen] = useState(false);
        +  const label = `${title} (${open ? "open" : "closed"})`;
        +  return <button onClick={() => setOpen(!open)}>{label}</button>;
        +}
        +export const LIMIT = 42;
        """
        let theme = """
        @@ -1,5 +1,5 @@
         /* Colours */
         .card {
        -  padding: 8px;
        +  padding: 12px;
           color: "inherit";
         }
        """
        let script = """
        @@ -1,4 +1,5 @@
         #!/usr/bin/env python3
        -import os
        +import os, sys
        +RETRIES = 3  # before giving up
         def main(path: str) -> None:
             print(f"Reading {path}")
        \\ No newline at end of file
        """
        let lock = "@@ -1,1500 +1,1500 @@\n" + (1...1500).map {
            "-    \"package-\($0)\": \"1.0.0\",\n+    \"package-\($0)\": \"1.1.0\","
        }.joined(separator: "\n")
        let table = "@@ -0,0 +1,900 @@\n" + (1...900).map { "+    static let value\($0) = \"row \($0)\" // generated for scrolling" }
            .joined(separator: "\n")
        return [
            file("Sources/Cache.swift", cache),
            file("Sources/App/Networking/APIClient.swift", client),
            file("Sources/App/Views/Table.swift", table, status: "added"),
            file("web/src/components/Panel.tsx", panel, status: "added"),
            file("web/src/theme.css", theme),
            file("web/package-lock.json", lock),
            file("scripts/sync.py", script),
            file("assets/logo.png", nil, status: "added"),
            file("docs/guide/setup.md", nil, status: "renamed", from: "docs/setup.md"),
            file("README.md", "@@ -1,2 +1,2 @@\n # Pulse\n-A client.\n+A fast, native client.")
        ]
    }()

    static func detail(for item: WorkItem, depth: DetailDepth = DetailDepth()) -> ItemDetail {
        let author = Person(login: item.author)
        let me = Person(login: viewer.login)
        let reviewer = Person(login: "monalisa")
        func comment(_ id: String, _ who: String, _ body: String, hours: Double, state: String? = nil,
                     role: String? = nil, reactions: [Reaction] = [], threads: [ReviewThread] = []) -> ItemComment {
            ItemComment(id: id, author: who, avatar: nil, body: body, createdAt: ago(hours), reviewState: state,
                        association: role, url: item.url, reactions: reactions, threads: threads)
        }
        let opening = comment(item.id, item.author, item.body, hours: 30, role: "MEMBER",
                              reactions: [Reaction(content: "ROCKET", count: 2), Reaction(content: "THUMBS_UP", count: 3, isMine: true)])
        let thread = ReviewThread(
            id: "t1", path: "Sources/Cache.swift", line: 2, canReply: true, canResolve: true,
            diffHunk: "@@ -1,4 +1,6 @@\n import Foundation\n-let limit = 10\n+let limit = 100",
            comments: [
                comment("t1a", reviewer.login, "Should `limit` be configurable?", hours: 20, role: "OWNER"),
                comment("t1b", item.author, "Good idea, I'll add a setting.", hours: 19,
                        reactions: [Reaction(content: "HEART", count: 1)])
            ])
        let removed = ReviewThread(
            id: "t2", path: "Sources/Cache.swift", line: 2, side: .left, canReply: true, canResolve: true,
            diffHunk: "@@ -1,4 +1,6 @@\n import Foundation\n-let limit = 10",
            comments: [comment("t2a", reviewer.login, "Was 10 too low in practice?", hours: 18)])
        var timeline: [TimelineEntry] = [
            .event(TimelineEvent(id: "e1", kind: .labeled(IssueLabel(name: "enhancement", color: "a2eeef"), added: true),
                                 actor: author, date: ago(29))),
            .comment(comment("c0", me.login, "Thanks for picking this up.\n\n| Case | Before | After |\n| --- | --- | --- |\n| Cold start | 2.1s | 0.8s |\n| Refresh | 900ms | 300ms |", hours: 26))
        ]
        if item.kind == .pullRequest {
            timeline += [
                .commit(CommitEntry(id: "k1", sha: "9f2c1ab", headline: "Cache the repository list", author: author, date: ago(28), status: .success)),
                .commit(CommitEntry(id: "k2", sha: "41de07c", headline: "Evict the oldest entry first", author: author, date: ago(27), status: .success)),
                .event(TimelineEvent(id: "e2", kind: .reviewRequested(reviewer.login), actor: author, date: ago(25))),
                .comment(comment("c1", reviewer.login, "Looks close. One question inline.", hours: 20,
                                 state: "CHANGES_REQUESTED", role: "OWNER", threads: [thread, removed])),
                .event(TimelineEvent(id: "e3", kind: .forcePushed(from: "41de07c", to: "b8a33f0"), actor: author, date: ago(6))),
                .comment(comment("c2", me.login, "", hours: 2, state: "APPROVED"))
            ]
        }
        timeline.append(.event(TimelineEvent(id: "e4", kind: .referenced(reference: "acme/website #311", title: "Redesign settings screen", url: item.url),
                                             actor: reviewer, date: ago(1))))
        var detail = ItemDetail(item: item, timeline: timeline.sorted { $0.date < $1.date }, files: [], opening: opening)
        detail.participants = [author, reviewer, me]
        detail.assignees = [author]
        detail.milestone = "v1.4"
        if item.kind == .pullRequest {
            detail.files = sampleFiles
            detail.viewed = ["Sources/App/Networking/APIClient.swift": .viewed, "web/src/theme.css": .dismissed,
                             "README.md": .viewed]
            detail.reviewers = [Reviewer(person: Person(login: "Design"), state: "REQUESTED", requestID: "team/design"),
                                Reviewer(person: reviewer, state: "CHANGES_REQUESTED"), Reviewer(person: me, state: "APPROVED")]
            detail.management = management(of: item)
            if item.id == "pr142" {
                detail.item.labels = [IssueLabel(name: "enhancement", color: "a2eeef"),
                                      IssueLabel(name: "performance", color: "fbca04")]
            }
            detail.checks = [Check(id: "ch1", name: "build", status: .success, outcome: "Success"),
                             Check(id: "ch2", name: "test", status: item.ciStatus == .failure ? .failure : .success,
                                   outcome: item.ciStatus == .failure ? "Failure" : "Success")]
        }
        if item.id == "pr87" { truncate(&detail, to: depth) }
        return detail
    }

    /// One sample pull request is too long to arrive at once, to show how the rest is asked for.
    private static func truncate(_ detail: inout ItemDetail, to depth: DetailDepth) {
        let later = ["Sources/Later/Queue.swift", "Sources/Later/Retry.swift"].map {
            ChangedFile(filename: $0, status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+// More")
        }
        detail.totalFiles = detail.files.count + later.count
        if depth.filePages > 3 { detail.files += later } else { detail.canLoadMoreFiles = true }
        if depth.timelinePages > 1 {
            detail.timeline.insert(.event(TimelineEvent(id: "old", kind: .convertedToDraft,
                                                        actor: Person(login: "hubot"), date: ago(200))), at: 0)
        } else {
            detail.isTruncated = true
        }
        if depth.threadPages > 1 {
            let comment = ItemComment(id: "t0a", author: "monalisa", avatar: nil, body: "An older question.",
                                      createdAt: ago(150))
            detail.timeline.insert(.thread(ReviewThread(id: "t0", path: "README.md", line: 2, comments: [comment])), at: 0)
            detail.timeline.sort { $0.date < $1.date }
        } else {
            detail.unloadedThreads = 1
        }
        detail.unloadedChecks = 3
    }

    /// The sample viewer can write to every sample repository.
    private static func management(of item: WorkItem) -> PRManagement {
        let isOpen = item.state == .open
        let autoMerge = isOpen && item.id == "pr311" ? AutoMerge(method: .squash, enabledBy: "hubot") : nil
        return PRManagement(canEditTitle: true, canRequestReviews: isOpen, canAssign: true, canLabel: true,
                            canMarkReady: isOpen && item.isDraftPR,
                            canConvertToDraft: isOpen && !item.isDraftPR, canUpdateBranch: isOpen && item.id != "pr311",
                            canEnableAutoMerge: isOpen && !item.isDraftPR && autoMerge == nil,
                            canDisableAutoMerge: autoMerge != nil, autoMerge: autoMerge)
    }

    static func choices(for list: ManagedList, matching search: String) -> [ListChoice] {
        let people = ["hubot", "monalisa", "octocat"].map { ListChoice(id: $0, title: $0) }
        let all: [ListChoice] = switch list {
        case .reviewers: [ListChoice(id: "team/design", title: "Design")] + people.filter { $0.id != "hubot" }
        case .assignees: people
        case .labels: [("bug", "d73a4a"), ("documentation", "0075ca"), ("enhancement", "a2eeef"), ("performance", "fbca04")]
            .map { ListChoice(id: $0.0, title: $0.0, color: $0.1) }
        }
        return all.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }

    static let branches = [Branch(name: "feature/offline-cache", updated: ago(1)), Branch(name: "main", updated: ago(5)),
                           Branch(name: "fix/token-expiry", updated: ago(30))]

    static let comparison = BranchComparison(ahead: 2, behind: 1, files: 3,
                                             commits: ["Cache the repository list", "Evict the oldest entry first"])

    static func info(for project: Project) -> ProjectInfo {
        ProjectInfo(readme: """
        ## Goals
        Ship a **fast, native** client that keeps up with a busy week.

        - [x] Offline caching
        - [ ] Multiple accounts

        | Milestone | Target |
        | --- | --- |
        | Beta | January |
        | 1.0 | March |

        <details>
        <summary>How we triage</summary>
        New cards start in *Todo*. Anything blocking a release moves to the top.
        </details>
        """, isPublic: false, createdAt: ago(900), creator: Person(login: viewer.login),
                    repositories: ["octocat/pulse", "acme/website"])
    }

    static func board(for project: Project) -> ProjectBoard {
        ProjectBoard(
            projectID: project.id, statusFieldID: "status",
            columns: [
                StatusOption(id: "todo", name: "Todo", color: "GREEN"),
                StatusOption(id: "doing", name: "In Progress", color: "YELLOW"),
                StatusOption(id: "done", name: "Done", color: "PURPLE")
            ],
            cards: [
                ProjectCard(id: "c1", statusOptionID: "todo", item: issues[1]),
                ProjectCard(id: "c2", statusOptionID: "todo", item: issues[2]),
                ProjectCard(id: "c3", statusOptionID: "doing", item: samplePRs[0]),
                ProjectCard(id: "c4", statusOptionID: "doing", item: issues[0]),
                ProjectCard(id: "c5", statusOptionID: "done", item: samplePRs[2])
            ])
    }
}
#endif
