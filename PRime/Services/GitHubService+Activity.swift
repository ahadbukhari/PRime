import Foundation

/// The answer to "has anything happened since I last asked?".
nonisolated struct ActivityPoll: Sendable, Equatable {
    /// False when GitHub replied 304 Not Modified, which doesn't count against the rate limit.
    var isModified = true
    /// To send back as `If-Modified-Since` next time.
    var lastModified: String?
    /// When the most recently active notification thread last changed.
    var newest: Date?
    /// Seconds GitHub asks clients to wait before asking again.
    var interval = 60
}

/// Remembers what has been seen, so only new activity triggers a reload.
nonisolated struct ActivityWatch: Sendable {
    private(set) var lastModified: String?
    private(set) var newest = Date.distantPast
    private var hasBaseline = false

    /// True when the poll shows activity newer than anything before. The first answer is only the baseline.
    mutating func observe(_ poll: ActivityPoll) -> Bool {
        lastModified = poll.lastModified ?? lastModified
        guard poll.isModified else { return false }
        let date = poll.newest ?? .distantPast
        let isNew = hasBaseline && date > newest
        newest = max(newest, date)
        hasBaseline = true
        return isNew
    }
}

extension GitHubService {
    /// A conditional request for the newest notification thread, read or not.
    func pollActivity(since lastModified: String?) async throws -> ActivityPoll {
        var request = try makeRequest("/notifications?all=true&per_page=1")
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        var poll = ActivityPoll()
        poll.lastModified = http?.value(forHTTPHeaderField: "Last-Modified")
        poll.interval = http?.value(forHTTPHeaderField: "X-Poll-Interval").flatMap { Int($0) } ?? poll.interval
        if http?.statusCode == 304 {
            poll.isModified = false
            return poll
        }
        try validate(response, data)
        nonisolated struct Thread: Decodable { let updated_at: Date }
        poll.newest = try decoder.decode([Thread].self, from: data).first?.updated_at
        return poll
    }
}
