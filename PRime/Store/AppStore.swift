import Foundation
import Observation

enum SidebarSelection: Hashable {
    case overview
    case notifications
    case pullRequests(PRFilter)
    case issues
    case workflows(RunFilter)
    case repositories
    case repo(Repo)
    case projects
    case project(Project)

    // Projects are matched by id, so a refreshed title or item count keeps the sidebar row selected.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    private var key: String {
        switch self {
        case .overview: "overview"
        case .notifications: "notifications"
        case .pullRequests(let filter): "pulls:\(filter.rawValue)"
        case .issues: "issues"
        case .workflows(let filter): "workflows:\(filter.rawValue)"
        case .repositories: "repositories"
        case .repo(let repo): "repo:\(repo.id)"
        case .projects: "projects"
        case .project(let project): "project:\(project.id)"
        }
    }
}

enum RunFilter: String, CaseIterable {
    case all = "All Runs"
    case failed = "Failed"
    case active = "In Progress"

    func includes(_ run: WorkflowRun) -> Bool {
        switch self {
        case .all: true
        case .failed: run.state == .failure
        case .active: run.state.isActive
        }
    }
}

enum RepoTab: String, CaseIterable {
    case code = "Code"
    case pullRequests = "Pull Requests"
    case issues = "Issues"
    case actions = "Actions"
    case releases = "Releases"
}

enum Route: Hashable {
    case item(WorkItem)
    case repo(Repo)
    case run(WorkflowRun)
    case code(CodeLocation)
    case notification(InboxNotification)
}

@MainActor
@Observable
final class AppStore {
    // Navigation
    var selection: SidebarSelection = .overview {
        didSet {
            guard selection != oldValue else { return }
            lastSelection[selection.mode] = selection
            if case .repo = selection { repoTab = .code }
            path = []
            selected = nil
            search = ""
            prState = .open
            prRepo = nil
        }
    }
    /// Open, merged or closed; every pull request list starts with the open ones.
    var prState = PRState.open {
        // The detail pane should not keep showing something the new list leaves out.
        didSet { if prState != oldValue { selected = nil } }
    }
    /// The repository a pull request list is narrowed to ("owner/name"), which then shows all of its pull requests.
    var prRepo: String? {
        didSet { if prRepo != oldValue { selected = nil } }
    }
    /// The row highlighted in the list column.
    var selected: Route? {
        didSet { if selected != oldValue { path = [] } }
    }
    /// Set while a diff has the whole window, with the sidebar and list column folded away.
    var isDetailExpanded = false
    /// Drill-down on top of the selected row (or of a full-width page).
    var path: [Route] = []
    /// Back and forward through the main window.
    var navigation = NavigationHistory()
    /// The page last seen in each sidebar area.
    private(set) var lastSelection: [SidebarMode: SidebarSelection] = [.activity: .overview]
    var search = ""
    var repoTab = RepoTab.code
    @ObservationIgnored var repoLists: [String: RepoListPreferences] = [:]
    /// Repository groups the user has folded away.
    var collapsedRepos: Set<String> = []

    // Data
    private(set) var viewer: Viewer?
    private(set) var pullRequests: [PRFilter: [WorkItem]] = [:]
    private(set) var issues: [WorkItem] = []
    var openPaging: [OpenList: OpenPaging] = [:]
    private(set) var repos: [Repo] = []
    private(set) var projects: [Project] = []
    private(set) var projectsError: String?
    private(set) var runs: [WorkflowRun] = []
    private(set) var runsError: String?
    var inbox = NotificationInbox()
    var history: [HistoryKey: PRHistory] = [:]
    /// Line comments not yet sent, by pull request id.
    @ObservationIgnored var pullRequestDetails = RecentContent<String, ItemDetail>(capacity: 8)
    /// Review positions and completed detail opens for this sign-in session, keyed by pull request ID.
    @ObservationIgnored var reviewPositions: [String: ReviewPosition] = [:]
    var reviewDrafts = AppStore.loadReviewDrafts()
    /// Folders, files and branches read on repositories' Code tabs.
    var code = CodeBrowser()
    /// The ⌘K panel and what it remembers.
    var quickOpen = QuickOpenState()

    // Status
    private(set) var isSignedIn = false
    /// True until it is known whether there is a saved token, so the sign-in screen never flashes by.
    private(set) var isStarting = true
    /// Set only when finding that out takes long enough to need a screen of its own.
    private(set) var showsSplash = false
    /// Why a saved token couldn't be read, if it couldn't.
    private(set) var keychainError: String?
    private(set) var isLoading = false
    private(set) var isConnecting = false
    private(set) var lastUpdated: Date?
    var errorMessage: String?
    /// Where GitHub's rate limits stand.
    var rate = RateStatus()

    // Preferences
    var refreshInterval: Int {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "refreshInterval")
            if isSignedIn { startPolling() }
        }
    }
    var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled") }
    }

    let service = GitHubService()
    let cache = SnapshotCache()
    /// Whose snapshot is written; nil while signed out and in demo mode.
    private var cacheOwner: Data?
    /// The account shown came from disk, so the first refresh asks GitHub for it again.
    private var viewerIsRestored = false
    private(set) var isDemo = false
    private var pollingTask: Task<Void, Never>?
    private var rateTask: Task<Void, Never>?
    private var activityTask: Task<Void, Never>?
    private var knownPRs: Set<String>?
    /// When each pull request ("owner/name #1") was last announced, so two alerts never say the same thing.
    private var announcements: [String: Date] = [:]
    private var started = false
    /// Counts clicks on alerts, so a slow one cannot override a later one.
    var alertClick = 0
    /// Bumped on sign-in and sign-out so that late responses from an old session are dropped.
    private(set) var generation = 0

    init() {
        let defaults = UserDefaults.standard
        let interval = defaults.integer(forKey: "refreshInterval")
        refreshInterval = interval > 0 ? interval : 120
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        rateTask = Task { [weak self, updates = service.rateUpdates] in
            for await status in updates { self?.rate = status }
        }
    }

    var reviewRequestCount: Int { openCount(.pulls(.reviewRequested)) }

    // MARK: - Session

    func start() async {
        #if DEBUG
        // Unit tests run inside the app, which must then leave the Keychain and GitHub alone.
        if ProcessInfo.processInfo.isRunningTests { return }
        #endif
        guard !started else { return }
        started = true
        await restoreSession()
    }

    /// Looks for the saved token. Usually that is quick and the window goes straight to its content;
    /// when it isn't, the splash screen shows meanwhile.
    func restoreSession() async {
        isStarting = true
        let splash = Task { () -> ContinuousClock.Instant? in
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return nil }
            showsSplash = true
            return .now
        }
        await signInWithSavedToken()
        splash.cancel()
        // Once up, long enough to read as a screen rather than a flicker.
        if let shownAt = await splash.value {
            try? await Task.sleep(until: shownAt + .milliseconds(300), clock: .continuous)
        }
        showsSplash = false
        isStarting = false
    }

    private func signInWithSavedToken() async {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--demo") {
            loadDemo()
            return
        }
        // Shows the sign-in screen without touching the Keychain.
        if arguments.contains("--connect") { return }
        #endif
        // Off the main thread: macOS may stop to ask permission, and the window must keep drawing.
        let lookup = await Task.detached { KeychainHelper.loadToken() }.value
        guard !isSignedIn else { return }
        switch lookup {
        case .found(let stored):
            let credential = Credential(stored: stored)
            let session = generation
            let owner = SnapshotCache.owner(of: credential.cacheKey)
            let snapshot = await cache.load(owner: owner)
            // Connecting from Settings meanwhile takes precedence.
            guard session == generation, !isSignedIn else { return }
            await saveRenewals()
            await service.setCredential(credential)
            guard session == generation, !isSignedIn else { return }
            keychainError = nil
            cacheOwner = owner
            if let snapshot { restore(snapshot) }
            isSignedIn = true
            NotificationManager.requestPermission()
            startPolling()
        case .missing:
            keychainError = nil
            cache.clear()
        case .failed(let reason):
            keychainError = reason
        }
    }

    /// Validates the token against GitHub before storing it. Returns an error message on failure.
    func connect(token: String) async -> String? {
        // Tokens have no fixed length (GitHub App installation tokens run to hundreds of characters),
        // and a long one copied from a terminal can arrive wrapped over several lines.
        let token = String(token.filter { !$0.isWhitespace })
        guard !token.isEmpty else { return "Paste a token first." }
        return await connect(Credential(token))
    }

    /// The same for what browser sign-in gave.
    func connect(_ credential: Credential) async -> String? {
        isConnecting = true
        defer { isConnecting = false }
        let candidate = GitHubService()
        await candidate.setCredential(credential)
        do {
            let user = try await candidate.viewer()
            reset()
            cache.clear()
            guard KeychainHelper.saveToken(credential.stored) else { return "Could not save the token to your Keychain." }
            await saveRenewals()
            await service.setCredential(credential)
            viewer = user
            keychainError = nil
            cacheOwner = SnapshotCache.owner(of: credential.cacheKey)
            isSignedIn = true
            NotificationManager.requestPermission()
            startPolling()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func saveRenewals() async {
        await service.whenRenewed { [weak self] credential in await self?.keep(credential) }
    }

    /// On the main actor, like signing out, so a late renewal cannot bring a signed-out token back.
    private func keep(_ credential: Credential) {
        guard isSignedIn, cacheOwner == SnapshotCache.owner(of: credential.cacheKey) else { return }
        if !KeychainHelper.saveToken(credential.stored) {
            errorMessage = "Could not save the renewed sign-in to your Keychain."
        }
    }

    func signOut() {
        KeychainHelper.deleteToken()
        forgetReviewDrafts()
        reset()
        cache.clear()
        Task { await service.setToken("") }
    }

    private func reset() {
        generation += 1
        pollingTask?.cancel()
        activityTask?.cancel()
        activityTask = nil
        isSignedIn = false
        isDemo = false
        cacheOwner = nil
        viewerIsRestored = false
        viewer = nil
        pullRequests = [:]
        issues = []
        openPaging = [:]
        repos = []
        projects = []
        projectsError = nil
        runs = []
        runsError = nil
        collapsedRepos = []
        errorMessage = nil
        lastUpdated = nil
        knownPRs = nil
        announcements = [:]
        inbox = NotificationInbox()
        history = [:]
        pullRequestDetails = RecentContent(capacity: 8)
        reviewPositions = [:]
        repoLists = [:]
        reviewDrafts = AppStore.loadReviewDrafts()
        code = CodeBrowser()
        quickOpen = QuickOpenState()
        isLoading = false
        selection = .overview
        selected = nil
        path = []
        search = ""
        prRepo = nil
        lastSelection = [.activity: .overview]
        navigation = NavigationHistory()
    }

    // MARK: - Snapshot

    /// Shows what the last session read, until a refresh replaces it. Alerts still start from the first
    /// refresh, so nothing here counts as seen or new.
    func restore(_ snapshot: Snapshot) {
        viewer = snapshot.viewer
        viewerIsRestored = true
        for (filter, list) in snapshot.pullRequests { restore(list, as: .pulls(filter)) }
        if let list = snapshot.issues { restore(list, as: .issues) }
        repos = snapshot.repos
        projects = snapshot.projects
        runs = snapshot.runs
        if let kept = snapshot.inbox {
            inbox.items = kept.items
            inbox.hasOlder = kept.hasOlder
            inbox.hasMoreUnread = kept.hasMoreUnread
            inbox.fetchedAt = kept.fetchedAt
            inbox.isLoaded = true
        }
        lastUpdated = snapshot.lastUpdated
    }

    private func restore(_ list: Snapshot.List, as target: OpenList) {
        openPaging[target] = OpenPaging(total: list.total, hasMore: list.hasMore)
        setItems(list.items, for: target)
    }

    func saveSnapshot() {
        guard isSignedIn, !isDemo, let cacheOwner, let snapshot = makeSnapshot() else { return }
        cache.save(snapshot, owner: cacheOwner)
    }

    // MARK: - Refresh

    private func startPolling() {
        if activityTask == nil { activityTask = Task { await watchActivity() } }
        pollingTask?.cancel()
        pollingTask = Task {
            var tick = 0
            while !Task.isCancelled {
                // Repositories and projects change slowly, so refresh them less often.
                // A refresh cut short by a rate limit is owed in full.
                if await refresh(everything: tick % 10 == 0) { tick += 1 }
                await pause(for: TimeInterval(refreshInterval), using: [.graphql])
            }
        }
    }

    /// Waits between two background refreshes: longer while little of the allowance is left, and until
    /// GitHub's time to retry after a limit. `resources` are those the refresh can't do without.
    func pause(for interval: TimeInterval, using resources: Set<RateResource>) async {
        let last = Date.now
        while !Task.isCancelled {
            let due = await service.rateStatus().nextRefresh(after: last, every: interval, using: resources)
            let left = due.timeIntervalSinceNow
            guard left > 0 else { return }
            // In short steps, since a request made meanwhile can change the answer.
            try? await Task.sleep(for: .seconds(min(left, 5)))
        }
    }

    /// False when a rate limit stopped it.
    @discardableResult
    func refresh(everything: Bool = true) async -> Bool {
        guard isSignedIn, !isDemo, !isLoading else { return true }
        let session = generation
        isLoading = true
        defer {
            if session == generation {
                isLoading = false
                // Also after a failure partway: what did arrive is worth keeping.
                saveSnapshot()
            }
        }
        do {
            if viewer == nil || viewerIsRestored {
                let user = try await service.viewer()
                guard session == generation else { return true }
                viewer = user
                viewerIsRestored = false
            }
            guard let login = viewer?.login else { return true }

            let issuePages = pagesWanted(.issues)
            let prPages = Dictionary(uniqueKeysWithValues: PRFilter.allCases.map { ($0, pagesWanted(.pulls($0))) })
            async let prs = fetchPullRequests(login: login, pages: prPages)
            async let assigned = service.search(OpenList.issues.query(login: login), pages: issuePages)
            let (newPRs, newIssues) = try await (prs, assigned)
            guard session == generation else { return true }
            for (filter, result) in newPRs { receive(result, for: .pulls(filter), pages: prPages[filter] ?? 1) }
            receive(newIssues, for: .issues, pages: issuePages)
            notifyAboutNewPRs()
            await refreshNotifications(session: session)
            guard session == generation else { return true }
            // Repositories and runs take a while; quitting meanwhile shouldn't lose the lists and inbox.
            saveSnapshot()

            if everything {
                let newRepos = try await service.repositories()
                guard session == generation else { return true }
                repos = newRepos
                await refreshProjects(session: session)
            }
            await refreshRuns(session: session)
            guard session == generation else { return true }
            lastUpdated = .now
            errorMessage = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch is RateLimit {
            // The banner for `rate` says so, and goes away by itself.
            if session == generation { errorMessage = nil }
            return false
        } catch {
            if session == generation { errorMessage = error.localizedDescription }
        }
        return true
    }

    private func refreshProjects(session: Int) async {
        do {
            let result = try await service.projects()
            guard session == generation else { return }
            projects = result
            projectsError = nil
        } catch {
            if session == generation { projectsError = error.localizedDescription }
        }
    }

    /// GitHub has no cross-repository run list, so ask the most recently pushed repositories.
    private func refreshRuns(session: Int) async {
        let targets = repos.filter { !$0.isArchived }.prefix(20).map(\.fullName)
        guard !targets.isEmpty else { return }
        let service = service
        let results = await withTaskGroup(of: Result<[WorkflowRun], Error>.self) { group in
            for repo in targets {
                group.addTask {
                    do { return .success(try await service.runs(in: repo, limit: 8)) }
                    catch { return .failure(error) }
                }
            }
            var all: [Result<[WorkflowRun], Error>] = []
            for await result in group { all.append(result) }
            return all
        }
        guard session == generation, !Task.isCancelled else { return }
        let loaded = results.compactMap { try? $0.get() }
        let limit = results.lazy.compactMap { result -> RateLimit? in
            if case .failure(let error) = result { error as? RateLimit } else { nil }
        }.first
        if let limit {
            // Replacing the list now would drop the runs of every repository that was refused.
            runsError = limit.localizedDescription
        } else if loaded.isEmpty, case .failure(let error) = results.first {
            runsError = error.localizedDescription
        } else {
            runs = loaded.flatMap { $0 }.sorted { $0.created_at > $1.created_at }
            runsError = nil
        }
    }

    /// Keeps the list in step with a run that was just reloaded.
    func update(_ run: WorkflowRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }), runs[index] != run {
            runs[index] = run
        }
    }

    func setItems(_ items: [WorkItem], for list: OpenList) {
        switch list {
        case .pulls(let filter): pullRequests[filter] = items
        case .issues: issues = items
        }
    }

    /// Marks pull requests as already seen, so that they are not announced.
    func remember(_ items: [WorkItem], in list: OpenList) {
        guard list == .pulls(.reviewRequested) || list == .pulls(.myRepos) else { return }
        knownPRs?.formUnion(items.map(\.id))
    }

    private func fetchPullRequests(login: String, pages: [PRFilter: Int]) async throws -> [PRFilter: ItemPages] {
        let service = service
        return try await withThrowingTaskGroup(of: (PRFilter, ItemPages).self) { group in
            for filter in PRFilter.allCases {
                let query = filter.searchQuery(login: login)
                let count = pages[filter] ?? 1
                group.addTask { (filter, try await service.search(query, pages: count)) }
            }
            var result: [PRFilter: ItemPages] = [:]
            for try await (filter, items) in group { result[filter] = items }
            return result
        }
    }

    private func notifyAboutNewPRs() {
        // Only the first page of each: what "Load more" brought in is old, not new.
        let watched = [PRFilter.reviewRequested, .myRepos].flatMap { (pullRequests[$0] ?? []).prefix(50) }
        if let knownPRs, notificationsEnabled {
            var seen = knownPRs
            let fresh = watched.filter {
                $0.author != viewer?.login && seen.insert($0.id).inserted && !wasRecentlyAnnounced($0.reference)
            }
            for pr in fresh.prefix(3) {
                recordAnnouncement(pr.reference)
                let isReviewRequest = pullRequests[.reviewRequested]?.contains { $0.id == pr.id } == true
                NotificationManager.notify(newPullRequest: pr, in: isReviewRequest ? .reviewRequested : .myRepos)
            }
        }
        knownPRs = (knownPRs ?? []).union(watched.map(\.id))
    }

    func recordAnnouncement(_ reference: String) {
        announcements[reference] = .now
    }

    func wasRecentlyAnnounced(_ reference: String) -> Bool {
        announcements[reference].map { $0.timeIntervalSinceNow > -900 } ?? false
    }

    func open(_ route: Route) {
        if case .repo = route { repoTab = .code }
        path.append(route)
    }

    #if DEBUG
    private func loadDemo() {
        isDemo = true
        isSignedIn = true
        viewer = DemoData.viewer
        pullRequests = DemoData.pullRequests
        issues = DemoData.issues
        repos = DemoData.repos
        projects = DemoData.projects
        runs = DemoData.runs
        openPaging = DemoData.openPaging
        inbox.items = DemoData.notifications
        inbox.isLoaded = true
        reviewDrafts = [:]
        lastUpdated = .now
        // Shows how a used-up allowance looks.
        if ProcessInfo.processInfo.arguments.contains("--rate-limited") {
            rate.exhausted = [.graphql: .now + 12 * 60]
        }
    }
    #endif
}

#if DEBUG
extension ProcessInfo {
    /// Set by Xcode in the app that hosts a test bundle.
    nonisolated var isRunningTests: Bool { environment["XCTestConfigurationFilePath"] != nil }
}
#endif
