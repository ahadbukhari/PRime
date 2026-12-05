#if DEBUG
import Foundation

/// A small made-up source tree, the same for every sample repository.
extension DemoData {
    private static func files(of repo: Repo) -> [String: String] {
        [
            "README.md": """
            # \(repo.name)

            \(repo.description)

            ## Getting started
            - Clone the repository
            - Open it in Xcode

            ```bash
            swift build
            ```
            """,
            ".gitignore": ".DS_Store\nbuild/\n",
            "LICENSE": "MIT License\n\nSample text for demo mode.\n",
            "Package.swift": """
            // swift-tools-version: 6.2
            import PackageDescription

            let package = Package(
                name: "\(repo.name)",
                platforms: [.macOS(.v26)],
                targets: [.executableTarget(name: "App", path: "Sources")]
            )
            """,
            "Sources/App.swift": """
            import SwiftUI

            /* The entry point.
               A comment that runs over two lines. */
            @main
            struct SampleApp: App {
                var body: some Scene {
                    WindowGroup { HomeView(title: "Hello") }
                }
            }
            """,
            "Sources/Views/HomeView.swift": """
            import SwiftUI

            struct HomeView: View {
                let title: String

                var body: some View {
                    Text(title).padding(24) // 24 points
                }
            }
            """,
            "Sources/Views/Generated.swift": (1...900).map { "let value\($0) = \"row \($0)\"" }.joined(separator: "\n"),
            "docs/guide.md": "# Guide\n\nHow to use the app.\n",
            "docs/README.md": "## Documentation\n\nStart with the **guide**.\n",
            "assets/design.sketch": ""
        ]
    }

    private static func commit(_ index: Int) -> CommitSummary {
        let messages = ["Add offline caching for repository list", "Fix crash when token expires during refresh",
                        "Redesign settings screen", "Update dependencies", "Initial commit"]
        let message = messages[index % messages.count]
        return CommitSummary(oid: "9f2c1ab4de\(index)7b3", headline: message, author: index % 2 == 0 ? "octocat" : "hubot",
                             date: .now.addingTimeInterval(Double(-3600 * (index * 7 + 1))))
    }

    static func folder(_ location: CodeLocation) throws -> CodeListing {
        let all = files(of: location.repo)
        let prefix = location.path.isEmpty ? "" : location.path + "/"
        var entries: [String: CodeEntry] = [:]
        for path in all.keys where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count).split(separator: "/")
            let name = String(rest[0])
            entries[name] = CodeEntry(name: name, path: prefix + name, kind: rest.count > 1 ? .folder : .file)
        }
        if location.path.isEmpty {
            entries["vendor"] = CodeEntry(name: "vendor", path: "vendor", kind: .submodule)
        }
        guard !entries.isEmpty else { throw GitHubError.api("This folder doesn't exist on \(location.ref).") }
        var listing = CodeListing()
        listing.entries = CodeEntry.sorted(Array(entries.values))
        listing.head = "9f2c1ab4de07b3"
        listing.latest = commit(0)
        listing.commitCount = 42
        for (index, entry) in listing.entries.enumerated() { listing.commits[entry.path] = commit(index) }
        listing.readme = listing.readmeEntry.flatMap { all[$0.path] }
        return listing
    }

    static func file(_ location: CodeLocation) throws -> CodeFile {
        guard let text = files(of: location.repo)[location.path] else {
            throw GitHubError.api("This file doesn't exist on \(location.ref).")
        }
        if location.path.hasSuffix(".sketch") { return CodeFile(size: 48_213, isBinary: true) }
        return CodeFile(size: text.utf8.count, text: text)
    }
}

/// Stands in for a search of all of GitHub: a few repositories and items that aren't loaded.
extension DemoData {
    static func search(_ query: String) throws -> GitHubSearchResults {
        // Typing "ratelimit" or "searcherror" shows how the panel handles those answers.
        if query == "ratelimit" { throw SearchLimited(until: .now.addingTimeInterval(8)) }
        if query == "searcherror" { throw GitHubError.api("GitHub returned error 502.") }
        let words = QuickMatch.words(query)
        let repo = Repo(id: "remote-swift", fullName: "apple/swift-sample", description: "A public sample found by searching",
                        url: URL(string: "https://github.com/apple/swift-sample")!, isPrivate: false, isFork: false,
                        isArchived: false, stars: 900, forks: 80, openPRs: 3, openIssues: 5, language: "Swift",
                        languageColor: "#F05138", defaultBranch: "main", pushedAt: .now)
        var issue = WorkItem(id: "remote-issue", kind: .issue, title: "Sample crash when opening a window")
        issue.number = 4021
        issue.repo = repo.fullName
        var pull = WorkItem(id: "remote-pr", kind: .pullRequest, title: "Swift: cache diff colours")
        pull.number = 4022
        pull.repo = repo.fullName
        pull.state = .merged
        issue.updatedAt = .now.addingTimeInterval(-86_400 * 3)
        pull.updatedAt = .now.addingTimeInterval(-86_400 * 12)
        return GitHubSearchResults(repos: QuickMatch.score(repo, words: words) == nil ? [] : [repo],
                                   items: [pull, issue].filter { QuickMatch.score($0, words: words) != nil })
    }
}
#endif
