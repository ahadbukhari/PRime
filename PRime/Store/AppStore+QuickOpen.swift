import Foundation

/// What the ⌘K panel keeps between openings.
struct QuickOpenState {
    var isShown = false
    /// Pull requests and issues read by pages that keep their own lists, by id.
    var seenItems: [String: WorkItem] = [:]
    /// Repositories opened from a search, by "owner/name".
    var seenRepos: [String: Repo] = [:]
    var recent: [QuickResult] = []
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
                       history.values.flatMap(\.items), Array(quickOpen.seenItems.values),
                       quickOpen.recent.compactMap { if case .item(let item) = $0 { item } else { nil } }]
        var seen: Set<String> = []
        return sources.joined().filter { $0.kind != .draft && seen.insert($0.id).inserted }
    }

    var currentRepositoryName: String? {
        for route in path.reversed() + [selected].compactMap({ $0 }) {
            switch route {
            case .repo(let repo): return repo.fullName
            case .code(let location): return location.repo.fullName
            case .item(let item) where !item.repo.isEmpty: return item.repo
            default: continue
            }
        }
        if case .repo(let repo) = selection { return repo.fullName }
        return nil
    }

    func recordQuickVisit() {
        let result: QuickResult
        switch path.last ?? selected {
        case .item(let item) where item.kind != .draft: result = .item(item)
        case .repo(let repo): result = .repo(repo)
        case .code(let location): result = .code(location)
        case nil:
            guard case .repo(let repo) = selection else { return }
            result = .repo(repo)
        default: return
        }
        guard quickOpen.recent.first != result else { return }
        quickOpen.recent.removeAll { $0.id == result.id }
        quickOpen.recent.insert(result, at: 0)
        if quickOpen.recent.count > 12 { quickOpen.recent.removeLast() }
    }

    func exactMatch(_ reference: QuickReference) -> GitHubSearchResults {
        if reference.number != nil {
            return GitHubSearchResults(items: Array(loadedItems.lazy.filter(reference.matches).prefix(1)))
        }
        return GitHubSearchResults(repos: Array(loadedRepos.lazy.filter {
            $0.fullName.caseInsensitiveCompare(reference.repo) == .orderedSame
        }.prefix(1)))
    }

    func resolveQuickReference(_ reference: QuickReference) async throws -> GitHubSearchResults {
        let local = exactMatch(reference)
        if isDemo || !local.items.isEmpty || !local.repos.isEmpty { return local }
        let session = generation
        let result = try await service.resolve(reference)
        try Task.checkCancellation()
        guard session == generation else { throw CancellationError() }
        return result
    }

    func quickPages(_ query: String) -> [QuickResult] {
        let words = QuickMatch.words(query)
        return QuickPage.allCases.filter { page in
            let searchable = "\(page.rawValue) \(page.aliases)".lowercased()
            return words.allSatisfy { searchable.contains($0) }
        }.map(QuickResult.page)
    }

    func quickRepositorySections(_ query: String) -> [QuickResult] {
        guard let name = currentRepositoryName,
              let repo = loadedRepos.first(where: { $0.fullName.caseInsensitiveCompare(name) == .orderedSame })
        else { return [] }

        let words = QuickMatch.words(query)
        return RepoTab.allCases.filter { tab in
            words.allSatisfy { tab.rawValue.lowercased().contains($0) }
        }.map { .repoSection(repo, $0) }
    }

    func quickFiles(_ query: String) -> [QuickResult] {
        let words = QuickMatch.words(query)
        guard !words.isEmpty else { return [] }
        let currentRepo = currentRepositoryName
        let phrase = words.joined(separator: " ")
        var matches: [(location: CodeLocation, rank: Int)] = []
        for (folder, listing) in code.folders where codeRoot(of: folder.repo).ref == folder.ref {
            for entry in listing.entries {
                let path = entry.path.lowercased()
                guard words.allSatisfy({ path.contains($0) }) else { continue }
                var location = folder
                location.path = entry.path
                location.isDirectory = entry.kind == .folder
                let exact = path == phrase || entry.name.lowercased() == phrase
                let rank = (exact ? 2 : 0) + (folder.repo.fullName == currentRepo ? 1 : 0)
                matches.append((location, rank))
            }
        }
        return matches.sorted {
            if $0.rank != $1.rank { return $0.rank > $1.rank }
            return ($0.location.repo.fullName, $0.location.path) < ($1.location.repo.fullName, $1.location.path)
        }.prefix(12).map { .code($0.location) }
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
        case .page(let page):
            let target: SidebarSelection = switch page {
            case .overview: .overview
            case .inbox: .notifications
            case .pullRequests: .pullRequests(.involved)
            case .reviewRequests: .pullRequests(.reviewRequested)
            case .issues: .issues
            case .repositories: .repositories
            case .actions: .workflows(.all)
            case .projects: .projects
            }
            if selection == target { path = [] }
            else { selection = target }
        case .code(let location):
            repoTab = .code
            browse(location)
        case .repoSection(let repo, let tab):
            selection = .repo(repo)
            path = []
            repoTab = tab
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
