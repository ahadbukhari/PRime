import Foundation
@testable import PRime

func makeRepo(_ fullName: String = "octocat/pulse", description: String = "", defaultBranch: String? = "main") -> Repo {
    Repo(id: fullName, fullName: fullName, description: description,
         url: URL(string: "https://github.com/\(fullName)")!, isPrivate: false, isFork: false, isArchived: false,
         stars: 0, forks: 0, openPRs: 0, openIssues: 0, language: nil, languageColor: nil,
         defaultBranch: defaultBranch, pushedAt: nil)
}

func makeItem(_ title: String = "A pull request", number: Int = 1, repo: String = "octocat/pulse",
              author: String = "octocat", kind: ItemKind = .pullRequest) -> WorkItem {
    var item = WorkItem(id: "\(repo)#\(number)", kind: kind, title: title)
    item.number = number
    item.repo = repo
    item.author = author
    return item
}

func makeFile(_ filename: String, additions: Int = 1, deletions: Int = 0, patch: String? = "@@ -0,0 +1 @@\n+x")
    -> ChangedFile {
    ChangedFile(filename: filename, status: "modified", additions: additions, deletions: deletions, patch: patch)
}
