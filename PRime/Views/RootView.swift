import SwiftUI

struct RootView: View {
    @Bindable var store: AppStore
    @State private var showNewIssue = false
    @AppStorage("listWidth") private var listWidth = 390.0

    var body: some View {
        if store.isSignedIn {
            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 250)
                Rectangle().fill(Theme.line).frame(width: 1)
                VStack(spacing: 0) {
                    topBar
                    Rectangle().fill(Theme.line).frame(height: 1)
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    errorBar
                }
                .background(Theme.surface)
            }
            .ignoresSafeArea()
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

    private var searchPrompt: String {
        switch store.selection {
        case .overview: "Search in Overview"
        case .pullRequests(let filter): "Search in \(filter.rawValue)"
        case .issues: "Search issues"
        case .workflows: "Search workflow runs"
        case .repositories: "Search repositories"
        case .projects: "Search projects"
        case .project(let project): "Search in \(project.title)"
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            SearchField(prompt: searchPrompt, text: $store.search)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)

            Button {
                showNewIssue = true
            } label: {
                Label("New Issue", systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Theme.blue.gradient, in: .rect(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("n", modifiers: .command)
            .disabled(store.repos.isEmpty)

            Button {
                Task { await store.refresh() }
            } label: {
                Group {
                    if store.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 15, weight: .medium))
                    }
                }
                .frame(width: 34, height: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.isLoading)
            .help("Refresh (⌘R)")
        }
        .padding(.horizontal, 14)
        .frame(height: Theme.topBarHeight)
        .background(WindowDragArea())
    }

    @ViewBuilder
    private var page: some View {
        switch store.selection {
        case .pullRequests(let filter):
            split {
                ItemListColumn(items: store.pullRequests[filter] ?? [], title: filter.rawValue, store: store)
                    .id(filter)
            }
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

/// Lets the custom top areas move the window, since the title bar is hidden.
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(WindowDragGesture())
    }
}

struct SidebarView: View {
    let store: AppStore
    @State private var collapsed: Set<String> = []
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WindowDragArea().frame(height: Theme.topBarHeight - 8)
            accountMenu
                .padding(.horizontal, 12)
                .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row("Overview", "square.grid.2x2.fill", .purple, .overview)
                    row("Issues", "smallcircle.filled.circle.fill", .green, .issues, count: store.issues.count)
                    row("Repositories", "folder.fill", .blue, .repositories, count: store.repos.count)
                    row("Workflows", "play.circle.fill", .orange, .workflows,
                        count: store.runs.filter { $0.state.isActive }.count)

                    section("Pull Requests") {
                        ForEach(PRFilter.allCases) { filter in
                            row(filter.rawValue, filter.icon, filter.color, .pullRequests(filter),
                                count: store.pullRequests[filter]?.count ?? 0)
                        }
                    }

                    section("Projects") {
                        row("All Projects", "square.stack.3d.up.fill", .indigo, .projects)
                        ForEach(store.projects.filter { !$0.isClosed }) { project in
                            row(project.title, "rectangle.split.3x1.fill", .pink, .project(project))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            if let updated = store.lastUpdated {
                Text(store.isDemo ? "Showing demo data" : "Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
            }
        }
        .background {
            ZStack {
                Rectangle().fill(.regularMaterial)
                LinearGradient(colors: [Color(light: "BFD2EC", dark: "1F2A44"),
                                        Color(light: "CBD6EE", dark: "262744"),
                                        Color(light: "E3D1EC", dark: "33243F")],
                               startPoint: .top, endPoint: .bottom)
                .opacity(0.85)
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            Button("Settings…") { openSettings() }
            Button("Refresh") { Task { await store.refresh() } }
            Divider()
            Button("Sign Out", role: .destructive) { store.signOut() }
        } label: {
            HStack(spacing: 10) {
                Avatar(url: store.viewer?.avatarURL, login: store.viewer?.login ?? "?", size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.viewer?.name ?? store.viewer?.login ?? "Connecting…")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if let login = store.viewer?.login {
                        Text("@\(login)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        let isCollapsed = collapsed.contains(title)
        Button {
            collapsed.formSymmetricDifference([title])
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down").frame(width: 12)
                Text(title.uppercased())
                Spacer()
            }
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.primary.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        if !isCollapsed { content() }
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ target: SidebarSelection,
                     count: Int = 0) -> some View {
        let isSelected = store.selection == target
        return Button {
            if isSelected { store.path = [] } else { store.selection = target }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(color.gradient)
                    .frame(width: 22)
                Text(title).font(.system(size: 14, weight: isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(isSelected ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension PRFilter {
    var color: Color {
        switch self {
        case .reviewRequested: .orange
        case .created: .teal
        case .assigned: .red
        case .myRepos: .brown
        case .involved: .cyan
        }
    }
}
