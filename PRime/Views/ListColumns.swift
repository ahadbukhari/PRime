import SwiftUI

extension WorkItem {
    func matches(_ search: String) -> Bool {
        search.isEmpty || title.localizedCaseInsensitiveContains(search)
            || reference.localizedCaseInsensitiveContains(search)
            || author.localizedCaseInsensitiveContains(search)
    }
}

extension Repo {
    func matches(_ search: String) -> Bool {
        search.isEmpty || fullName.localizedCaseInsensitiveContains(search)
            || description.localizedCaseInsensitiveContains(search)
    }

    var tileColor: Color { .forRepo(fullName) }
}

/// Repository colour and initial identify where an item lives; the corner badge shows what it is.
struct ItemTile: View {
    let item: WorkItem
    var size: CGFloat = 40

    var body: some View {
        if item.repo.isEmpty {
            IconTile(symbol: item.symbol, color: .gray, size: size)
        } else {
            IconTile(letter: String(item.repo.drop { $0 != "/" }.dropFirst()), color: .forRepo(item.repo),
                     size: size, badge: .init(symbol: item.badgeSymbol, color: item.tint))
        }
    }
}

extension WorkItem {
    var badgeSymbol: String {
        switch state {
        case .merged: "arrow.triangle.merge"
        case .closed: kind == .issue ? "checkmark" : "xmark"
        case .open: kind == .pullRequest ? "arrow.triangle.pull" : "exclamationmark"
        }
    }
}

struct ItemRow: View {
    let item: WorkItem
    var isSelected = false
    /// Inside a repository group the heading already names the repository.
    var showsRepo = true

    var body: some View {
        TileRow(title: item.title,
                subtitle: item.kind == .draft ? "Draft" : showsRepo ? "\(item.repo) #\(item.number)" : "#\(item.number)",
                isSelected: isSelected, author: item.kind == .draft ? nil : (item.authorAvatar, item.author)) {
            ItemTile(item: item)
        } trailing: {
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                HStack(spacing: 6) {
                    if item.commentCount > 0 {
                        Label("\(item.commentCount)", systemImage: "bubble.right.fill").labelStyle(.titleAndIcon)
                    }
                    CIIndicator(status: item.ciStatus)
                        .background { if isSelected && item.ciStatus != .none { Circle().fill(.white) } }
                }
            }
            .fixedSize()
        }
    }
}

struct ColumnHeader<Controls: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let controls: Controls

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                controls
            }
            .padding(.horizontal, 20)
            .frame(height: 46)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

struct ItemListColumn: View {
    let items: [WorkItem]
    let title: String
    let store: AppStore
    @State private var sort = Sort.updated
    @AppStorage("groupByRepo") private var grouped = true

    enum Sort: String, CaseIterable {
        case updated = "Recently Updated"
        case repository = "Repository"
        case title = "Title"
    }

    private var visible: [WorkItem] {
        let matches = items.filter { $0.matches(store.search) }
        return switch sort {
        case .updated: matches.sorted { $0.updatedAt > $1.updatedAt }
        case .repository: matches.sorted { ($0.repo, $0.number) < ($1.repo, $1.number) }
        case .title: matches.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    private var groups: [RepoGroup<WorkItem>] {
        let groups = visible.groupedByRepo(\.repo)
        return sort == .repository ? groups.sorted { $0.repo.localizedCaseInsensitiveCompare($1.repo) == .orderedAscending } : groups
    }

    private var firstShown: WorkItem? { grouped ? groups.first?.items.first : visible.first }

    private func row(_ item: WorkItem) -> some View {
        Button {
            store.selected = .item(item)
            store.path = []
        } label: {
            ItemRow(item: item, isSelected: isSelected(item), showsRepo: !grouped)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            ColumnHeader(title: title, count: visible.count) {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Group by Repository", isOn: $grouped)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Sort")
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    if grouped {
                        GroupedRows(groups: groups, store: store) { row($0) }
                    } else {
                        ForEach(visible) { row($0) }
                    }
                }
                .padding(8)
            }
            .overlay {
                if visible.isEmpty {
                    if store.isLoading && items.isEmpty {
                        ProgressView()
                    } else {
                        EmptyState(title: store.search.isEmpty ? "All caught up" : "No matches", symbol: "checkmark")
                    }
                }
            }
        }
        // Pin the first item once, so background refreshes never swap what is being read.
        .task(id: firstShown?.id) {
            if store.selected == nil, let first = firstShown { store.selected = .item(first) }
        }
    }

    private func isSelected(_ item: WorkItem) -> Bool {
        if case .item(let selected) = store.selected { return selected.id == item.id }
        return false
    }
}

struct RepoListColumn: View {
    let store: AppStore
    @State private var owner: String?
    @State private var sort = Sort.activity

    enum Sort: String, CaseIterable {
        case activity = "Recent Activity"
        case name = "Name"
        case stars = "Stars"
        case openPRs = "Open Pull Requests"
    }

    private var visible: [Repo] {
        let matches = store.repos.filter { (owner == nil || $0.owner == owner) && $0.matches(store.search) }
        return switch sort {
        case .activity: matches
        case .name: matches.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .stars: matches.sorted { $0.stars > $1.stars }
        case .openPRs: matches.sorted { $0.openPRs > $1.openPRs }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ColumnHeader(title: owner ?? "All Repositories", count: visible.count) {
                Menu {
                    Picker("Owner", selection: $owner) {
                        Text("All Owners").tag(String?.none)
                        ForEach(Set(store.repos.map(\.owner)).sorted(), id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .pickerStyle(.inline)
                    Picker("Sort by", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Filter and sort")
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visible) { repo in
                        Button {
                            store.repoTab = .pullRequests
                            store.selected = .repo(repo)
                            store.path = []
                        } label: {
                            RepoRow(repo: repo, isSelected: isSelected(repo))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .overlay {
                if visible.isEmpty {
                    if store.isLoading && store.repos.isEmpty {
                        ProgressView("Loading repositories…")
                    } else {
                        EmptyState(title: "No repositories", symbol: "folder")
                    }
                }
            }
        }
        .task(id: visible.first?.id) {
            if store.selected == nil, let first = visible.first { store.selected = .repo(first) }
        }
    }

    private func isSelected(_ repo: Repo) -> Bool {
        if case .repo(let selected) = store.selected { return selected.id == repo.id }
        return false
    }
}

struct RepoRow: View {
    let repo: Repo
    var isSelected = false

    var body: some View {
        TileRow(title: repo.name,
                subtitle: [repo.owner, repo.language].compactMap { $0 }.joined(separator: " · "),
                isSelected: isSelected) {
            IconTile(letter: repo.name, color: repo.tileColor)
                .overlay(alignment: .bottomTrailing) {
                    if repo.isPrivate {
                        Image(systemName: "lock.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white, .gray)
                            .offset(x: 4, y: 4)
                    }
                }
        } trailing: {
            if repo.openPRs > 0 {
                Label("\(repo.openPRs)", systemImage: "arrow.triangle.pull")
            }
        }
    }
}
