import SwiftUI

struct RootView: View {
    @Bindable var store: AppStore
    let updater: Updater
    @State private var showNewIssue = false
    @State private var showNewPullRequest = false
    @AppStorage("listWidth") private var listWidth = 390.0
    @State private var detailWidth: CGFloat = 800
    @FocusState private var searchFocused: Bool
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var columnsBeforeExpanding = NavigationSplitViewVisibility.automatic
    /// Outlives a quit with the diff expanded, which would otherwise leave the sidebar hidden for good.
    @AppStorage("sidebarFoldedForDiff") private var sidebarFolded = false

    var body: some View {
        if store.isStarting {
            ProgressView("Restoring GitHub connection…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isSignedIn {
            NavigationSplitView(columnVisibility: $columns) {
                SidebarView(store: store, updater: updater)
                    .navigationSplitViewColumnWidth(min: 270, ideal: 280, max: 340)
            } detail: {
                VStack(spacing: 0) {
                    page.frame(maxWidth: .infinity, maxHeight: .infinity)
                    RateLimitBar(rate: store.rate)
                    errorBar
                }
                .background(Theme.surface)
                .navigationTitle(title)
                // A list column names itself, so the title bar doesn't repeat it.
                .toolbar(removing: hasListColumn ? .title : nil)
                .toolbar { toolbar }
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { detailWidth = $0 }
                .background {
                    Group {
                        Button("Find") { searchFocused = true }
                            .keyboardShortcut("f", modifiers: .command)
                        ForEach(Array(SidebarMode.allCases.enumerated()), id: \.element) { index, mode in
                            Button(mode.rawValue) { store.show(mode) }
                                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        }
                    }
                    .opacity(0)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityHidden(store.quickOpen.isShown)
            .overlay {
                if store.quickOpen.isShown { QuickOpenPanel(store: store) }
            }
            .onChange(of: store.location) { old, new in
                store.navigation.record(from: old, to: new)
                store.recordQuickVisit()
                store.saveWorkspace()
            }
            .onChange(of: store.code.refs) { store.saveWorkspace() }
            .onChange(of: store.isDetailExpanded) { _, expanded in
                if expanded {
                    (columnsBeforeExpanding, sidebarFolded) = (columns, !(columns == .detailOnly))
                    withAnimation { columns = .detailOnly }
                } else {
                    sidebarFolded = false
                    withAnimation { columns = columnsBeforeExpanding == .detailOnly ? .detailOnly : .all }
                }
            }
            .task {
                guard sidebarFolded, !store.isDetailExpanded else { return }
                (columns, sidebarFolded) = (.all, false)
            }
            .sheet(isPresented: $showNewPullRequest) {
                NewPullRequestSheet(initial: currentRepo, store: store) { store.open(.item($0)) }
            }
            .sheet(isPresented: $showNewIssue) {
                NewIssueSheet(initial: currentRepo, store: store)
            }
        } else {
            ConnectView(store: store)
        }
    }

    private var currentRepo: Repo? {
        if case .repo(let repo) = store.path.last ?? store.selected { return repo }
        if case .code(let location) = store.path.last { return location.repo }
        if case .repo(let repo) = store.selection { return repo }
        return nil
    }

    private var title: String {
        switch store.selection {
        case .overview: "Overview"
        case .notifications: "Inbox"
        case .pullRequests(let filter): filter.rawValue
        case .issues: "Issues"
        case .workflows(let filter): filter == .all ? "Workflows" : "\(filter.rawValue) Workflows"
        case .repositories: "Repositories"
        case .repo(let repo): repo.name
        case .projects: "Projects"
        case .project(let project): project.title
        }
    }

    private var hasListColumn: Bool {
        switch store.selection {
        case .pullRequests, .notifications, .issues, .workflows, .repositories: true
        case .overview, .repo, .projects, .project: false
        }
    }

    private var searchPrompt: String {
        switch store.selection {
        case .overview: "Search in Overview"
        case .notifications: "Search notifications"
        case .pullRequests(let filter): "Search in \(filter.rawValue)"
        case .issues: "Search issues"
        case .workflows: "Search workflow runs"
        case .repositories: "Search repositories"
        case .repo(let repo): "Search in \(repo.name)"
        case .projects: "Search projects"
        case .project(let project): "Search in \(project.title)"
        }
    }

    /// The list column reaches the top of the window, leaving the header to the detail pane. With the
    /// sidebar hidden, the window and sidebar buttons need that corner, so the list stays below them.
    private var listReachesTop: Bool { hasListColumn && columns != .detailOnly }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Without a title to push them, this keeps the header's contents over the detail pane.
        if hasListColumn { ToolbarSpacer(.flexible) }
        ToolbarItemGroup(placement: listReachesTop ? .primaryAction : .navigation) {
            Button("Back", systemImage: "chevron.left") { store.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!store.canGoBack)
                .help("Back (⌘[)")
            Button("Forward", systemImage: "chevron.right") { store.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!store.canGoForward)
                .help("Forward (⌘])")
        }
        if listReachesTop { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItem(placement: .primaryAction) {
            Button("Search and Navigate", systemImage: "magnifyingglass") { store.toggleQuickOpen() }
                .help("Search and navigate (⌘P)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await store.refresh() }
            } label: {
                if store.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.isLoading)
            .help("Refresh (⌘R)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("New Pull Request", systemImage: "arrow.triangle.pull") { showNewPullRequest = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(store.repos.isEmpty)
                .help("New Pull Request (⇧⌘N)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("New Issue", systemImage: "square.and.pencil") { showNewIssue = true }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.repos.isEmpty)
                .help("New Issue (⌘N)")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            SearchField(text: $store.search, prompt: searchPrompt, isFocused: $searchFocused)
                // Always open: it takes what the title and buttons leave, within sensible limits.
                .frame(width: searchWidth)
                // The toolbar keeps an item's first size, so a new width needs a new item.
                .id(searchWidth)
        }
    }

    private var searchWidth: Double {
        guard listReachesTop, !store.isDetailExpanded else { return min(max(detailWidth - 520, 200), 440) }
        // Only the detail pane's share of the header is free.
        let pane = detailWidth - listColumnWidth(in: detailWidth)
        return min(max(pane - 300, 130), 440)
    }

    /// Always leave the detail pane enough room to stay usable.
    private func listRange(in width: Double) -> ClosedRange<Double> {
        300...max(300, min(600, width - 420))
    }

    private func listColumnWidth(in width: Double) -> Double {
        let range = listRange(in: width)
        return min(max(listWidth, range.lowerBound), range.upperBound)
    }

    @ViewBuilder
    private var page: some View {
        switch store.selection {
        case .pullRequests(let filter):
            split {
                ItemListColumn(items: store.pullRequests[filter] ?? [], title: filter.rawValue, filter: filter, store: store)
                    .id(filter)
            }
        case .notifications:
            split { NotificationListColumn(store: store) }
        case .issues:
            split { ItemListColumn(items: store.issues, title: "Issues", store: store) }
        case .workflows(let filter):
            split { RunListColumn(store: store, filter: filter).id(filter) }
        case .repositories:
            split { RepoListColumn(store: store) }
        case .overview:
            fullWidth { OverviewView(store: store) }
        case .repo(let repo):
            fullWidth { RepoDetailView(repo: repo, store: store).id(repo.id) }
        case .projects:
            fullWidth { ProjectListView(store: store) }
        case .project(let project):
            fullWidth { ProjectBoardView(project: project, store: store).id(project.id) }
        }
    }

    /// List column on the left, detail pane on the right.
    private func split(@ViewBuilder list: @escaping () -> some View) -> some View {
        GeometryReader { proxy in
            let range = listRange(in: proxy.size.width)
            let expanded = store.isDetailExpanded
            HStack(spacing: 0) {
                // Folded to nothing rather than removed, so the list keeps its place.
                list()
                    .environment(\.listReachesTop, listReachesTop)
                    .frame(width: expanded ? 0 : listColumnWidth(in: proxy.size.width))
                    .clipped()
                    .ignoresSafeArea(.container, edges: listReachesTop ? .top : [])
                    .disabled(expanded)
                    .accessibilityHidden(expanded)
                if !expanded {
                    ResizeHandle(width: $listWidth, range: range)
                        .ignoresSafeArea(.container, edges: listReachesTop ? .top : [])
                }
                Group {
                    if let route = store.path.last ?? store.selected {
                        destination(route)
                    } else {
                        EmptyState(title: "Nothing selected", symbol: "sidebar.left")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func fullWidth(@ViewBuilder root: () -> some View) -> some View {
        if let route = store.path.last {
            destination(route)
        } else {
            root()
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .item(let item): ItemDetailView(item: item, store: store).id(item.id)
        case .repo(let repo): RepoDetailView(repo: repo, store: store).id(repo.id)
        case .run(let run): RunDetailView(run: run, store: store).id(run.id)
        case .code(let location): CodeBrowserView(location: location, store: store).id(location)
        case .notification(let notification):
            NotificationDetailView(notification: notification, store: store).id(notification.id)
        }
    }

    @ViewBuilder
    private var errorBar: some View {
        if let error = store.connectionNotice ?? store.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.callout).lineLimit(3)
                Spacer()
                Button("Dismiss") {
                    if store.connectionNotice != nil { store.dismissConnectionNotice() }
                    else { store.errorMessage = nil }
                }
            }
            .padding(10)
            .background(.orange.opacity(0.1))
        }
    }
}

/// Says that GitHub has asked to wait and until when. Goes away by itself at that time.
private struct RateLimitBar: View {
    let rate: RateStatus

    var body: some View {
        if let limit = rate.limit() {
            TimelineView(.explicit([.now, limit.until])) { context in
                if limit.until > context.date {
                    HStack(spacing: 8) {
                        Image(systemName: "hourglass").foregroundStyle(.orange)
                        Text("\(limit.reason) PRime will try again \(RateLimit.when(limit.until)).")
                            .font(.callout)
                            .lineLimit(3)
                        Spacer()
                    }
                    .padding(10)
                    .background(.orange.opacity(0.1))
                    .accessibilityElement(children: .combine)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
