import Foundation

/// GitHub's separate allowances. A request counts against one of them.
nonisolated enum RateResource: String, Sendable {
    case core, graphql, search

    init(path: String) {
        self = path.hasPrefix("/graphql") ? .graphql : path.hasPrefix("/search/") ? .search : .core
    }
}

/// GitHub is refusing requests until `until`.
nonisolated struct RateLimit: Error, LocalizedError, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// The hourly allowance is used up.
        case primary
        /// Too much at once; GitHub calls this a secondary limit.
        case secondary
    }

    let kind: Kind
    let until: Date

    var reason: String {
        switch kind {
        case .primary: "GitHub's rate limit for your token is used up."
        case .secondary: "GitHub is limiting requests because too many arrived at once."
        }
    }

    var errorDescription: String? { "\(reason) Try again \(Self.when(until))." }

    /// "at 14:35". Rounded up to the whole minute, so that the time shown is never too early.
    static func when(_ date: Date, now: Date = .now) -> String {
        let minute = Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
        let time = minute.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(minute, inSameDayAs: now)
            ? "at \(time)" : "on \(minute.formatted(date: .abbreviated, time: .omitted)) at \(time)"
    }
}

/// What one answer from GitHub says about the limits.
nonisolated struct RateHeaders: Sendable, Equatable {
    var limit: Int?
    var remaining: Int?
    var reset: Date?
    var resource: RateResource?
    var retryAfter: TimeInterval?

    init(limit: Int? = nil, remaining: Int? = nil, reset: Date? = nil, resource: RateResource? = nil,
         retryAfter: TimeInterval? = nil) {
        self.limit = limit
        self.remaining = remaining
        self.reset = reset
        self.resource = resource
        self.retryAfter = retryAfter
    }

    init(_ response: HTTPURLResponse, now: Date = .now) {
        func value(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
        limit = value("x-ratelimit-limit").flatMap { Int($0) }
        remaining = value("x-ratelimit-remaining").flatMap { Int($0) }
        reset = value("x-ratelimit-reset").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
        resource = value("x-ratelimit-resource").flatMap(RateResource.init(rawValue:))
        retryAfter = value("retry-after").flatMap { Self.delay($0, now: now) }
    }

    /// `Retry-After` is a number of seconds or, from some proxies, a date.
    static func delay(_ text: String, now: Date) -> TimeInterval? {
        if let seconds = TimeInterval(text) { return max(0, seconds) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }
}

/// Where the limits stand, as far as refreshing and the interface care.
nonisolated struct RateStatus: Sendable, Equatable {
    /// Little of an allowance is left, so background refreshing waits `factor` times as long until `reset`.
    nonisolated struct Low: Sendable, Equatable {
        let factor: Double
        let reset: Date
    }

    /// Set by a secondary limit, which stops every request.
    var paused: Date?
    /// When each used-up allowance fills again.
    var exhausted: [RateResource: Date] = [:]
    var low: [RateResource: Low] = [:]

    /// The block that lasts longest among those still in force.
    func limit(for resources: Set<RateResource> = [.core, .graphql], at now: Date = .now) -> RateLimit? {
        let primary = resources.compactMap { exhausted[$0] }.max().map { RateLimit(kind: .primary, until: $0) }
        let secondary = paused.map { RateLimit(kind: .secondary, until: $0) }
        return [primary, secondary].compactMap { $0 }.filter { $0.until > now }.max { $0.until < $1.until }
    }

    func slowdown(for resources: Set<RateResource>, at now: Date = .now) -> Low? {
        resources.compactMap { low[$0] }.filter { $0.reset > now }.max { ($0.factor, $0.reset) < ($1.factor, $1.reset) }
    }

    /// When a background refresh that last ran at `last`, normally every `interval` seconds, is next due.
    /// A limit met since then puts it off until GitHub allows requests again, and no longer than that.
    func nextRefresh(after last: Date, every interval: TimeInterval, using resources: Set<RateResource>) -> Date {
        // A second's grace, as GitHub's clock and this one need not agree.
        if let limit = limit(for: resources, at: last) { return limit.until.addingTimeInterval(1) }
        let usual = last.addingTimeInterval(interval)
        guard let slow = slowdown(for: resources, at: last) else { return usual }
        let slowed = last.addingTimeInterval(interval * slow.factor)
        // A full allowance ends the need to go slowly.
        return max(usual, min(slowed, slow.reset.addingTimeInterval(1)))
    }
}

/// Follows the limits through the answers GitHub gives.
nonisolated struct RateLimitTracker: Sendable {
    /// GitHub asks for at least a minute when it names no time, and longer each time that isn't enough.
    static let shortestWait: TimeInterval = 60
    static let longestWait: TimeInterval = 15 * 60

    private struct Allowance: Sendable {
        var limit: Int
        var remaining: Int
        var reset: Date
    }

    private var allowances: [RateResource: Allowance] = [:]
    private var exhausted: [RateResource: Date] = [:]
    private var paused: Date?
    /// Secondary limits in a row that came without a time to retry.
    private var strikes = 0

    /// The reason not to send a request now, if there is one. Asking anyway can lengthen a block.
    func block(for resource: RateResource, now: Date = .now) -> RateLimit? {
        status().limit(for: [resource], at: now)
    }

    /// Takes in one answer. `refused` means GitHub turned the request down because of a limit,
    /// and the result then says until when.
    @discardableResult
    mutating func record(_ headers: RateHeaders, for requested: RateResource, refused: Bool,
                         now: Date = .now) -> RateLimit? {
        let resource = headers.resource ?? requested
        note(headers, for: resource, now: now)
        let reset = headers.reset.flatMap { $0 > now ? $0 : nil }
        let isUsedUp = headers.remaining == 0

        // The last allowed request succeeds, and says that the next one won't.
        if isUsedUp, let reset { exhausted[resource] = max(exhausted[resource] ?? reset, reset) }
        guard refused else {
            if (paused ?? .distantPast) <= now { strikes = 0 }
            return nil
        }

        let asked = headers.retryAfter.map { now.addingTimeInterval($0) }
        if isUsedUp {
            let until = [asked, reset].compactMap { $0 }.max() ?? now.addingTimeInterval(Self.shortestWait)
            exhausted[resource] = max(exhausted[resource] ?? until, until)
            return RateLimit(kind: .primary, until: exhausted[resource] ?? until)
        }
        let until: Date
        if let asked {
            until = asked
        } else if let paused, paused > now {
            // Another request sent before the pause began; it is the same episode.
            until = paused
        } else {
            until = now.addingTimeInterval(min(Self.shortestWait * pow(2, Double(strikes)), Self.longestWait))
            strikes += 1
        }
        paused = max(paused ?? until, until)
        return RateLimit(kind: .secondary, until: paused ?? until)
    }

    func status() -> RateStatus {
        // Times that have passed stay in: a wait that began before one still has to end at it.
        var status = RateStatus(paused: paused, exhausted: exhausted)
        for (resource, allowance) in allowances where allowance.limit > 0 {
            let share = Double(allowance.remaining) / Double(allowance.limit)
            if share < 0.05 {
                status.low[resource] = .init(factor: 10, reset: allowance.reset)
            } else if share < 0.2 {
                status.low[resource] = .init(factor: 3, reset: allowance.reset)
            }
        }
        return status
    }

    private mutating func note(_ headers: RateHeaders, for resource: RateResource, now: Date) {
        guard let limit = headers.limit, let remaining = headers.remaining, let reset = headers.reset,
              reset > now else { return }
        var new = Allowance(limit: limit, remaining: remaining, reset: reset)
        // Answers to parallel requests arrive in any order.
        if let old = allowances[resource] {
            if reset < old.reset { return }
            if reset == old.reset { new.remaining = min(remaining, old.remaining) }
        }
        allowances[resource] = new
    }
}
