import SwiftUI

struct RootView: View {
    @Bindable var store: AppStore
    @State private var showNewIssue = false
    @AppStorage("listWidth") private var listWidth = 390.0
    @FocusState private var searchFocused: Bool

    var body: some View {
        if store.isSignedIn {
            NavigationSplitView {
                SidebarView(store: store)
                    .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
            } detail: {
                VStack(spacing: 0) {
                    page.frame(maxWidth: .infinity, maxHeight: .infinity)
                    errorBar
                }
                .background(Theme.surface)
                .navigationTitle(title)
                .toolbar { toolbar }
                .searchable(text: $store.search, placement: .toolbar, prompt: searchPrompt)
                .searchFocused($searchFocused)
                .background {
                    Button("Find") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .opacity(0)
                }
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
        return nil
    }

    private var title: String {
        switch store.selection {
        case .overview: "Overview"
        case .notifications: "Inbox"
        case .pullRequests(let filter): filter.rawValue
        case .issues: "Issues"
        case .workflows: "Workflows"
        case .repositories: "Repositories"
        case .projects: "Projects"
        case .project(let project): project.title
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
        case .projects: "Search projects"
        case .project(let project): "Search in \(project.title)"
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !store.path.isEmpty {
            ToolbarItem(placement: .navigation) {
                Button("Back", systemImage: "chevron.left") { _ = store.path.popLast() }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
            }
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
            Button("New Issue", systemImage: "square.and.pencil") { showNewIssue = true }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.repos.isEmpty)
                .help("New Issue (⌘N)")
        }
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
        case .workflows:
            split { RunListColumn(store: store) }
        case .repositories:
            split { RepoListColumn(store: store) }
        case .overview:
            fullWidth { OverviewView(store: store) }
        case .projects:
            fullWidth { ProjectListView(store: store) }
        case .project(let project):
            fullWidth { ProjectBoardView(project: project, store: store).id(project.id) }
        }
    }

    /// List column on the left, detail pane on the right.
    private func split(@ViewBuilder list: @escaping () -> some View) -> some View {
        GeometryReader { proxy in
            // Always leave the detail pane enough room to stay usable.
            let range: ClosedRange<Double> = 300...max(300, min(600, Double(proxy.size.width) - 420))
            HStack(spacing: 0) {
                list().frame(width: min(max(listWidth, range.lowerBound), range.upperBound))
                ResizeHandle(width: $listWidth, range: range)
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
        case .notification(let notification):
            NotificationDetailView(notification: notification, store: store).id(notification.id)
        }
    }

    @ViewBuilder
    private var errorBar: some View {
        if let error = store.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.callout).lineLimit(3)
                Spacer()
                Button("Dismiss") { store.errorMessage = nil }
            }
            .padding(10)
            .background(.orange.opacity(0.1))
        }
    }
}

/// A standard source list, so macOS supplies the translucent material, selection and sizing.
struct SidebarView: View {
    let store: AppStore
    @AppStorage("showPullRequestSection") private var showPullRequests = true
    @AppStorage("showProjectSection") private var showProjects = true
    @Environment(\.openSettings) private var openSettings

    private var selection: Binding<SidebarSelection?> {
        Binding(get: { store.selection }, set: { if let value = $0 { store.selection = value } })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                row("Overview", "square.grid.2x2.fill", .overview)
                row("Inbox", "tray.fill", .notifications, count: store.unreadNotificationCount)
                row("Issues", "smallcircle.filled.circle.fill", .issues, count: store.issues.count)
                row("Repositories", "folder.fill", .repositories, count: store.repos.count)
                row("Workflows", "play.circle.fill", .workflows,
                    count: store.runs.filter { $0.state.isActive }.count)
            }
            Section("Pull Requests", isExpanded: $showPullRequests) {
                ForEach(PRFilter.allCases) { filter in
                    row(filter.rawValue, filter.icon, .pullRequests(filter),
                        count: store.pullRequests[filter]?.count ?? 0)
                }
            }
            Section("Projects", isExpanded: $showProjects) {
                row("All Projects", "square.stack.3d.up.fill", .projects)
                ForEach(store.projects.filter { !$0.isClosed }) { project in
                    row(project.title, "rectangle.split.3x1.fill", .project(project))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private func row(_ title: String, _ symbol: String, _ target: SidebarSelection, count: Int = 0) -> some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            Image(systemName: symbol)
        }
        .badge(count)
        .tag(target)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            account
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var account: some View {
        Menu {
            Button("Settings…") { openSettings() }
            Button("Refresh") { Task { await store.refresh() } }
            Divider()
            Button("Sign Out", role: .destructive) { store.signOut() }
        } label: {
            HStack(spacing: 9) {
                Avatar(url: store.viewer?.avatarURL, login: store.viewer?.login ?? "?", size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(store.viewer?.name ?? store.viewer?.login ?? "Connecting…")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(store.isDemo ? "Demo data" : store.viewer.map { "@\($0.login)" } ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}
