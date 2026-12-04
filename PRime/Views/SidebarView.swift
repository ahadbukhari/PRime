import SwiftUI

/// A standard source list, so macOS supplies the translucent material, selection and sizing.
/// The title bar above it holds the switch between areas.
struct SidebarView: View {
    let store: AppStore
    let updater: Updater
    @AppStorage("showPullRequestSection") private var showPullRequests = true
    @AppStorage("showRepositorySection") private var showRepositories = true
    @AppStorage("showWorkflowSection") private var showWorkflows = true
    @AppStorage("showProjectSection") private var showProjects = true
    @AppStorage("showClosedProjectSection") private var showClosedProjects = false
    @Environment(\.openSettings) private var openSettings

    /// The most recently pushed repositories get a link of their own.
    private static let recentLimit = 8

    private var selection: Binding<SidebarSelection?> {
        Binding(get: { store.selection }, set: { if let value = $0 { store.selection = value } })
    }

    private var mode: Binding<SidebarMode> {
        Binding(get: { store.selection.mode }, set: { store.show($0) })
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                UpdateIndicator(updater: updater)
                footer
            }
        }
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            Picker("Area", selection: mode) {
                ForEach(Array(SidebarMode.allCases.enumerated()), id: \.element) { index, mode in
                    Image(systemName: mode.symbol)
                        .accessibilityLabel(mode.rawValue)
                        .help("\(mode.rawValue) (⌘\(index + 1))")
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - Areas

    @ViewBuilder
    private var activity: some View {
        Section("Activity") {
            row("Overview", "square.grid.2x2.fill", .blue, .overview)
            row("Inbox", "tray.fill", .red, .notifications, count: store.unreadNotificationCount)
            row("Issues", "smallcircle.filled.circle.fill", .green, .issues, count: store.issues.count)
        }
        Section("Pull Requests", isExpanded: $showPullRequests) {
            ForEach(PRFilter.allCases) { filter in
                row(filter.rawValue, filter.icon, .purple, .pullRequests(filter),
                    count: store.pullRequests[filter]?.count ?? 0)
            }
        }
    }

    @ViewBuilder
    private var code: some View {
        Section("Repositories", isExpanded: $showRepositories) {
            row("All Repositories", "folder.fill", .blue, .repositories, count: store.repos.count)
            ForEach(recentRepositories) { repo in
                Label {
                    Text(repo.name).lineLimit(1)
                } icon: {
                    IconTile(letter: repo.name, color: repo.tileColor, size: 18)
                }
                .badge(repo.openPRs)
                .tag(SidebarSelection.repo(repo))
                .help(repo.openPRs > 0 ? "\(repo.fullName) · \(repo.openPRs) open pull requests" : repo.fullName)
                .contextMenu {
                    Link(destination: repo.url) { Label("Open on GitHub", systemImage: "safari") }
                    Button("Copy Clone URL", systemImage: "doc.on.doc") { Pasteboard.copy("\(repo.url.absoluteString).git") }
                }
            }
        }
        Section("Workflows", isExpanded: $showWorkflows) {
            row("All Runs", "play.circle.fill", .indigo, .workflows(.all))
            row("In Progress", "arrow.triangle.2.circlepath.circle.fill", .orange, .workflows(.active),
                count: store.runs.count { RunFilter.active.includes($0) })
            row("Failed", "xmark.circle.fill", .red, .workflows(.failed),
                count: store.runs.count { RunFilter.failed.includes($0) })
        }
    }

    /// Recently pushed repositories, plus the one on screen if it is older than those.
    private var recentRepositories: [Repo] {
        var recent = Array(store.repos.filter { !$0.isArchived }.prefix(Self.recentLimit))
        if case .repo(let current) = store.selection, !recent.contains(where: { $0.id == current.id }) {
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
            Image(systemName: symbol).foregroundStyle(color)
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
