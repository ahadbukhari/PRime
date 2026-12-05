import SwiftUI

/// The lists the menu bar panel can switch between.
enum MenuSection: CaseIterable, Identifiable {
    case review, mine, assigned

    var id: Self { self }

    var title: String {
        switch self {
        case .review: "Needs review"
        case .mine: "Mine"
        case .assigned: "Assigned"
        }
    }

    var filter: PRFilter {
        switch self {
        case .review: .reviewRequested
        case .mine: .created
        case .assigned: .assigned
        }
    }

    var emptyTitle: String {
        switch self {
        case .review: "Nothing to review"
        case .mine: "No open pull requests"
        case .assigned: "Nothing assigned to you"
        }
    }

    var emptyMessage: String {
        switch self {
        case .review: "Review requests will show up here."
        case .mine: "Pull requests you open will show up here."
        case .assigned: "Pull requests assigned to you will show up here."
        }
    }
}

/// What the panel and the menu bar label show, copied out of the store so every state can be drawn on its own.
struct MenuSnapshot {
    var isSignedIn = false
    var isDemo = false
    var isLoading = false
    var viewer: Viewer?
    var lastUpdated: Date?
    var error: String?
    /// Set while GitHub is refusing requests.
    var rateLimit: RateLimit?
    var lists: [PRFilter: [WorkItem]] = [:]
    /// How many each list holds on GitHub, where that is more than is loaded.
    var totals: [PRFilter: Int] = [:]

    func items(in section: MenuSection) -> [WorkItem] { lists[section.filter] ?? [] }

    /// Every pull request with failing checks across the three sections, each listed once.
    var failing: [WorkItem] {
        var seen: Set<String> = []
        return MenuSection.allCases.flatMap { items(in: $0) }
            .filter { $0.ciStatus == .failure && seen.insert($0.id).inserted }
    }

    func count(in section: MenuSection) -> Int { max(totals[section.filter] ?? 0, items(in: section).count) }

    var reviewCount: Int { count(in: .review) }
    var hasData: Bool { lastUpdated != nil }
}

extension AppStore {
    var menuSnapshot: MenuSnapshot {
        MenuSnapshot(isSignedIn: isSignedIn, isDemo: isDemo, isLoading: isLoading, viewer: viewer,
                     lastUpdated: lastUpdated, error: errorMessage, rateLimit: rate.limit(), lists: pullRequests,
                     totals: Dictionary(uniqueKeysWithValues: PRFilter.allCases.map { ($0, openCount(.pulls($0))) }))
    }

    /// Points the main window at a pull request, in the list it was picked from.
    func reveal(_ item: WorkItem, in filter: PRFilter) {
        selection = .pullRequests(filter)
        search = ""
        prState = .open
        prRepo = nil
        collapsedRepos.remove(item.repo)
        selected = .item(item)
        path = []
    }
}

extension WorkItem {
    var webURL: URL? {
        url ?? (repo.isEmpty ? nil : URL(string: "https://github.com/\(repo)/pull/\(number)"))
    }
}
