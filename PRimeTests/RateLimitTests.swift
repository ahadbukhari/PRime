import Foundation
import Testing
@testable import PRime

private let start = Date(timeIntervalSince1970: 2_000_000_000)

private func response(_ headers: [String: String]) -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: "https://api.github.com/user")!, statusCode: 200, httpVersion: nil,
                    headerFields: headers)!
}

struct RateHeaderTests {
    @Test(arguments: [("/graphql", RateResource.graphql), ("/search/issues", .search), ("/repos/a/b", .core),
                      ("/repos/a/search", .core)])
    func knowsWhichAllowanceAPathCountsAgainst(_ path: String, _ resource: RateResource) {
        #expect(RateResource(path: path) == resource)
    }

    @Test func readsTheLimitHeaders() {
        let headers = RateHeaders(response(["x-ratelimit-limit": "5000", "x-ratelimit-remaining": "12",
                                            "x-ratelimit-reset": "2000000600", "x-ratelimit-resource": "graphql",
                                            "retry-after": "30"]), now: start)
        #expect(headers == RateHeaders(limit: 5000, remaining: 12, reset: start + 600, resource: .graphql,
                                       retryAfter: 30))
    }

    @Test func ignoresMissingAndUnknownValues() {
        #expect(RateHeaders(response(["x-ratelimit-resource": "code_search", "retry-after": "soon"]), now: start)
                == RateHeaders())
    }

    @Test func readsRetryAfterAsSecondsOrADate() {
        // 2000000000 is Wed, 18 May 2033 03:33:20 GMT.
        #expect(RateHeaders.delay("90", now: start) == 90)
        #expect(RateHeaders.delay("-5", now: start) == 0)
        #expect(RateHeaders.delay("Wed, 18 May 2033 03:35:20 GMT", now: start) == 120)
        #expect(RateHeaders.delay("Wed, 18 May 2033 03:00:00 GMT", now: start) == 0)
    }
}

struct RateLimitTrackerTests {
    private func usedUp(reset: TimeInterval = 600) -> RateHeaders {
        RateHeaders(limit: 5000, remaining: 0, reset: start + reset)
    }

    @Test func aPrimaryLimitBlocksOnlyItsOwnAllowanceUntilReset() {
        var tracker = RateLimitTracker()
        let limit = tracker.record(usedUp(), for: .core, refused: true, now: start)
        #expect(limit == RateLimit(kind: .primary, until: start + 600))
        #expect(tracker.block(for: .core, now: start + 599) == limit)
        #expect(tracker.block(for: .core, now: start + 600) == nil)
        #expect(tracker.block(for: .graphql, now: start) == nil)
    }

    @Test func theLastAllowedAnswerStopsTheNextRequestWithoutBeingARefusal() {
        var tracker = RateLimitTracker()
        #expect(tracker.record(usedUp(), for: .core, refused: false, now: start) == nil)
        #expect(tracker.block(for: .core, now: start + 1)?.kind == .primary)
    }

    @Test func believesTheResourceGitHubNames() {
        var tracker = RateLimitTracker()
        var headers = usedUp()
        headers.resource = .search
        tracker.record(headers, for: .core, refused: true, now: start)
        #expect(tracker.block(for: .search, now: start) != nil)
        #expect(tracker.block(for: .core, now: start) == nil)
    }

    @Test func waitsForTheLaterOfRetryAfterAndReset() {
        var tracker = RateLimitTracker()
        var headers = usedUp(reset: 60)
        headers.retryAfter = 120
        #expect(tracker.record(headers, for: .core, refused: true, now: start)?.until == start + 120)
    }

    @Test func aSecondaryLimitStopsEverythingForAsLongAsAsked() {
        var tracker = RateLimitTracker()
        let limit = tracker.record(RateHeaders(retryAfter: 45), for: .core, refused: true, now: start)
        #expect(limit == RateLimit(kind: .secondary, until: start + 45))
        for resource in [RateResource.core, .graphql, .search] {
            #expect(tracker.block(for: resource, now: start + 44) == limit)
            #expect(tracker.block(for: resource, now: start + 45) == nil)
        }
    }

    @Test func backsOffLongerEachTimeUpToAQuarterHour() throws {
        var tracker = RateLimitTracker()
        var now = start
        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            let refusal = tracker.record(RateHeaders(), for: .core, refused: true, now: now)
            let limit = try #require(refusal)
            waits.append(limit.until.timeIntervalSince(now))
            now = limit.until
        }
        #expect(waits == [60, 120, 240, 480, 900, 900])
    }

    @Test func refusalsDuringOnePauseAreTheSameEpisode() {
        var tracker = RateLimitTracker()
        tracker.record(RateHeaders(), for: .core, refused: true, now: start)
        let again = tracker.record(RateHeaders(), for: .graphql, refused: true, now: start + 5)
        #expect(again?.until == start + 60)
        let next = tracker.record(RateHeaders(), for: .core, refused: true, now: start + 60)
        #expect(next?.until == start + 180)
    }

    @Test func aGoodAnswerAfterThePauseStartsBackoffAfresh() {
        var tracker = RateLimitTracker()
        tracker.record(RateHeaders(), for: .core, refused: true, now: start)
        // One that was already on its way says nothing.
        tracker.record(RateHeaders(), for: .core, refused: false, now: start + 5)
        #expect(tracker.record(RateHeaders(), for: .core, refused: true, now: start + 60)?.until == start + 180)
        tracker.record(RateHeaders(), for: .core, refused: false, now: start + 200)
        #expect(tracker.record(RateHeaders(), for: .core, refused: true, now: start + 300)?.until == start + 360)
    }

    @Test(arguments: [(1000, nil), (999, 3.0), (250, 3.0), (249, 10.0)] as [(Int, Double?)])
    func slowsDownAsAnAllowanceRunsLow(_ remaining: Int, _ factor: Double?) {
        var tracker = RateLimitTracker()
        tracker.record(RateHeaders(limit: 5000, remaining: remaining, reset: start + 600), for: .core,
                       refused: false, now: start)
        #expect(tracker.status().low[.core]?.factor == factor)
    }

    @Test func answersOutOfOrderDoNotRaiseWhatRemains() {
        var tracker = RateLimitTracker()
        func note(_ remaining: Int, reset: TimeInterval) {
            tracker.record(RateHeaders(limit: 100, remaining: remaining, reset: start + reset), for: .core,
                           refused: false, now: start)
        }
        note(3, reset: 600)
        note(90, reset: 600)
        note(90, reset: 300)
        #expect(tracker.status().low[.core] == .init(factor: 10, reset: start + 600))
        note(90, reset: 4200)
        #expect(tracker.status().low.isEmpty)
    }
}

struct RateStatusTests {
    @Test func reportsTheBlockThatLastsLongest() {
        let status = RateStatus(paused: start + 30, exhausted: [.core: start + 600, .search: start + 900])
        #expect(status.limit(at: start) == RateLimit(kind: .primary, until: start + 600))
        #expect(status.limit(for: [.graphql], at: start) == RateLimit(kind: .secondary, until: start + 30))
        #expect(status.limit(for: [.graphql], at: start + 30) == nil)
    }

    @Test func refreshesAtTheUsualIntervalWithoutLimits() {
        #expect(RateStatus().nextRefresh(after: start, every: 120, using: [.core]) == start + 120)
    }

    @Test func putsARefreshOffUntilJustAfterABlockEnds() {
        let status = RateStatus(exhausted: [.core: start + 600])
        #expect(status.nextRefresh(after: start, every: 120, using: [.core]) == start + 601)
        // Also when the block is shorter than the interval, and when it has passed by now.
        #expect(RateStatus(paused: start + 30).nextRefresh(after: start, every: 120, using: [.core]) == start + 31)
        #expect(status.nextRefresh(after: start, every: 120, using: [.graphql]) == start + 120)
    }

    @Test(arguments: [(10_000.0, 1200.0), (500.0, 501.0), (60.0, 120.0)])
    func slowsRefreshingWhileLowButNotPastTheReset(_ reset: Double, _ due: Double) {
        let status = RateStatus(low: [.core: .init(factor: 10, reset: start + reset)])
        #expect(status.nextRefresh(after: start, every: 120, using: [.core]) == start + due)
    }

    @Test func usesTheStrongestSlowdownAmongTheAllowancesNeeded() {
        let status = RateStatus(low: [.core: .init(factor: 3, reset: start + 10_000),
                                      .graphql: .init(factor: 10, reset: start + 10_000)])
        #expect(status.nextRefresh(after: start, every: 60, using: [.core]) == start + 180)
        #expect(status.nextRefresh(after: start, every: 60, using: [.core, .graphql]) == start + 600)
    }

    @Test func namesATimeThatIsNeverTooEarly() {
        let noon = Calendar.current.date(from: DateComponents(year: 2030, month: 6, day: 15, hour: 12))!
        let rounded = (noon + 60).formatted(date: .omitted, time: .shortened)
        #expect(RateLimit.when(noon + 1, now: noon) == "at \(rounded)")
        #expect(RateLimit.when(noon + 86_400, now: noon).hasPrefix("on "))
    }
}

struct RateLimitedTransportTests {
    private var reset: String { String(Int(Date.now.timeIntervalSince1970) + 3600) }

    private func usedUp(_ resource: String) -> [String: String] {
        ["x-ratelimit-limit": "5000", "x-ratelimit-remaining": "0", "x-ratelimit-reset": reset,
         "x-ratelimit-resource": resource]
    }

    private func limit(_ work: () async throws -> some Sendable) async -> RateLimit? {
        await #expect(throws: RateLimit.self) { _ = try await work() }
    }

    @Test(arguments: [403, 429])
    func throwsAPrimaryLimitAndSendsNothingMoreForThatAllowance(_ status: Int) async throws {
        let stub = GitHubStub([.json(#"{"message":"API rate limit exceeded"}"#, status: status, headers: usedUp("core"))])
        let service = await stub.service()
        let first = await limit { try await service.rest("/user") }
        #expect(first?.kind == .primary)
        let second = await limit { try await service.rest("/repos/a/b") }
        #expect(second == first)
        #expect(stub.requests.count == 1)

        // GraphQL has its own allowance.
        stub.enqueue(.json(viewerJSON))
        _ = try await service.viewer()
        #expect(stub.requests.count == 2)
    }

    @Test func deliversTheLastAllowedAnswerThenHoldsBack() async throws {
        let stub = GitHubStub([.json("[]", headers: usedUp("core"))])
        let service = await stub.service()
        try await service.rest("/user")
        _ = await limit { try await service.rest("/user") }
        #expect(stub.requests.count == 1)
    }

    @Test func honoursRetryAfterAcrossEveryAllowance() async {
        let stub = GitHubStub([.json("{}", status: 429, headers: ["retry-after": "120"])])
        let service = await stub.service()
        let before = Date.now
        let first = await limit { try await service.rest("/user") }
        #expect(first?.kind == .secondary)
        #expect(first.map { $0.until >= before + 120 && $0.until <= Date.now + 120 } == true)
        _ = await limit { try await service.viewer() }
        #expect(stub.requests.count == 1)
    }

    @Test(arguments: ["You have exceeded a secondary rate limit.", "You have triggered an abuse detection mechanism."])
    func recognisesASecondaryLimitByItsMessage(_ message: String) async {
        let stub = GitHubStub([.json(#"{"message":"\#(message)"}"#, status: 403)])
        let service = await stub.service()
        let before = Date.now
        let refusal = await limit { try await service.rest("/user") }
        #expect(refusal?.kind == .secondary)
        #expect(refusal.map { $0.until >= before + RateLimitTracker.shortestWait } == true)
    }

    @Test(arguments: [
        #"{"errors":[{"type":"RATE_LIMITED","message":"Slow down"}]}"#,
        #"{"data":null,"errors":[{"type":"RATE_LIMIT_EXCEEDED","message":"Slow down"}]}"#,
        #"{"data":{"viewer":null},"errors":[{"message":"API rate limit exceeded"}]}"#,
    ])
    func findsAGraphQLLimitInAnAnswerWithStatus200(_ body: String) async {
        let stub = GitHubStub([.json(body, headers: usedUp("graphql"))])
        let service = await stub.service()
        let refusal = await limit { try await service.viewer() }
        #expect(refusal?.kind == .primary)
        _ = await limit { try await service.viewer() }
        #expect(stub.requests.count == 1)
    }

    @Test func aGraphQLLimitWithAllowanceLeftIsSecondary() async {
        let stub = GitHubStub([.json(#"{"errors":[{"type":"RATE_LIMITED","message":"Slow down"}]}"#)])
        let service = await stub.service()
        let refusal = await limit { try await service.viewer() }
        #expect(refusal?.kind == .secondary)
    }

    @Test func keepsTheResultsThatCameWithAGraphQLLimit() async throws {
        let stub = GitHubStub([.json(#"{"data":{"viewer":{"login":"octocat"}},"errors":[{"type":"RATE_LIMITED","message":"x"}]}"#)])
        #expect(try await stub.service().viewer().login == "octocat")
    }

    @Test func textAboutRateLimitsInARESTAnswerIsNotALimit() async throws {
        let stub = GitHubStub([.json(#"{"errors":[{"message":"rate limit"}]}"#)])
        try await stub.service().rest("/repos/a/b")
    }

    @Test func tellsSearchWhenToComeBack() async {
        let stub = GitHubStub([.json("{}", status: 429, headers: ["retry-after": "30"])])
        let service = await stub.service()
        let before = Date.now
        let refusal = await #expect(throws: SearchLimited.self) { try await service.searchEverything("pulse") }
        #expect(refusal.map { $0.until >= before + 30 } == true)
    }

    @Test func doesNotHideALimitMetWhileReadingOrganisationProjects() async {
        let stub = GitHubStub([.json(#"{"data":{"viewer":{"projectsV2":{"nodes":[]}}}}"#),
                               .json("{}", status: 429, headers: ["retry-after": "30"])])
        let service = await stub.service()
        _ = await limit { try await service.projects() }
    }

    @Test func aNewTokenStartsWithoutLimits() async throws {
        let stub = GitHubStub([.json("{}", status: 429, headers: ["retry-after": "600"]), .json("{}")])
        let service = await stub.service()
        _ = await limit { try await service.rest("/user") }
        // The same token again changes nothing.
        await service.setToken("test-token")
        _ = await limit { try await service.rest("/user") }
        await service.setToken("other-token")
        try await service.rest("/user")
        #expect(stub.requests.count == 2)
        #expect(stub.requests.last?.header("Authorization") == "Bearer other-token")
        #expect(await service.rateStatus() == RateStatus())
    }

    @Test func announcesWhereTheLimitsStand() async {
        let stub = GitHubStub([.json("{}", status: 429, headers: ["retry-after": "600"])])
        let service = await stub.service()
        _ = await limit { try await service.rest("/user") }
        var updates = service.rateUpdates.makeAsyncIterator()
        let status = await updates.next()
        #expect(status?.limit()?.kind == .secondary)
    }
}

private let viewerJSON = #"{"data":{"viewer":{"login":"octocat"}}}"#
