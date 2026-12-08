import Foundation
import Testing
@testable import PRime

private func itemJSON(_ id: String, number: Int = 1) -> String {
    #"{"__typename":"PullRequest","id":"\#(id)","number":\#(number),"title":"Item \#(id)"}"#
}

private func searchJSON(_ ids: [String], next: String?) -> String {
    let cursor = next.map { #""\#($0)""# } ?? "null"
    return #"{"data":{"search":{"nodes":[\#(ids.map { itemJSON($0) }.joined(separator: ","))],"totalCount":3,"#
        + #""pageInfo":{"hasNextPage":\#(next != nil),"endCursor":\#(cursor)}}}}"#
}

private let viewerJSON = #"{"data":{"viewer":{"login":"octocat","name":"Mona","avatarUrl":null}}}"#

struct RequestTests {
    @Test func identifiesItselfAndSendsTheToken() async throws {
        let stub = GitHubStub([.json(viewerJSON)])
        let viewer = try await stub.service().viewer()
        #expect(viewer.login == "octocat")
        let request = try #require(stub.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.absoluteString == "https://api.github.com/graphql")
        #expect(request.header("Authorization") == "Bearer test-token")
        #expect(request.header("Accept") == "application/vnd.github+json")
        #expect(request.header("User-Agent") == "PRime")
        #expect(request.query.contains("viewer"))
    }

    @Test func sendsNothingWithoutAToken() async {
        let stub = GitHubStub()
        await #expect(throws: GitHubError.self) { try await stub.service(token: "").viewer() }
        #expect(stub.requests.isEmpty)
    }

    @Test func writesAJSONBody() async throws {
        let stub = GitHubStub([.json("{}", status: 201)])
        try await stub.service().postComment(makeItem(number: 7), body: "Looks good")
        let request = try #require(stub.requests.first)
        #expect(request.method == "POST")
        #expect(request.target == "/repos/octocat/pulse/issues/7/comments")
        #expect(request.json["body"] as? String == "Looks good")
    }

    @Test func mergeNamesTheHeadThatWasShown() async throws {
        let stub = GitHubStub([.json("{}")])
        var item = makeItem(number: 7)
        item.headSHA = "abc123"
        try await stub.service().merge(item, method: .squash, message: MergeMessage(headline: "", body: "Why"))
        let request = try #require(stub.requests.first)
        #expect(request.method == "PUT")
        #expect(request.json as? [String: String]
                == ["merge_method": "squash", "sha": "abc123", "commit_message": "Why"])
    }

    @Test func keepsALabelWithASlashInOnePathSegment() async throws {
        let stub = GitHubStub([.json("[]")])
        try await stub.service().apply(ListChange(added: [], removed: ["area/ui"]), to: .labels, of: makeItem(number: 7))
        #expect(stub.requests.first?.target == "/repos/octocat/pulse/issues/7/labels/area%2Fui")
        #expect(stub.requests.first?.method == "DELETE")
    }

    @Test func doesNotCarryTheTokenToAnotherHostOnRedirect() async throws {
        let stub = GitHubStub([
            GitHubStub.Reply(status: 302, headers: ["Location": "https://storage.example.invalid/log"]),
            .json("one\ntwo\nthree"),
        ])
        let job = try JSONDecoder().decode(WorkflowJob.self, from: Data(#"{"id":5,"name":"build","status":"completed"}"#.utf8))
        let log = try await stub.service().log(for: job, in: "octocat/pulse", lastLines: 2)
        #expect(log == "two\nthree")
        #expect(stub.requests.map(\.url.host) == ["api.github.com", "storage.example.invalid"])
        #expect(stub.requests.last?.header("Authorization") == nil)
    }
}

struct ResponseErrorTests {
    private func failure(of reply: GitHubStub.Reply) async -> GitHubError? {
        let stub = GitHubStub([reply])
        let service = await stub.service()
        do {
            try await service.rest("/user")
            return nil
        } catch {
            return error as? GitHubError
        }
    }

    @Test func reportsABadToken() async {
        let error = await failure(of: .json(#"{"message":"Bad credentials"}"#, status: 401))
        guard case .unauthorized = error else {
            Issue.record("Expected unauthorized, got \(String(describing: error))")
            return
        }
    }

    @Test(arguments: [
        (#"{"message":"Not Found"}"#, "Not Found"),
        (#"{"message":"Validation Failed","errors":[{"message":"A pull request already exists."}]}"#,
         "A pull request already exists."),
        (#"{"message":"Validation Failed","errors":["First.","Second."]}"#, "First. Second."),
        (#"{"message":"Validation Failed","errors":[{"code":"invalid"}]}"#, "Validation Failed"),
        ("<html>", "GitHub returned error 422."),
    ])
    func passesOnWhatGitHubSays(_ body: String, _ message: String) async {
        let error = await failure(of: .json(body, status: 422))
        #expect(error?.errorDescription == message)
    }

    @Test func anOrdinaryRefusalIsNotARateLimit() async {
        let error = await failure(of: .json(#"{"message":"Resource not accessible by personal access token"}"#,
                                            status: 403, headers: ["x-ratelimit-remaining": "4000"]))
        #expect(error?.errorDescription == "Resource not accessible by personal access token")
    }

    @Test func failsWhenTheConnectionDoes() async {
        let stub = GitHubStub()
        await #expect(throws: URLError.self) { try await stub.service().viewer() }
    }
}

struct GraphQLTests {
    @Test func keepsThePartialDataOfAQuery() async throws {
        let stub = GitHubStub([.json(#"{"data":{"viewer":{"login":"octocat"}},"errors":[{"message":"SSO required"}]}"#)])
        #expect(try await stub.service().viewer().login == "octocat")
    }

    @Test func reportsTheErrorOfAQueryWithoutData() async {
        let stub = GitHubStub([.json(#"{"data":null,"errors":[{"message":"Something broke"}]}"#)])
        let error = await #expect(throws: GitHubError.self) { try await stub.service().viewer() }
        #expect(error?.errorDescription == "Something broke")
    }

    @Test func namesAMissingScope() async {
        let stub = GitHubStub([.json(#"{"errors":[{"type":"INSUFFICIENT_SCOPES","message":"Needs read:org"}]}"#)])
        let error = await #expect(throws: GitHubError.self) { try await stub.service().viewer() }
        guard case .missingScope("Needs read:org") = error else {
            Issue.record("Expected missingScope, got \(String(describing: error))")
            return
        }
    }

    @Test func aMutationFailsOnAnyErrorEvenWithData() async {
        let stub = GitHubStub([.json(#"{"data":{},"errors":[{"message":"Not allowed"}]}"#)])
        let error = await #expect(throws: GitHubError.self) {
            try await stub.service().setViewed(true, path: "a.swift", of: makeItem())
        }
        #expect(error?.errorDescription == "Not allowed")
    }

    @Test func aMutationWithoutErrorsSucceeds() async throws {
        let stub = GitHubStub([.json(#"{"data":{}}"#)])
        try await stub.service().setViewed(false, path: "a.swift", of: makeItem())
        #expect(stub.requests.first?.query.contains("unmarkFileAsViewed") == true)
        #expect(stub.requests.first?.variables["path"] == "a.swift")
    }

    @Test func turnsAPullRequestBackIntoADraft() async throws {
        let stub = GitHubStub([.json(#"{"data":{}}"#)])
        try await stub.service().convertToDraft(makeItem())
        #expect(stub.requests.first?.query.contains("convertPullRequestToDraft") == true)
        #expect(stub.requests.first?.variables == ["id": "octocat/pulse#1"])
    }

    @Test func saysSoWhenAnAnswerMakesNoSense() async {
        let stub = GitHubStub([.json(#"{"data":{"viewer":{}}}"#)])
        let error = await #expect(throws: GitHubError.self) { try await stub.service().viewer() }
        #expect(error?.errorDescription == "Unexpected response from GitHub.")
    }
}

struct PagingTests {
    @Test func followsSearchCursorsAndDropsRepeats() async throws {
        let stub = GitHubStub([.json(searchJSON(["a", "b"], next: "c1")), .json(searchJSON(["b", "c"], next: nil))])
        let result = try await stub.service().search("is:pr", pages: 5)
        #expect(result.items.map(\.id) == ["a", "b", "c"])
        #expect(!result.hasMore)
        #expect(result.total == 3)
        #expect(stub.requests.map { $0.variables["after"] } == [nil, "c1"])
    }

    @Test func stopsAtThePagesAskedForAndSaysThereIsMore() async throws {
        let stub = GitHubStub([.json(searchJSON(["a"], next: "c1"))])
        let result = try await stub.service().search("is:pr", pages: 1)
        #expect(result.hasMore)
        #expect(stub.requests.count == 1)
    }

    @Test func readsNotificationsUntilAShortPage() async throws {
        func thread(_ id: Int) -> String {
            #"{"id":"\#(id)","unread":true,"reason":"mention","updated_at":"2026-01-02T03:04:05Z","#
                + #""subject":{"title":"T","url":null,"type":"Issue"},"repository":{"full_name":"octocat/pulse"}}"#
        }
        let full = "[\((1...GitHubService.notificationPageSize).map(thread).joined(separator: ","))]"
        let stub = GitHubStub([.json(full), .json("[\(thread(999))]")])
        let result = try await stub.service().notifications(all: false, maxPages: 5)
        #expect(result.items.count == GitHubService.notificationPageSize + 1)
        #expect(!result.hasMore)
        #expect(stub.requests.last?.target == "/notifications?all=false&per_page=50&page=2")
    }

    @Test func explainsARefusalOfNotifications() async {
        let stub = GitHubStub([.json(#"{"message":"Forbidden"}"#, status: 403)])
        let error = await #expect(throws: GitHubError.self) {
            try await stub.service().notifications(all: false, maxPages: 1)
        }
        #expect(error?.errorDescription?.hasPrefix("GitHub refused access to notifications (Forbidden).") == true)
    }

    @Test func refusesAThreadIDThatIsNotANumber() async {
        let stub = GitHubStub()
        await #expect(throws: GitHubError.self) { try await stub.service().markNotificationRead("1/../../user") }
        #expect(stub.requests.isEmpty)
    }
}

struct GitHubSearchTests {
    @Test func asksForOneNamedItemAndListsItOnce() async throws {
        let item = itemJSON("a", number: 12)
        let stub = GitHubStub([.json(#"{"data":{"prs":{"nodes":[\#(item)]},"reference":{"issueOrPullRequest":\#(item)}}}"#)])
        let results = try await stub.service().searchEverything("octocat/pulse#12")
        #expect(results.items.map(\.id) == ["a"])
        let request = try #require(stub.requests.first)
        #expect(request.variables["owner"] == "octocat")
        #expect(request.variables["name"] == "pulse")
        #expect(request.query.contains("issueOrPullRequest(number: 12)"))
    }

    @Test func searchesAsWrittenWhenAKindIsNamed() async throws {
        let stub = GitHubStub([.json(#"{"data":{"typed":{"nodes":[]}}}"#)])
        _ = try await stub.service().searchEverything("crash is:pr")
        #expect(stub.requests.first?.variables == ["typed": "crash is:pr"])
    }
}

struct RepositoryOpenPullRequestTests {
    @Test func readsTheRepositoryConnectionInsteadOfTheSearchIndex() async throws {
        let stub = GitHubStub([.json("""
        {"data":{"repository":{"pullRequests":{"totalCount":0,"nodes":[],
        "pageInfo":{"hasNextPage":false,"endCursor":null}}}}}
        """)])
        let page = try await stub.service().repoOpenPullRequests("octocat/pulse", pages: 1)
        #expect(page.total == 0)
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)
        let request = try #require(stub.requests.first)
        #expect(request.query.contains("states: OPEN"))
        #expect(!request.query.contains("search("))
        #expect(request.variables == ["owner": "octocat", "name": "pulse"])
    }

    @MainActor
    @Test func confirmedZeroOverridesTheRepositoryBadge() {
        let base = makeRepo()
        let repo = Repo(id: base.id, fullName: base.fullName, description: base.description,
                        url: base.url, isPrivate: false, isFork: false, isArchived: false,
                        stars: 0, forks: 0, openPRs: 1, openIssues: 0, language: nil,
                        languageColor: nil, defaultBranch: base.defaultBranch, pushedAt: nil)
        let store = AppStore()
        #expect(store.openPullRequestCount(in: repo) == 1)

        let key = HistoryKey(scope: .repo(repo.fullName), state: .open)
        store.history[key] = PRHistory(isLoaded: true, openTotal: 0)

        #expect(store.openPullRequestCount(in: repo) == 0)
    }
}
