import Foundation

nonisolated private struct CommentPayload: Encodable, Sendable {
    let path: String
    let body: String
    let line: Int
    let side: String
    let start_line: Int?
    let start_side: String?
    /// Only for a comment sent on its own; inside a review, the review names the commit.
    var commit_id: String?

    init(_ range: LineRange, body: String, commit: String? = nil) {
        path = range.path
        self.body = body
        line = range.line
        side = range.side.rawValue
        start_line = range.startLine
        start_side = range.startLine == nil ? nil : (range.startSide ?? range.side).rawValue
        commit_id = commit
    }
}

nonisolated private struct ReviewPayload: Encodable, Sendable {
    let event: String
    let body: String?
    let commit_id: String?
    let comments: [CommentPayload]?
}

nonisolated private extension Query {
    static let replyToThread = """
    mutation($thread: ID!, $body: String!) {
      addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $thread, body: $body}) { comment { id } }
    }
    """

    static let resolveThread = """
    mutation($thread: ID!) { resolveReviewThread(input: {threadId: $thread}) { thread { id } } }
    """

    static let unresolveThread = """
    mutation($thread: ID!) { unresolveReviewThread(input: {threadId: $thread}) { thread { id } } }
    """
}

extension GitHubService {
    /// Posts one comment on the diff straight away.
    func postLineComment(_ item: WorkItem, range: LineRange, body: String) async throws {
        guard let commit = item.headSHA else { throw GitHubError.api("This pull request's latest commit is unknown.") }
        try await rest("/repos/\(item.repo)/pulls/\(item.number)/comments", method: "POST",
                       body: CommentPayload(range, body: body, commit: commit))
    }

    /// Submits a verdict together with any line comments, as one review.
    /// `commit` is the one the comments were written against; it defaults to the latest.
    func submitReview(_ item: WorkItem, verdict: ReviewVerdict, body: String,
                      comments: [DraftComment] = [], commit: String? = nil) async throws {
        let payload = ReviewPayload(event: verdict.rawValue, body: body.isEmpty ? nil : body,
                                    commit_id: commit ?? item.headSHA,
                                    comments: comments.isEmpty ? nil : comments.map { CommentPayload($0.range, body: $0.body) })
        try await rest("/repos/\(item.repo)/pulls/\(item.number)/reviews", method: "POST", body: payload)
    }

    func reply(to threadID: String, body: String) async throws {
        nonisolated struct Ignored: Decodable {}
        _ = try await graphQL(Query.replyToThread, ["thread": threadID, "body": body], as: Ignored.self)
    }

    func setResolved(_ resolved: Bool, thread threadID: String) async throws {
        nonisolated struct Ignored: Decodable {}
        _ = try await graphQL(resolved ? Query.resolveThread : Query.unresolveThread,
                              ["thread": threadID], as: Ignored.self)
    }
}
