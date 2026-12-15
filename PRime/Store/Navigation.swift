import Foundation

/// The three areas the sidebar switches between.
enum SidebarMode: String, CaseIterable, Identifiable {
    case activity = "Activity"
    case code = "Code"
    case projects = "Projects"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .activity: "bubble.left.and.bubble.right"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .projects: "rectangle.split.3x1"
        }
    }

    /// The page the area opens on the first time.
    var home: SidebarSelection {
        switch self {
        case .activity: .overview
        case .code: .repositories
        case .projects: .projects
        }
    }
}

extension SidebarSelection {
    var mode: SidebarMode {
        switch self {
        case .overview, .notifications, .pullRequests, .issues: .activity
        case .repositories, .repo, .workflows: .code
        case .projects, .project: .projects
        }
    }
}

/// Where the main window is.
nonisolated struct Location: Equatable, Codable, Sendable {
    var selection: SidebarSelection
    var selected: Route?
    var path: [Route] = []
    var repoTab = RepoTab.code
    var prState = PRState.open
    var prRepo: String?
}

/// Back and forward, as in a browser.
struct NavigationHistory {
    private(set) var back: [Location] = []
    private(set) var forward: [Location] = []
    /// The place a back or forward step is heading to, so that arriving there isn't recorded as a new visit.
    private var expected: Location?

    mutating func record(from old: Location, to new: Location) {
        if let target = expected {
            expected = nil
            if target == new { return }
        }
        // A list picking its first row is part of arriving, not a step of its own.
        if old.selection == new.selection && old.selected == nil && new.selected != nil
            && old.path.isEmpty && new.path.isEmpty && old.repoTab == new.repoTab
            && old.prState == new.prState && old.prRepo == new.prRepo { return }
        back.append(old)
        if back.count > 50 { back.removeFirst() }
        forward = []
    }

    mutating func goBack(from current: Location) -> Location? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        expected = target
        return target
    }

    mutating func goForward(from current: Location) -> Location? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        expected = target
        return target
    }
}

extension AppStore {
    var location: Location {
        Location(selection: selection, selected: selected, path: path, repoTab: repoTab,
                 prState: prState, prRepo: prRepo)
    }

    var canGoBack: Bool { !navigation.back.isEmpty || !path.isEmpty }

    var canGoForward: Bool { !navigation.forward.isEmpty }

    func goBack() {
        if let target = navigation.goBack(from: location) {
            show(target)
        } else {
            _ = path.popLast()
        }
    }

    func goForward() {
        if let target = navigation.goForward(from: location) { show(target) }
    }

    func show(_ target: Location) {
        // Order matters: changing the selection clears the row, and changing the row clears the path.
        selection = target.selection
        prState = target.prState
        prRepo = target.prRepo
        selected = target.selected
        path = target.path
        repoTab = target.repoTab
    }

    /// Switches area, returning to the page last seen there.
    func show(_ mode: SidebarMode) {
        guard mode != selection.mode else { return }
        selection = lastSelection[mode] ?? mode.home
    }
}
