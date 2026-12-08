import Foundation

/// Whose pull requests a list shows: those matching one of the sidebar filters, or all of one repository's.
nonisolated enum PRScope: Hashable, Sendable {
    case filter(PRFilter)
    /// "owner/name".
    case repo(String)
    case repoIssues(String)

    func queries(login: String, state: PRState) -> [String] {
        switch self {
        case .filter(let filter): filter.searchQueries(login: login, state: state)
        // A repository picked by name shows everything in it, archived or not.
        case .repo(let name): ["repo:\(name) is:pr \(state == .open ? "is:open" : state.qualifier) sort:updated-desc"]
        case .repoIssues(let name): ["repo:\(name) is:issue is:\(state == .closed ? "closed" : "open") sort:updated-desc"]
        }
    }
}

nonisolated struct HistoryKey: Hashable, Sendable {
    let scope: PRScope
    let state: PRState
    var filters = RepoItemFilters()

    func queries(login: String) -> [String] {
        scope.queries(login: login, state: state).map { $0 + filters.qualifiers }
    }
}

nonisolated struct RepoItemFilters: Hashable, Sendable {
    var author = ""
    var assignee = ""
    var label = ""

    var isEmpty: Bool { author.isEmpty && assignee.isEmpty && label.isEmpty }

    var normalized: Self {
        RepoItemFilters(author: Self.login(author), assignee: Self.login(assignee),
                        label: label.split(whereSeparator: \.isNewline).joined(separator: " ")
                            .trimmingCharacters(in: .whitespaces))
    }

    private static func login(_ text: String) -> String {
        let login = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if login == "@me" { return login }
        let value = String(login.drop(while: { $0 == "@" }))
        return value.wholeMatch(of: /[A-Za-z0-9-]+/) == nil ? "" : value
    }

    var qualifiers: String {
        let values = normalized
        var result = ""
        if !values.author.isEmpty { result += " author:\(values.author)" }
        if !values.assignee.isEmpty { result += " assignee:\(values.assignee)" }
        if !values.label.isEmpty {
            let escaped = values.label.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            result += " label:\"\(escaped)\""
        }
        return result
    }
}

/// Pull requests that a refresh doesn't bring: merged and closed ones, and whole repositories.
/// Loaded only while their list is on screen.
struct PRHistory {
    var items: [WorkItem] = []
    var error: String?
    var isLoaded = false
    var isLoading = false
    var hasMore = false
    var openTotal: Int?
    /// Search pages requested; grows with "Load older".
    var pages = 1
    /// Identifies the latest fetch, so a slower earlier one cannot overwrite it.
    var request = 0
}

extension AppStore {
    private static let historyPageLimit = 10

    func openPullRequestCount(in repo: Repo) -> Int {
        history[HistoryKey(scope: .repo(repo.fullName), state: .open)]?.openTotal ?? repo.openPRs
    }

    func canLoadOlder(_ key: HistoryKey) -> Bool {
        history[key].map { $0.hasMore && $0.pages < Self.historyPageLimit } ?? false
    }

    func loadOlder(_ key: HistoryKey) async {
        guard canLoadOlder(key), history[key]?.isLoading == false else { return }
        let session = generation
        let pages = history[key]?.pages ?? 1
        history[key]?.pages = pages + 1
        await loadHistory(key)
        if session == generation, history[key]?.error != nil, history[key]?.pages == pages + 1 {
            history[key]?.pages = pages
        }
    }

    func loadHistory(_ key: HistoryKey) async {
        // The open lists of the sidebar filters come with every refresh.
        if case .filter = key.scope, key.state == .open { return }
        #if DEBUG
        if isDemo {
            let items = DemoData.history(key)
            var entry = PRHistory(items: items, isLoaded: true)
            if case .repo = key.scope, key.state == .open, key.filters.isEmpty { entry.openTotal = items.count }
            history[key] = entry
            return
        }
        #endif
        guard let login = viewer?.login else { return }
        let session = generation
        var entry = history[key] ?? PRHistory()
        entry.request += 1
        entry.isLoading = true
        history[key] = entry
        let request = entry.request
        var isCurrent: Bool { session == generation && history[key]?.request == request }
        defer { if isCurrent { history[key]?.isLoading = false } }
        do {
            if case .repo(let name) = key.scope, key.state == .open, key.filters.isEmpty {
                let page = try await service.repoOpenPullRequests(name, pages: entry.pages)
                try Task.checkCancellation()
                guard isCurrent else { return }
                history[key]?.items = page.items
                history[key]?.hasMore = page.hasMore
                history[key]?.openTotal = page.total
                history[key]?.isLoaded = true
                history[key]?.error = nil
                return
            }
            var byID: [String: WorkItem] = [:]
            var hasMore = false
            for query in key.queries(login: login) {
                var cursor: String?
                for page in 1...entry.pages {
                    let result = try await service.searchPage(query, after: cursor)
                    for item in result.items { byID[item.id] = item }
                    cursor = result.next
                    if cursor == nil { break }
                    if page == entry.pages { hasMore = true }
                }
            }
            try Task.checkCancellation()
            guard isCurrent else { return }
            history[key]?.items = byID.values.sorted { $0.updatedAt > $1.updatedAt }
            history[key]?.hasMore = hasMore
            history[key]?.isLoaded = true
            history[key]?.error = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            if isCurrent { history[key]?.error = error.localizedDescription }
        }
    }
}
