import Foundation

nonisolated struct WorkspaceSnapshot: Codable, Sendable {
    let location: Location
    let branches: [String: String]
    let reviews: [String: ReviewPosition]
}

extension AppStore {
    /// What is on screen now, as it is to be found at the next launch.
    func makeSnapshot() -> Snapshot? {
        guard let viewer else { return nil }
        func list(_ list: OpenList) -> Snapshot.List? {
            // A list that was never read is left out, so it doesn't come back looking empty.
            openPaging[list].map { Snapshot.List(loadedItems(list), total: $0.total, hasMore: $0.hasMore) }
        }
        let lists = PRFilter.allCases.compactMap { filter in list(.pulls(filter)).map { (filter, $0) } }
        let kept = inbox.isLoaded
            ? Snapshot.Inbox(items: inbox.items, hasOlder: inbox.hasOlder, hasMoreUnread: inbox.hasMoreUnread,
                             fetchedAt: inbox.fetchedAt)
            : nil
        return Snapshot(viewer: viewer, pullRequests: Dictionary(uniqueKeysWithValues: lists), issues: list(.issues),
                        repos: repos, projects: projects, runs: runs, inbox: kept, lastUpdated: lastUpdated)
    }
}
