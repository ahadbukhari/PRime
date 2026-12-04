import Foundation

nonisolated struct HistoryKey: Hashable, Sendable {
    let filter: PRFilter
    let state: PRState
}

/// Merged and closed pull requests, loaded only when their list is on screen.
struct PRHistory {
    var items: [WorkItem] = []
    var error: String?
    var isLoaded = false
    var isLoading = false
    var hasMore = false
    /// Search pages requested; grows with "Load older".
    var pages = 1
    /// Identifies the latest fetch, so a slower earlier one cannot overwrite it.
    var request = 0
}

extension AppStore {
    private static let historyPageLimit = 10

    func canLoadOlder(_ key: HistoryKey) -> Bool {
        history[key].map { $0.hasMore && $0.pages < Self.historyPageLimit } ?? false
    }

    func loadOlder(_ key: HistoryKey) async {
        guard canLoadOlder(key), history[key]?.isLoading == false else { return }
        history[key]?.pages += 1
        await loadHistory(key)
    }

    func loadHistory(_ key: HistoryKey) async {
        guard key.state != .open else { return }
        #if DEBUG
        if isDemo {
            history[key] = PRHistory(items: DemoData.history(key), isLoaded: true)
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
            var byID: [String: WorkItem] = [:]
            var hasMore = false
            for query in key.filter.searchQueries(login: login, state: key.state) {
                var cursor: String?
                for page in 1...entry.pages {
                    let result = try await service.searchPage(query, after: cursor)
                    for item in result.items { byID[item.id] = item }
                    cursor = result.next
                    if cursor == nil { break }
                    if page == entry.pages { hasMore = true }
                }
            }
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
