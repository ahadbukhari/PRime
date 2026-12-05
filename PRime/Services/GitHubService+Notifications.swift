import Foundation

nonisolated private struct NotificationDTO: Decodable {
    nonisolated struct Subject: Decodable {
        let title: String
        let url: String?
        let type: String
    }
    nonisolated struct Repository: Decodable { let full_name: String }

    let id: String
    let unread: Bool
    let reason: String
    let updated_at: Date
    let subject: Subject
    let repository: Repository

    var model: InboxNotification {
        InboxNotification(id: id, unread: unread, reason: reason, updatedAt: updated_at, title: subject.title,
                          subjectType: subject.type, subjectURL: subject.url.flatMap { URL(string: $0) },
                          repo: repository.full_name)
    }
}

/// The parts shared by REST issues and pull requests.
nonisolated private struct SubjectDTO: Decodable {
    nonisolated struct User: Decodable {
        let login: String
        let avatar_url: URL?
    }

    let node_id: String
    let number: Int
    let title: String
    let body: String?
    let html_url: URL?
    let state: String
    let merged: Bool?
    let draft: Bool?
    let user: User?
    let updated_at: Date?
}

extension GitHubService {
    static let notificationPageSize = 50

    /// Newest first. `all` includes threads that have already been read.
    /// `hasMore` is true when `maxPages` was reached with further pages likely.
    func notifications(all: Bool, maxPages: Int) async throws -> (items: [InboxNotification], hasMore: Bool) {
        var result: [InboxNotification] = []
        for page in 1...max(1, maxPages) {
            let data = try await notificationRequest(
                "/notifications?all=\(all)&per_page=\(Self.notificationPageSize)&page=\(page)")
            let batch = try decoder.decode([NotificationDTO].self, from: data)
            result += batch.map(\.model)
            if batch.count < Self.notificationPageSize { return (result, false) }
        }
        return (result, true)
    }

    func markNotificationRead(_ id: String) async throws {
        try await notificationRequest(try threadPath(id), method: "PATCH")
    }

    func markNotificationDone(_ id: String) async throws {
        try await notificationRequest(try threadPath(id), method: "DELETE")
    }

    /// Anything updated after `date` stays unread, so threads the user has not seen yet are not cleared.
    func markAllNotificationsRead(upTo date: Date) async throws {
        nonisolated struct Payload: Encodable {
            let last_read_at: String
            let read: Bool
        }
        try await notificationRequest("/notifications", method: "PUT",
                                      body: Payload(last_read_at: date.ISO8601Format(), read: true))
    }

    /// Loads the issue or pull request behind a notification, enough to hand over to the detail pane.
    func subject(of notification: InboxNotification) async throws -> WorkItem {
        guard let kind = notification.itemKind, let number = notification.number,
              notification.webURL != nil else {
            throw GitHubError.api("This notification can only be opened on GitHub.")
        }
        return try await item(kind, number: number, in: notification.repo, updatedAt: notification.updatedAt)
    }

    /// One issue or pull request by number. `updatedAt` stands in if GitHub sends no date.
    func item(_ kind: ItemKind, number: Int, in repo: String, updatedAt: Date = .now) async throws -> WorkItem {
        guard isRepositoryName(repo) else { throw GitHubError.api("Unknown repository.") }
        let collection = kind == .pullRequest ? "pulls" : "issues"
        let data = try await rest("/repos/\(repo)/\(collection)/\(number)")
        let subject = try decoder.decode(SubjectDTO.self, from: data)
        var item = WorkItem(id: subject.node_id, kind: kind, title: subject.title)
        item.number = subject.number
        item.body = subject.body ?? ""
        item.url = subject.html_url
        item.repo = repo
        item.author = subject.user?.login ?? "ghost"
        item.authorAvatar = subject.user?.avatar_url
        item.state = subject.merged == true ? .merged : subject.state == "closed" ? .closed : .open
        item.isDraftPR = subject.draft ?? false
        item.updatedAt = subject.updated_at ?? updatedAt
        return item
    }

    private func threadPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw GitHubError.api("Unknown notification.") }
        return "/notifications/threads/\(id)"
    }

    /// Like `rest`, but explains a refusal: the notifications API has its own token requirements.
    @discardableResult
    private func notificationRequest(_ path: String, method: String = "GET",
                                     body: (any Encodable & Sendable)? = nil) async throws -> Data {
        var request = try makeRequest(path)
        request.httpMethod = method
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 403 || (http.statusCode == 404 && method == "GET"),
           http.value(forHTTPHeaderField: "x-ratelimit-remaining") != "0" {
            nonisolated struct Message: Decodable { let message: String }
            let reason = (try? decoder.decode(Message.self, from: data))?.message ?? "Error \(http.statusCode)"
            // A rate-limit reply is not a permissions problem; let GitHub's own message through.
            if !reason.localizedCaseInsensitiveContains("rate limit") {
                throw GitHubError.api("GitHub refused access to notifications (\(reason)). "
                    + "Use a classic token with the repo or notifications scope; fine-grained tokens can't read notifications.")
            }
        }
        try validate(response, data)
        return data
    }
}
