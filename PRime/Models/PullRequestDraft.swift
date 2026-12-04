import Foundation

nonisolated struct Branch: Identifiable, Hashable, Sendable {
    let name: String
    var updated: Date?
    var id: String { name }
}

/// What a head branch would bring into a base branch.
nonisolated struct BranchComparison: Sendable, Equatable {
    let ahead: Int
    let behind: Int
    let files: Int
    /// First lines of the newest commits, oldest first.
    let commits: [String]
    /// Full message of the only commit, when there is exactly one.
    var soleMessage: String?

    /// A title and description to start from, as GitHub's own form does.
    func suggestion(for head: String) -> (title: String, body: String) {
        if ahead == 1, let soleMessage {
            let lines = soleMessage.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let body = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return (String(lines[0]), body)
        }
        let words = (head.split(separator: "/").last.map(String.init) ?? head)
            .replacing("-", with: " ")
            .replacing("_", with: " ")
        return (words.prefix(1).uppercased() + words.dropFirst(), commits.map { "- \($0)" }.joined(separator: "\n"))
    }
}

nonisolated struct NewPullRequest: Encodable, Sendable {
    let title: String
    let head: String
    let base: String
    let body: String
    let draft: Bool
}
