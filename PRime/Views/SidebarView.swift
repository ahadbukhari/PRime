import SwiftUI

/// A standard source list, so macOS supplies the translucent material and selection.
/// The switch between areas sits at its top, where no window width can push it out of sight.
struct SidebarView: View {
    let store: AppStore
    let updater: Updater
    @AppStorage("showPullRequestSection") private var showPullRequests = true
    @AppStorage("showRepositorySection") private var showRepositories = true
    @AppStorage("showWorkflowSection") private var showWorkflows = true
    @AppStorage("showProjectSection") private var showProjects = true
    @AppStorage("showClosedProjectSection") private var showClosedProjects = false
    @AppStorage("showRepoPullRequestSection") private var showRepoPullRequests = true
    /// Full names of pinned repositories, one per line.
    @AppStorage("pinnedRepositories") private var pinned = ""
    @State private var repoFilter = ""
    @Environment(\.openSettings) private var openSettings

    private static let tileSize: CGFloat = 22

    /// The most recently pushed repositories get a link of their own.
    private static let recentLimit = 8

    private var selection: Binding<SidebarSelection?> {
        Binding(get: { store.selection }, set: { if let value = $0 { store.selection = value } })
    }

    var body: some View {
        List(selection: selection) {
            switch store.selection.mode {
            case .activity: activity
            case .code: code
            case .projects: projects
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 34)
        .safeAreaInset(edge: .top, spacing: 0) {
            AreaSwitcher(store: store)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                UpdateIndicator(updater: updater)
                footer
            }
        }
    }

    // MARK: - Areas

    @ViewBuilder
    private var activity: some View {
        Section {
            row("Overview", "square.grid.2x2.fill", .indigo, .overview)
            row("Inbox", "tray.fill", .red, .notifications, count: store.unreadNotificationCount)
            row("Issues", "smallcircle.filled.circle", .green, .issues, count: store.openCount(.issues))
        }
        Section("Pull Requests", isExpanded: $showPullRequests) {
            ForEach(PRFilter.allCases) { filter in
                row(filter.rawValue, "\(filter.icon).fill", color(filter), .pullRequests(filter),
                    count: store.openCount(.pulls(filter)))
            }
        }
        pullRequestRepositories
    }

    /// Repositories with pull requests open, so a click lists just those.
    @ViewBuilder
    private var pullRequestRepositories: some View {
        let busy = store.repos.filter { $0.openPRs > 0 && !$0.isArchived }.sorted { $0.openPRs > $1.openPRs }.prefix(8)
        if !busy.isEmpty {
            Section("By Repository", isExpanded: $showRepoPullRequests) {
                ForEach(busy) { repo in
                    Button {
                        store.selection = .pullRequests(.involved)
                        store.prRepo = repo.fullName
                    } label: {
                        HStack {
                            IconTile(letter: repo.name, color: repo.tileColor, size: Self.tileSize)
                            Text(repo.name).lineLimit(1)
                            Spacer()
                            Text("\(repo.openPRs)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isFiltered(to: repo) ? Color.accentColor.opacity(0.18) : nil)
                    .help("Pull requests in \(repo.fullName)")
                }
            }
        }
    }

    private func isFiltered(to repo: Repo) -> Bool {
        if case .pullRequests = store.selection { return store.prRepo == repo.fullName }
        return false
    }

    private func color(_ filter: PRFilter) -> Color {
        switch filter {
        case .reviewRequested: .orange
        case .created: .purple
        case .assigned: .blue
        case .myRepos: .brown
        case .involved: .teal
        }
    }

    @ViewBuilder
    private var code: some View {
        Section("Repositories", isExpanded: $showRepositories) {
            row("All Repositories", "folder.fill", .blue, .repositories, count: store.repos.count)
            filterField
            if repoFilter.isEmpty {
                ForEach(pinnedRepositories) { repoRow($0) }
                ForEach(recentRepositories) { repoRow($0) }
            } else {
                let matches = store.repos.filter { $0.fullName.localizedCaseInsensitiveContains(repoFilter) }
                ForEach(matches.prefix(25)) { repoRow($0) }
                if matches.isEmpty { Text("No match").foregroundStyle(.secondary) }
            }
        }
        Section("Workflows", isExpanded: $showWorkflows) {
            row("All Runs", "play.fill", .indigo, .workflows(.all))
            row("In Progress", "arrow.triangle.2.circlepath", .orange, .workflows(.active),
                count: store.runs.count { RunFilter.active.includes($0) })
            row("Failed", "xmark", .red, .workflows(.failed),
                count: store.runs.count { RunFilter.failed.includes($0) })
        }
    }

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find a repository", text: $repoFilter)
                .textFieldStyle(.plain)
            if !repoFilter.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { repoFilter = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 7))
        .onSubmit {
            if let first = store.repos.first(where: { $0.fullName.localizedCaseInsensitiveContains(repoFilter) }) {
                store.selection = .repo(first)
                repoFilter = ""
            }
        }
    }

    private var pinnedNames: [String] { pinned.split(separator: "\n").map(String.init) }

    private var pinnedRepositories: [Repo] {
        pinnedNames.compactMap { name in store.repos.first { $0.fullName == name } }
    }

    private func isPinned(_ repo: Repo) -> Bool { pinnedNames.contains(repo.fullName) }

    private func togglePin(_ repo: Repo) {
        var names = pinnedNames
        if let index = names.firstIndex(of: repo.fullName) { names.remove(at: index) } else { names.append(repo.fullName) }
        pinned = names.joined(separator: "\n")
    }

    /// A repository, which when open lists its own sections underneath, so that they are one click away.
    @ViewBuilder
    private func repoRow(_ repo: Repo) -> some View {
        Label {
            Text(repo.name).lineLimit(1)
        } icon: {
            IconTile(letter: repo.name, color: repo.tileColor, size: Self.tileSize)
        }
        .badge(repo.openPRs)
        .tag(SidebarSelection.repo(repo))
        .help(repo.openPRs > 0 ? "\(repo.fullName) · \(repo.openPRs) open pull requests" : repo.fullName)
        .contextMenu {
            ForEach(RepoTab.allCases, id: \.self) { tab in
                Button(tab.rawValue, systemImage: tab.symbol) { open(repo, tab) }
            }
            Divider()
            Button(isPinned(repo) ? "Unpin" : "Pin to Top", systemImage: isPinned(repo) ? "pin.slash" : "pin") { togglePin(repo) }
            Link(destination: repo.url) { Label("Open on GitHub", systemImage: "safari") }
            Button("Copy Clone URL", systemImage: "doc.on.doc") { Pasteboard.copy("\(repo.url.absoluteString).git") }
        }
        if case .repo(let current) = store.selection, current.id == repo.id {
            ForEach(RepoTab.allCases, id: \.self) { tab in
                Button { store.repoTab = tab } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tab.symbol).frame(width: 16)
                        Text(tab.rawValue)
                        Spacer()
                        if let count = count(of: tab, in: repo), count > 0 {
                            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(store.repoTab == tab ? Color.accentColor : .primary)
                    .fontWeight(store.repoTab == tab ? .semibold : .regular)
                    .padding(.leading, 28)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .selectionDisabled()
            }
        }
    }

    private func count(of tab: RepoTab, in repo: Repo) -> Int? {
        switch tab {
        case .pullRequests: repo.openPRs
        case .issues: repo.openIssues
        default: nil
        }
    }

    /// Goes to a section of a repository. The page resets its section when it changes, so this sets it after.
    private func open(_ repo: Repo, _ tab: RepoTab) {
        store.selection = .repo(repo)
        store.repoTab = tab
    }

    /// Recently pushed repositories, plus the one on screen if it is older than those.
    private var recentRepositories: [Repo] {
        var recent = Array(store.repos.filter { !$0.isArchived && !isPinned($0) }.prefix(Self.recentLimit))
        if case .repo(let current) = store.selection, !recent.contains(where: { $0.id == current.id }), !isPinned(current) {
            recent.append(current)
        }
        return recent
    }

    @ViewBuilder
    private var projects: some View {
        Section("Projects", isExpanded: $showProjects) {
            row("All Projects", "square.stack.3d.up.fill", .pink, .projects)
            ForEach(store.projects.filter { !$0.isClosed }) { projectRow($0) }
        }
        let closed = store.projects.filter(\.isClosed)
        if !closed.isEmpty {
            Section("Closed", isExpanded: $showClosedProjects) {
                ForEach(closed) { projectRow($0) }
            }
        }
    }

    private func projectRow(_ project: Project) -> some View {
        row(project.title, "rectangle.split.3x1.fill", project.isClosed ? .gray : .pink, .project(project),
            count: project.itemCount)
            .help(project.summary.isEmpty ? project.title : project.summary)
            .contextMenu {
                Link(destination: project.url) { Label("Open on GitHub", systemImage: "safari") }
                Button("Copy Link", systemImage: "link") { Pasteboard.copy(project.url.absoluteString) }
            }
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ target: SidebarSelection,
                     count: Int = 0) -> some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            IconTile(symbol: symbol, color: color, size: Self.tileSize)
        }
        .badge(count)
        .tag(target)
    }

    // MARK: - Footer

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
            Button("Settings…", systemImage: "gearshape") { openSettings() }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
            if let login = store.viewer?.login, let url = URL(string: "https://github.com/\(login)") {
                Link(destination: url) { Label("Your GitHub Profile", systemImage: "person.crop.circle") }
            }
            Divider()
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { store.signOut() }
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

/// Activity, Code and Projects as three labelled buttons.
private struct AreaSwitcher: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(SidebarMode.allCases.enumerated()), id: \.element) { index, mode in
                button(mode, shortcut: index + 1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private func button(_ mode: SidebarMode, shortcut: Int) -> some View {
        let isSelected = store.selection.mode == mode
        let unread = mode == .activity && !isSelected ? store.unreadNotificationCount : 0
        return Button {
            store.show(mode)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : mode.color)
                    .frame(height: 19)
                Text(mode.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(isSelected ? AnyShapeStyle(mode.color.gradient) : AnyShapeStyle(Color.primary.opacity(0.07)),
                        in: .rect(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if unread > 0 {
                    Circle().fill(.red).frame(width: 8, height: 8).padding(6)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(mode.rawValue) (⌘\(shortcut))")
        .accessibilityLabel(unread > 0 ? "\(mode.rawValue), \(unread) unread" : mode.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension SidebarMode {
    var color: Color {
        switch self {
        case .activity: .blue
        case .code: .purple
        case .projects: .pink
        }
    }
}

extension RepoTab {
    var symbol: String {
        switch self {
        case .code: "chevron.left.forwardslash.chevron.right"
        case .pullRequests: "arrow.triangle.pull"
        case .issues: "smallcircle.filled.circle"
        case .actions: "play.circle"
        case .releases: "tag"
        }
    }
}
