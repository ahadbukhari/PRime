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

extension EnvironmentValues {
    /// Whether a list column starts at the very top of the window, beside the header.
    @Entry var listReachesTop = false
}

/// The top of a list column: its name, what is showing, and its buttons together in one glass capsule.
struct ColumnHeader<Controls: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let controls: Controls
    @Environment(\.listReachesTop) private var reachesTop

    var body: some View {
        // At the top of the window the title bar takes the clicks, so only the name goes up there.
        VStack(alignment: .leading, spacing: 0) {
            if reachesTop {
                titleText.frame(height: 52)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    if !reachesTop { titleText }
                    Text(subtitle)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) { controls.capsuleItemStyle() }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .fixedSize()
            }
            .padding(.top, reachesTop ? 0 : 10)
            .padding(.bottom, 10)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
    }

    private var titleText: some View {
        Text(title).font(.title3.bold()).lineLimit(1)
    }
}

/// "1 issue", "3 issues".
func counted(_ count: Int, _ noun: String, plural: String? = nil) -> String {
    "\(count) \(count == 1 ? noun : plural ?? noun + "s")"
}

/// Filters as capsules: the chosen one stretches to show its name, the others show only their icon.
struct FilterChips<Value: Hashable>: View {
    struct Chip {
        let value: Value
        let title: String
        let symbol: String
    }

    let label: String
    let chips: [Chip]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 7) {
            ForEach(chips, id: \.value) { chip in
                let isSelected = chip.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = chip.value }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: chip.symbol)
                        if isSelected { Text(chip.title).lineLimit(1) }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(minWidth: 48, maxWidth: isSelected ? .infinity : 48, minHeight: 34, maxHeight: 34)
                    .background(isSelected ? AnyShapeStyle(Theme.blue) : AnyShapeStyle(Color.primary.opacity(0.06)),
                                in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(chip.title)
                .accessibilityLabel(chip.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct ItemListColumn: View {
    let items: [WorkItem]
    let title: String
    /// Set for pull request lists, which can also show merged and closed ones.
    var filter: PRFilter?
    let store: AppStore
    @State private var sort = Sort.updated
    @AppStorage("groupByRepo") private var grouped = true

    enum Sort: String, CaseIterable {
        case updated = "Recently Updated"
        case repository = "Repository"
        case title = "Title"
    }

    /// Set once a pull request list is narrowed to one repository.
    private var repo: String? { filter == nil ? nil : store.prRepo }

    /// Nil while the list shows what is refreshed with everything else.
    private var historyKey: HistoryKey? {
        guard let filter else { return nil }
        if let repo { return HistoryKey(scope: .repo(repo), state: store.prState) }
        return store.prState == .open ? nil : HistoryKey(scope: .filter(filter), state: store.prState)
    }

    /// A single repository needs no group headings.
    private var isGrouped: Bool { grouped && repo == nil }

    private var past: PRHistory? { historyKey.flatMap { store.history[$0] } }

    private var source: [WorkItem] { historyKey == nil ? items : past?.items ?? [] }

    /// Set while the list shows one of those that refreshes bring.
    private var openList: OpenList? {
        guard historyKey == nil else { return nil }
        return filter.map { .pulls($0) } ?? .issues
    }

    private var isLoading: Bool {
        guard historyKey != nil else { return store.isLoading && items.isEmpty }
        return past.map { !$0.isLoaded && $0.error == nil } ?? true
    }

    private var emptyTitle: String {
        if !store.search.isEmpty { return "No matches" }
        if past?.error != nil { return "Couldn't load" }
        return switch historyKey?.state {
        case .merged: "No merged pull requests"
        case .closed: "No closed pull requests"
        case .all: "No pull requests"
        case .open: repo == nil ? "All caught up" : "No open pull requests"
        case nil: "All caught up"
        }
    }

    private var visible: [WorkItem] {
        let matches = source.filter { $0.matches(store.search) }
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

    private var firstShown: WorkItem? { isGrouped ? groups.first?.items.first : visible.first }

    private func row(_ item: WorkItem) -> some View {
        Button {
            store.selected = .item(item)
            store.path = []
        } label: {
            ItemRow(item: item, isSelected: isSelected(item), showsRepo: !isGrouped && repo == nil)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if isGrouped {
                    GroupedRows(groups: groups, store: store) { row($0) }
                } else {
                    ForEach(visible) { row($0) }
                }
                if let key = historyKey { historyFooter(key) }
                if let list = openList, !visible.isEmpty { openFooter(list) }
            }
            .padding(8)
        }
        .overlay {
            if visible.isEmpty {
                if isLoading {
                    ProgressView()
                } else {
                    // Searching covers what is loaded, so older pages stay reachable.
                    VStack(spacing: 8) {
                        EmptyState(title: emptyTitle, symbol: past?.error == nil ? "checkmark" : "exclamationmark.triangle",
                                   message: past?.error ?? "")
                            .fixedSize(horizontal: false, vertical: true)
                        if let key = historyKey { historyLimit(key) }
                        if let key = historyKey, store.canLoadOlder(key) { olderButton(key) }
                        if let list = openList { openFooter(list) }
                    }
                }
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ColumnHeader(title: repo.map { String($0.drop { $0 != "/" }.dropFirst()) } ?? title,
                             subtitle: subtitle) {
                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Sort", systemImage: "line.3.horizontal.decrease")
                    }
                    .help("Sort")
                    ListMenu(store: store) {
                        Toggle("Group by Repository", isOn: $grouped)
                            .disabled(repo != nil)
                    }
                }
                if filter != nil {
                    RepoFilterBar(listed: items, store: store)
                    stateBar
                }
            }
        }
        // Pin the first item once, so background refreshes never swap what is being read.
        .task(id: SelectionTrigger(state: store.prState, repo: repo, first: firstShown?.id)) {
            // Leaving a merged or closed list resets the filter; the list on its way out must not pick a row.
            let own: SidebarSelection = filter.map { .pullRequests($0) } ?? .issues
            guard store.selection == own else { return }
            if store.selected == nil, store.path.isEmpty, let first = firstShown { store.selected = .item(first) }
        }
        // Reloads with each refresh, so a pull request merged just now shows up.
        .task(id: HistoryTrigger(key: historyKey, updated: store.lastUpdated)) {
            if let key = historyKey { await store.loadHistory(key) }
        }
    }

    private struct SelectionTrigger: Equatable {
        let state: PRState
        let repo: String?
        let first: String?
    }

    private struct HistoryTrigger: Equatable {
        let key: HistoryKey?
        let updated: Date?
    }

    private var subtitle: String {
        let noun = filter == nil ? "issue" : "pull request"
        let state = filter == nil ? "Open" : store.prState.rawValue
        // While there is more to load, say how much of it is here.
        if let list = openList, store.openPaging[list]?.hasMore == true, store.search.isEmpty {
            return "\(state) · \(visible.count) of \(counted(store.openCount(list), noun))"
        }
        guard historyKey != nil, past?.hasMore == true else { return "\(state) · \(counted(visible.count, noun))" }
        return "\(state) · \(visible.count)+ \(noun)s"
    }

    @ViewBuilder
    private func openFooter(_ list: OpenList) -> some View {
        if let paging = store.openPaging[list], paging.hasMore {
            VStack(spacing: 4) {
                if let error = paging.error { Text(error).font(.callout).foregroundStyle(.red) }
                let loaded = "\(store.loadedItems(list).count) of \(store.openCount(list)) loaded."
                MoreNotice(message: store.search.isEmpty ? loaded : "\(loaded) Search covers only these.",
                           action: store.canLoadMore(list) ? "Load more" : nil, isLoading: paging.isLoading,
                           load: { Task { await store.loadMore(list) } },
                           url: store.canLoadMore(list) ? nil : searchURL(list))
            }
            .padding(10)
        }
    }

    /// The same list on GitHub.
    private func searchURL(_ list: OpenList) -> URL? {
        var components = URLComponents(string: "https://github.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: list.query(login: store.viewer?.login ?? "")),
                                  URLQueryItem(name: "type", value: filter == nil ? "issues" : "pullrequests")]
        return components?.url
    }

    /// Past the last page PRime asks for, say that the list goes on.
    @ViewBuilder
    private func historyLimit(_ key: HistoryKey) -> some View {
        if past?.hasMore == true && !store.canLoadOlder(key) {
            MoreNotice(message: "PRime stops loading here. Older pull requests are on GitHub.").padding(10)
        }
    }

    private var stateBar: some View {
        @Bindable var store = store
        return FilterChips(label: "State",
                           chips: PRState.allCases.map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol) },
                           selection: $store.prState)
    }

    @ViewBuilder
    private func historyFooter(_ key: HistoryKey) -> some View {
        if !visible.isEmpty {
            if let error = past?.error {
                Text(error).font(.callout).foregroundStyle(.red).padding(10)
            }
            if store.canLoadOlder(key) { olderButton(key) }
            historyLimit(key)
        }
    }

    private func olderButton(_ key: HistoryKey) -> some View {
        Button {
            Task { await store.loadOlder(key) }
        } label: {
            if store.history[key]?.isLoading == true {
                ProgressView().controlSize(.small)
            } else {
                Text("Load older")
            }
        }
        .buttonStyle(ActionStyle())
        .disabled(store.history[key]?.isLoading == true)
        .padding(.vertical, 8)
    }

    private func isSelected(_ item: WorkItem) -> Bool {
        if case .item(let selected) = store.selected { return selected.id == item.id }
        return false
    }
}

/// The "more" button at the end of a list header's capsule.
struct ListMenu<Extra: View>: View {
    let store: AppStore
    @ViewBuilder let extra: Extra

    var body: some View {
        Menu {
            extra
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                .disabled(store.isLoading)
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .help("More")
    }
}

private extension PRState {
    var symbol: String {
        switch self {
        case .open: "arrow.triangle.pull"
        case .merged: "arrow.triangle.merge"
        case .closed: "xmark.circle.fill"
        case .all: "tray.full.fill"
        }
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
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(visible) { repo in
                    Button {
                        store.repoTab = .code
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
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ColumnHeader(title: owner ?? "All Repositories",
                             subtitle: counted(visible.count, "repository", plural: "repositories")) {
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
                        Label("Filter and Sort", systemImage: "line.3.horizontal.decrease")
                    }
                    .help("Filter and sort")
                    ListMenu(store: store) {}
                }
            }
        }
        .task(id: visible.first?.id) {
            if store.selected == nil, store.path.isEmpty, let first = visible.first { store.selected = .repo(first) }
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
