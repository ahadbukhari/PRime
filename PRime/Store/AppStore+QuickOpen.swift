import Foundation

/// What the ⌘K panel keeps between openings.
struct QuickOpenState {
    var isShown = false
    /// Pull requests and issues read by pages that keep their own lists, by id.
    var seenItems: [String: WorkItem] = [:]
    /// Repositories opened from a search, by "owner/name".
    var seenRepos: [String: Repo] = [:]
    var budget = SearchBudget()
    /// Recent answers by query, so retyping costs no search.
    var answers: [String: (results: GitHubSearchResults, date: Date)] = [:]
}

extension AppStore {
    static let shortestSearch = 3
    private static let answerLifetime: TimeInterval = 120

    func toggleQuickOpen() {
        guard isSignedIn, !isStarting else { return }
        quickOpen.isShown.toggle()
    }

    /// Adds items to what ⌘K can find.
    func remember(_ items: [WorkItem]) {
        for item in items where item.kind != .draft { quickOpen.seenItems[item.id] = item }
    }

    /// Every repository in memory.
    var loadedRepos: [Repo] {
        var names = Set(repos.map { $0.fullName.lowercased() })
        return repos + quickOpen.seenRepos.values
            .filter { names.insert($0.fullName.lowercased()).inserted }
            .sorted { $0.fullName < $1.fullName }
    }

    /// Every pull request and issue in memory. The lists a refresh keeps current come first.
    var loadedItems: [WorkItem] {
        let sources = [PRFilter.allCases.flatMap { pullRequests[$0] ?? [] }, issues,
                       history.values.flatMap(\.items), Array(quickOpen.seenItems.values)]
        var seen: Set<String> = []
        return sources.joined().filter { $0.kind != .draft && seen.insert($0.id).inserted }
    }

    /// The best loaded matches. With nothing typed, the latest ones.
    func quickMatches(_ query: String) -> (repos: [Repo], items: [WorkItem]) {
        let words = QuickMatch.words(query)
        guard !words.isEmpty else {
            return (Array(loadedRepos.prefix(5)),
                    Array(loadedItems.sorted { $0.updatedAt > $1.updatedAt }.prefix(8)))
        }
        let repos = loadedRepos
            .compactMap { repo in QuickMatch.score(repo, words: words).map { (repo, $0) } }
            .sorted { ($0.1, $0.0.pushedAt ?? .distantPast) > ($1.1, $1.0.pushedAt ?? .distantPast) }
        let items = loadedItems
            .compactMap { item in QuickMatch.score(item, words: words).map { (item, $0) } }
            .sorted { ($0.1, $0.0.updatedAt) > ($1.1, $1.0.updatedAt) }
        return (repos.prefix(8).map(\.0), items.prefix(20).map(\.0))
    }

    func cachedSearch(_ query: String) -> GitHubSearchResults? {
        guard let answer = quickOpen.answers[query], -answer.date.timeIntervalSinceNow < Self.answerLifetime
        else { return nil }
        return answer.results
    }

    /// One search of all of GitHub, counted against the budget. The caller waits for `budget.nextAllowed()`.
    func searchGitHub(_ query: String) async throws -> GitHubSearchResults {
        if let known = cachedSearch(query) { return known }
        let session = generation
        quickOpen.budget.spend()
        let results: GitHubSearchResults
        do {
            #if DEBUG
            if isDemo {
                try await Task.sleep(for: .milliseconds(250))
                results = try DemoData.search(query)
            } else {
                results = try await service.searchEverything(query)
            }
            #else
            results = try await service.searchEverything(query)
            #endif
        } catch let limit as SearchLimited {
            if session == generation { quickOpen.budget.block(until: limit.until) }
            throw limit
        }
        guard session == generation else { throw CancellationError() }
        if quickOpen.answers.count > 50 { quickOpen.answers = [:] }
        quickOpen.answers[query] = (results, .now)
        return results
    }

    /// Goes to a result as an ordinary step, so back returns to where the panel was opened.
    func jump(to result: QuickResult) {
        quickOpen.isShown = false
        switch result {
        case .repo(let repo):
            if !repos.contains(where: { $0.fullName == repo.fullName }) { quickOpen.seenRepos[repo.fullName] = repo }
            if case .repo(let current) = selection, current.id == repo.id {
                path = []
                repoTab = .code
            } else {
                selection = .repo(repo)
            }
        case .item(let item):
            remember([item])
            if case .item(let current) = path.last ?? selected, current.id == item.id { return }
            open(.item(item))
        }
    }
}
