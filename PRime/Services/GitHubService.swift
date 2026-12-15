import Foundation

nonisolated enum GitHubError: LocalizedError {
    case unauthorized
    case missingScope(String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "Invalid or expired GitHub token."
        case .missingScope(let message): "Your token is missing a permission. \(message)"
        case .api(let message): message
        }
    }
}

nonisolated private struct GraphQLPayload: Encodable {
    let query: String
    let variables: [String: String]
}

nonisolated private struct GraphQLErrors: Decodable {
    nonisolated struct Failure: Decodable {
        let type: String?
        let message: String
    }
    let errors: [Failure]?
}

nonisolated private struct GraphQLEnvelope<D: Decodable>: Decodable {
    let data: D?
}

/// GitHub's error answer. For refused writes the useful sentence is usually in `errors`.
nonisolated struct ErrorBody: Decodable {
    nonisolated struct Detail: Decodable {
        let message: String?
        init(from decoder: any Decoder) throws {
            // Some endpoints list plain strings, others objects.
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                message = text
            } else {
                enum Key: CodingKey { case message }
                message = try decoder.container(keyedBy: Key.self).decodeIfPresent(String.self, forKey: .message)
            }
        }
    }
    let message: String
    let errors: [Detail]?

    var summary: String {
        let details = (errors ?? []).compactMap(\.message)
        return details.isEmpty ? message : details.joined(separator: " ")
    }
}

actor GitHubService {
    private let apiBase = "https://api.github.com"
    let session: URLSession
    let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private(set) var credential = Credential("")
    private let signIn: DeviceSignIn
    private var credentialRenewed: (@Sendable (Credential) async -> Void)?
    /// The renewal under way, and the token number it is for. A refresh token works only once.
    private var renewal: (number: Int, task: Task<Void, any Error>)?
    /// Goes up with each new token, so that late answers to an old one don't count.
    private(set) var tokenNumber = 0
    var rateTracker = RateLimitTracker()
    var publishedRateStatus = RateStatus()
    let rateContinuation: AsyncStream<RateStatus>.Continuation
    /// Each change in where the rate limits stand. For one reader.
    nonisolated let rateUpdates: AsyncStream<RateStatus>

    init(configuration config: URLSessionConfiguration = .ephemeral) {
        (rateUpdates, rateContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)
        signIn = DeviceSignIn(configuration: config)
    }

    func setToken(_ token: String) {
        setCredential(Credential(token))
    }

    func setCredential(_ credential: Credential, onRenewed: (@Sendable (Credential) async -> Void)? = nil) {
        credentialRenewed = onRenewed
        guard credential != self.credential else { return }
        self.credential = credential
        // Limits belong to the account behind the token.
        tokenNumber += 1
        rateTracker = RateLimitTracker()
        publishRateStatus()
    }

    // MARK: - Renewal

    /// The request with the token to use now, renewed first if it has run out or soon will.
    func authorize(_ request: URLRequest) async throws -> URLRequest {
        let number = tokenNumber
        if credential.isDue { try await renew() }
        // Never send one account's request with another's token.
        guard number == tokenNumber else { throw GitHubError.unauthorized }
        var request = request
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Whether a refused request is worth sending once more, renewing the token if that is what it takes.
    func shouldRetry(_ request: URLRequest, _ response: URLResponse, sentWith: Int) async throws -> Bool {
        guard (response as? HTTPURLResponse)?.statusCode == 401, sentWith == tokenNumber else { return false }
        // Renewed while this request was on its way.
        if request.value(forHTTPHeaderField: "Authorization") != "Bearer \(credential.accessToken)" { return true }
        guard credential.refreshToken != nil else { return false }
        try await renew()
        return sentWith == tokenNumber
    }

    /// Requests that need a new token at the same time share one renewal.
    private func renew() async throws {
        if let renewal, renewal.number == tokenNumber { return try await renewal.task.value }
        guard let refreshToken = credential.refreshToken else { return }
        let number = tokenNumber
        // A task of its own, so that a caller who gives up does not lose the new tokens.
        let task = Task {
            defer { if renewal?.number == number { renewal = nil } }
            do {
                let renewed = try await signIn.renew(refreshToken, session: credential.session)
                guard number == tokenNumber else { return }
                credential = renewed
                await credentialRenewed?(renewed)
            } catch GitHubError.unauthorized where number == tokenNumber {
                credential.refreshToken = nil
                throw GitHubError.unauthorized
            }
        }
        renewal = (number, task)
        try await task.value
    }

    // MARK: - Reads

    func viewer() async throws -> Viewer {
        nonisolated struct Response: Decodable {
            nonisolated struct V: Decodable {
                let login: String
                let name: String?
                let avatarUrl: URL?
            }
            let viewer: V
        }
        let v = try await graphQL(Query.viewer, as: Response.self).viewer
        return Viewer(login: v.login, name: v.name, avatarURL: v.avatarUrl)
    }

    /// The first `pages` pages of a search.
    func search(_ query: String, pages: Int) async throws -> ItemPages {
        var result = ItemPages()
        var cursor: String?
        for _ in 0..<max(1, pages) {
            let page = try await searchPage(query, after: cursor)
            result.append(page.items)
            result.total = page.total
            cursor = page.next
            if cursor == nil { break }
        }
        result.hasMore = cursor != nil
        return result
    }

    /// Up to 50 results; `next` is the cursor of the following page, if there is one.
    func searchPage(_ query: String, after cursor: String? = nil) async throws
        -> (items: [WorkItem], next: String?, total: Int) {
        nonisolated struct Response: Decodable { let search: Nodes<ItemDTO> }
        var variables = ["q": query]
        if let cursor { variables["after"] = cursor }
        let found = try await graphQL(Query.search, variables, as: Response.self).search
        let next = found.pageInfo.flatMap { $0.hasNextPage ? $0.endCursor : nil }
        return (found.items.compactMap(\.model), next, found.totalCount ?? 0)
    }

    func repositories() async throws -> [Repo] {
        nonisolated struct Response: Decodable {
            nonisolated struct V: Decodable { let repositories: Nodes<RepoDTO> }
            let viewer: V
        }
        var result: [Repo] = []
        var cursor: String?
        // Capped at 500 repositories to keep refreshes quick.
        for _ in 0..<10 {
            let variables: [String: String] = cursor.map { ["cursor": $0] } ?? [:]
            let page = try await graphQL(Query.repositories, variables, as: Response.self).viewer.repositories
            result += page.items.map(\.model)
            guard let info = page.pageInfo, info.hasNextPage else { break }
            cursor = info.endCursor
        }
        return result
    }

    func repoOpenPullRequests(_ fullName: String, pages: Int) async throws -> ItemPages {
        nonisolated struct Response: Decodable {
            nonisolated struct Repository: Decodable { let pullRequests: Nodes<ItemDTO> }
            let repository: Repository
        }
        let name = fullName.split(separator: "/", omittingEmptySubsequences: false)
        guard name.count == 2, name.allSatisfy({ !$0.isEmpty }) else {
            throw GitHubError.api("Invalid repository name.")
        }
        var variables = ["owner": String(name[0]), "name": String(name[1])]
        var result = ItemPages()
        for _ in 0..<pages {
            let page = try await graphQL(Query.repoOpenPullRequests, variables, as: Response.self).repository.pullRequests
            result.append(page.items.compactMap(\.model))
            result.total = page.totalCount ?? result.items.count
            let cursor = page.pageInfo.flatMap { $0.hasNextPage ? $0.endCursor : nil }
            result.hasMore = cursor != nil
            guard let cursor else { break }
            variables["prs"] = cursor
        }
        return result
    }

    /// A repository's open pull requests and issues, as many pages of 50 of each as asked for.
    func repoItems(_ repo: Repo, prPages: Int = 1, issuePages: Int = 1) async throws -> (prs: ItemPages, issues: ItemPages) {
        nonisolated struct Response: Decodable {
            nonisolated struct R: Decodable {
                let pullRequests: Nodes<ItemDTO>
                let issues: Nodes<ItemDTO>
            }
            let repository: R
        }
        var prs = ItemPages(), issues = ItemPages()
        var prCursor: String?, issueCursor: String?
        for index in 0..<max(prPages, issuePages, 1) {
            let wantsPRs = index == 0 || (index < prPages && prCursor != nil)
            let wantsIssues = index == 0 || (index < issuePages && issueCursor != nil)
            guard wantsPRs || wantsIssues else { break }
            var variables = ["owner": repo.owner, "name": repo.name]
            if let prCursor { variables["prs"] = prCursor }
            if let issueCursor { variables["issues"] = issueCursor }
            let r = try await graphQL(Query.repoItems, variables, as: Response.self).repository
            // The list that isn't being read further comes along anyway, and is ignored.
            if wantsPRs {
                prs.append(r.pullRequests.items.compactMap(\.model))
                prs.total = r.pullRequests.totalCount ?? 0
                prCursor = r.pullRequests.pageInfo.flatMap { $0.hasNextPage ? $0.endCursor : nil }
            }
            if wantsIssues {
                issues.append(r.issues.items.compactMap(\.model))
                issues.total = r.issues.totalCount ?? 0
                issueCursor = r.issues.pageInfo.flatMap { $0.hasNextPage ? $0.endCursor : nil }
            }
        }
        prs.hasMore = prCursor != nil
        issues.hasMore = issueCursor != nil
        return (prs, issues)
    }

    func detail(for item: WorkItem, depth: DetailDepth = DetailDepth()) async throws -> ItemDetail {
        nonisolated struct Response: Decodable { let node: DetailNodeDTO }
        let node = try await graphQL(Query.itemDetail, ["id": item.id], as: Response.self).node
        guard let fresh = node.item.model else { throw GitHubError.api("This item is no longer available.") }
        var conversation = node.conversation
        try await fill(&conversation, to: depth)
        guard fresh.kind == .pullRequest else { return conversation.detail(item: fresh, files: []) }
        // The diff is worth showing even if the ticks can't be read.
        async let viewed = try? viewedStates(of: fresh, pages: depth.filePages)
        let changed = try await files(for: fresh, pages: depth.filePages)
        var detail = conversation.detail(item: fresh, files: changed.files)
        detail.canLoadMoreFiles = changed.isFull && depth.filePages < DetailDepth.maxFilePages
        detail.viewed = await viewed
        return detail
    }

    /// `isFull` means the last page asked for was filled, so there may be more.
    private func files(for item: WorkItem, pages: Int) async throws -> (files: [ChangedFile], isFull: Bool) {
        var result: [ChangedFile] = []
        for page in 1...pages {
            let data = try await rest("/repos/\(item.repo)/pulls/\(item.number)/files?per_page=100&page=\(page)")
            let batch = try decoder.decode([ChangedFile].self, from: data)
            result += batch
            if batch.count < 100 { return (result, false) }
        }
        return (result, true)
    }

    func projects() async throws -> [Project] {
        nonisolated struct UserResponse: Decodable {
            nonisolated struct V: Decodable { let projectsV2: Nodes<ProjectDTO> }
            let viewer: V
        }
        nonisolated struct OrgResponse: Decodable {
            nonisolated struct Org: Decodable { let projectsV2: Nodes<ProjectDTO> }
            nonisolated struct V: Decodable { let organizations: Nodes<Org> }
            let viewer: V
        }
        var all = try await graphQL(Query.userProjects, as: UserResponse.self)
            .viewer.projectsV2.items.map(\.model)
        // Organisation access can be restricted (SSO, missing read:org); personal projects still show.
        do {
            let orgs = try await graphQL(Query.orgProjects, as: OrgResponse.self)
            all += orgs.viewer.organizations.items.flatMap { $0.projectsV2.items.map(\.model) }
        } catch let limit as RateLimit {
            throw limit
        } catch {}
        return all.sorted { $0.updatedAt > $1.updatedAt }
    }

    func board(for project: Project) async throws -> ProjectBoard {
        nonisolated struct Response: Decodable {
            nonisolated struct Field: Decodable {
                let id: String?
                let options: [StatusOption]?
            }
            nonisolated struct Value: Decodable { let optionId: String? }
            nonisolated struct Card: Decodable {
                let id: String
                let fieldValueByName: Value?
                let content: ItemDTO?
            }
            nonisolated struct Node: Decodable {
                let field: Field?
                let items: Nodes<Card>
            }
            let node: Node
        }
        var cards: [ProjectCard] = []
        var field: Response.Field?
        var cursor: String?
        for _ in 0..<10 {
            var variables = ["id": project.id]
            if let cursor { variables["cursor"] = cursor }
            let node = try await graphQL(Query.board, variables, as: Response.self).node
            field = node.field
            cards += node.items.items.compactMap { card in
                card.content?.model.map {
                    ProjectCard(id: card.id, statusOptionID: card.fieldValueByName?.optionId, item: $0)
                }
            }
            guard let info = node.items.pageInfo, info.hasNextPage else { break }
            cursor = info.endCursor
        }
        return ProjectBoard(projectID: project.id, statusFieldID: field?.id,
                            columns: field?.options ?? [], cards: cards)
    }

    // MARK: - Writes

    func moveCard(_ cardID: String, in board: ProjectBoard, to optionID: String?) async throws {
        guard let fieldID = board.statusFieldID else { return }
        var variables = ["project": board.projectID, "item": cardID, "field": fieldID]
        nonisolated struct Ignored: Decodable {}
        if let optionID {
            variables["option"] = optionID
            _ = try await graphQL(Query.moveCard, variables, as: Ignored.self)
        } else {
            _ = try await graphQL(Query.clearCardStatus, variables, as: Ignored.self)
        }
    }

    func postComment(_ item: WorkItem, body: String) async throws {
        try await rest("/repos/\(item.repo)/issues/\(item.number)/comments", method: "POST", body: ["body": body])
    }

    /// The commit message and description GitHub itself would suggest, following the repository's settings.
    func mergeMessage(for item: WorkItem, method: MergeMethod) async throws -> MergeMessage {
        nonisolated struct Response: Decodable {
            nonisolated struct Node: Decodable {
                let viewerMergeHeadlineText: String
                let viewerMergeBodyText: String
            }
            let node: Node
        }
        let node = try await graphQL(Query.mergeMessage, ["id": item.id, "method": method.rawValue.uppercased()],
                                     as: Response.self).node
        return MergeMessage(headline: node.viewerMergeHeadlineText, body: node.viewerMergeBodyText)
    }

    func merge(_ item: WorkItem, method: MergeMethod, message: MergeMessage? = nil) async throws {
        var payload = ["merge_method": method.rawValue]
        if let message {
            if !message.headline.isEmpty { payload["commit_title"] = message.headline }
            payload["commit_message"] = message.body
        }
        // GitHub rejects the merge if new commits arrived since this PR was displayed.
        if let sha = item.headSHA { payload["sha"] = sha }
        try await rest("/repos/\(item.repo)/pulls/\(item.number)/merge", method: "PUT", body: payload)
    }

    func setState(_ item: WorkItem, open: Bool) async throws {
        try await rest("/repos/\(item.repo)/issues/\(item.number)", method: "PATCH",
                       body: ["state": open ? "open" : "closed"])
    }

    func createIssue(in repo: Repo, title: String, body: String) async throws {
        try await rest("/repos/\(repo.fullName)/issues", method: "POST", body: ["title": title, "body": body])
    }

    // MARK: - Transport

    func graphQL<T: Decodable>(_ query: String, _ variables: [String: String] = [:],
                                       as type: T.Type) async throws -> T {
        var request = try makeRequest("/graphql")
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(GraphQLPayload(query: query, variables: variables))
        let (data, response) = try await send(request)
        try validate(response, data)

        let failures = (try? decoder.decode(GraphQLErrors.self, from: data))?.errors ?? []
        // Mutations must not report success when GitHub returned any error.
        let isMutation = query.hasPrefix("mutation")
        if !isMutation {
            // Queries may return partial data (e.g. one SSO-protected organisation); keep what we got.
            do {
                if let result = try decoder.decode(GraphQLEnvelope<T>.self, from: data).data { return result }
            } catch where failures.isEmpty {
                throw GitHubError.api("Unexpected response from GitHub.")
            } catch {}
        }
        if let scope = failures.first(where: { $0.type == "INSUFFICIENT_SCOPES" }) {
            throw GitHubError.missingScope(scope.message)
        }
        if let first = failures.first { throw GitHubError.api(first.message) }
        if isMutation, let result = try decoder.decode(GraphQLEnvelope<T>.self, from: data).data { return result }
        throw GitHubError.api("Unexpected response from GitHub.")
    }

    @discardableResult
    func rest(_ path: String, method: String = "GET", body: (any Encodable & Sendable)? = nil) async throws -> Data {
        var request = try makeRequest(path)
        request.httpMethod = method
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        let (data, response) = try await send(request)
        try validate(response, data)
        return data
    }

    func makeRequest(_ path: String) throws -> URLRequest {
        guard !credential.accessToken.isEmpty, let url = URL(string: apiBase + path) else { throw GitHubError.unauthorized }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("PRime", forHTTPHeaderField: "User-Agent")
        return request
    }

    func validate(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return }
        if http.statusCode == 401 { throw GitHubError.unauthorized }
        let message = (try? decoder.decode(ErrorBody.self, from: data))?.summary
        throw GitHubError.api(message ?? "GitHub returned error \(http.statusCode).")
    }
}
