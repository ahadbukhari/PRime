import Foundation

/// The lists that every refresh brings: the open pull requests of each filter, and the open issues.
nonisolated enum OpenList: Hashable, Sendable {
    case pulls(PRFilter)
    case issues

    func query(login: String) -> String {
        switch self {
        case .pulls(let filter): filter.searchQuery(login: login)
        case .issues: "is:issue is:open archived:false sort:updated-desc involves:@me"
        }
    }
}

/// How far an open list has been read.
struct OpenPaging {
    /// Search pages of 50; grows with "Load more", and every refresh reads them all again.
    var pages = 1
    var total = 0
    var hasMore = false
    var isLoading = false
    var error: String?
}

extension AppStore {
    static let openPageLimit = 10

    func loadedItems(_ list: OpenList) -> [WorkItem] {
        switch list {
        case .pulls(let filter): pullRequests[filter] ?? []
        case .issues: issues
        }
    }

    /// How many a list holds on GitHub, even when not all of them are loaded.
    func openCount(_ list: OpenList) -> Int {
        let loaded = loadedItems(list).count
        guard let paging = openPaging[list], paging.hasMore else { return loaded }
        return max(paging.total, loaded)
    }

    func canLoadMore(_ list: OpenList) -> Bool {
        openPaging[list].map { $0.hasMore && $0.pages < Self.openPageLimit } ?? false
    }

    func pagesWanted(_ list: OpenList) -> Int { openPaging[list]?.pages ?? 1 }

    /// Takes in what was read, unless more pages were asked for while it was on its way.
    func receive(_ result: ItemPages, for list: OpenList, pages: Int) {
        guard pagesWanted(list) == pages else { return }
        var paging = openPaging[list] ?? OpenPaging()
        paging.total = result.total
        paging.hasMore = result.hasMore
        paging.error = nil
        openPaging[list] = paging
        setItems(result.items, for: list)
    }

    func loadMore(_ list: OpenList) async {
        guard canLoadMore(list), openPaging[list]?.isLoading == false else { return }
        #if DEBUG
        if isDemo {
            setItems(loadedItems(list) + DemoData.more(list), for: list)
            openPaging[list]?.hasMore = false
            return
        }
        #endif
        guard let login = viewer?.login else { return }
        let session = generation
        let pages = pagesWanted(list) + 1
        openPaging[list]?.pages = pages
        openPaging[list]?.isLoading = true
        do {
            let result = try await service.search(list.query(login: login), pages: pages)
            guard session == generation else { return }
            // Older pull requests shown on request are not news.
            remember(result.items, in: list)
            receive(result, for: list, pages: pages)
        } catch {
            guard session == generation else { return }
            openPaging[list]?.pages = pages - 1
            openPaging[list]?.error = error.localizedDescription
        }
        openPaging[list]?.isLoading = false
    }
}
