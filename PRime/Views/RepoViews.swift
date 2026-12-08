import SwiftUI

struct RepoCard: View {
    let repo: Repo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconTile(letter: repo.name, color: repo.tileColor, size: 28)
                Text(repo.name).font(.headline).lineLimit(1)
                Spacer()
                if repo.isArchived { Pill(text: "Archived", color: .orange) }
            }
            Text(repo.owner).font(.caption).foregroundStyle(.secondary)
            Text(repo.description.isEmpty ? "No description" : repo.description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            HStack(spacing: 12) {
                if let language = repo.language {
                    HStack(spacing: 4) {
                        Circle().fill(Color(hex: repo.languageColor ?? "")).frame(width: 8, height: 8)
                        Text(language)
                    }
                }
                Label("\(repo.stars)", systemImage: "star")
                Spacer()
                Label("\(repo.openPRs)", systemImage: "arrow.triangle.pull").help("Open pull requests")
                Label("\(repo.openIssues)", systemImage: "smallcircle.filled.circle").help("Open issues")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .contentShape(.rect)
    }
}

struct RepoListPreferences {
    var pullState = PRState.open
    var issueState = PRState.open
    var pullFilters = RepoItemFilters()
    var issueFilters = RepoItemFilters()
    var pullPages = 1
    var issuePages = 1
    var offsets: [HistoryKey: CGFloat] = [:]
}

struct RepoDetailView: View {
    let repo: Repo
    @Bindable var store: AppStore

    @State private var prs = ItemPages()
    @State private var issues = ItemPages()
    @State private var prPages = 1
    @State private var issuePages = 1
    @State private var isLoadingMore = false
    /// Identifies the latest read of the lists, so a slower earlier one cannot overwrite it.
    @State private var itemsRequest = 0
    @State private var runs: [WorkflowRun] = []
    @State private var runsError: String?
    @State private var preferences: RepoListPreferences
    @State private var scroll = ScrollPosition()
    @State private var scrollOffset: CGFloat = 0
    @State private var filtersPresented = false
    @State private var filterDraft = RepoItemFilters()
    @State private var releases: [RepoRelease] = []
    @State private var releaseRevision = 0
    @State private var releasesError: String?
    @State private var showNewPullRequest = false
    @State private var showNewIssue = false
    @State private var itemsLoaded: LoadKey?
    @State private var runsLoaded: LoadKey?
    @State private var releasesLoaded: LoadKey?
    @State private var error: String?

    init(repo: Repo, store: AppStore) {
        self.repo = repo
        self.store = store
        let saved = store.repoLists[repo.id] ?? RepoListPreferences()
        _preferences = State(initialValue: saved)
        _prPages = State(initialValue: saved.pullPages)
        _issuePages = State(initialValue: saved.issuePages)
    }

    private var listKey: HistoryKey? {
        switch store.repoTab {
        case .pullRequests: HistoryKey(scope: .repo(repo.fullName), state: preferences.pullState, filters: preferences.pullFilters)
        case .issues: HistoryKey(scope: .repoIssues(repo.fullName), state: preferences.issueState, filters: preferences.issueFilters)
        default: nil
        }
    }

    private var usesOpenList: Bool {
        listKey.map { $0.state == .open && $0.filters.isEmpty } ?? false
    }

    private var visibleList: HistoryKey? {
        guard let listKey else { return nil }
        let loaded = usesOpenList ? itemsLoaded != nil : store.history[listKey]?.isLoaded == true
        return loaded ? listKey : nil
    }

    private struct LoadKey: Equatable {
        let active: Bool
        let updated: Date?
    }

    private var webURL: URL {
        switch store.repoTab {
        case .code: store.codeRoot(of: repo).webURL
        case .pullRequests: repo.url.appending(path: "pulls")
        case .issues: repo.url.appending(path: "issues")
        case .actions: repo.url.appending(path: "actions")
        case .releases: repo.url.appending(path: "releases")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: webURL) {
                Image(systemName: repo.isPrivate ? "lock.fill" : "globe")
                Text(repo.fullName)
                    .lineLimit(1)
            } actions: {
                if repo.isArchived { Pill(text: "Archived", color: .orange) }
            }
            RepoSectionBar(repo: repo, selection: store.repoTab,
                           pullCount: itemsLoaded == nil ? repo.openPRs : prs.count,
                           issueCount: itemsLoaded == nil ? repo.openIssues : issues.count) { store.repoTab = $0 }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 18) {
                        IconTile(letter: repo.name, color: repo.tileColor, size: 68)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repo.name).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                            Text(repo.description.isEmpty ? "No description" : repo.description)
                                .foregroundStyle(.secondary)
                            facts
                        }
                    }
                    content
                }
                .padding(24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGFloat.self) {
                max(0, $0.contentOffset.y + $0.contentInsets.top)
            } action: { _, offset in scrollOffset = offset }
            .onChange(of: store.repoTab) { _, _ in
                if listKey == nil { scroll.scrollTo(edge: .top) }
            }
            .task(id: visibleList) {
                guard let key = visibleList else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(y: preferences.offsets[key] ?? 0)
            }
        }
        .onChange(of: preferences.pullState) { savePreferences() }
        .onChange(of: preferences.issueState) { savePreferences() }
        .onChange(of: preferences.pullFilters) { savePreferences() }
        .onChange(of: preferences.issueFilters) { savePreferences() }
        .sheet(isPresented: $showNewPullRequest) {
            NewPullRequestSheet(initial: repo, store: store) { item in
                prs.items.insert(item, at: 0)
                prs.total += 1
                store.open(.item(item))
            }
        }
        .sheet(isPresented: $showNewIssue) {
            NewIssueSheet(initial: repo, store: store)
        }
        .task(id: LoadKey(active: usesOpenList, updated: store.lastUpdated)) {
            let key = LoadKey(active: true, updated: store.lastUpdated)
            guard usesOpenList, itemsLoaded != key else { return }
            do {
                try await loadItems()
                try Task.checkCancellation()
                itemsLoaded = key
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .task(id: LoadKey(active: store.repoTab == .actions || store.repoTab == .releases,
                          updated: store.lastUpdated)) {
            let key = LoadKey(active: true, updated: store.lastUpdated)
            guard (store.repoTab == .actions || store.repoTab == .releases), runsLoaded != key else { return }
            await loadRuns(key)
        }
        .task(id: LoadKey(active: store.repoTab == .releases, updated: store.lastUpdated)) {
            let key = LoadKey(active: true, updated: store.lastUpdated)
            guard store.repoTab == .releases, releasesLoaded != key else { return }
            await loadReleases()
        }
    }

    /// Language, stars, forks and visibility on one line, so the files start near the top.
    private var facts: some View {
        HStack(spacing: 14) {
            if let language = repo.language {
                HStack(spacing: 5) {
                    Circle().fill(Color(hex: repo.languageColor ?? "")).frame(width: 9, height: 9)
                    Text(language)
                }
            }
            Label("\(repo.stars)", systemImage: "star.fill").help("Stars")
            Label("\(repo.forks)", systemImage: "tuningfork").help("Forks")
            Label(repo.isPrivate ? "Private" : "Public", systemImage: repo.isPrivate ? "lock.fill" : "globe")
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.top, 2)
    }

    @ViewBuilder
    private var content: some View {
        switch store.repoTab {
        case .code:
            CodeFolderView(location: store.codeRoot(of: repo), store: store)
        case .pullRequests:
            HStack {
                Button("New Pull Request…", systemImage: "arrow.triangle.pull") { showNewPullRequest = true }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                    .disabled(repo.isArchived)
                Spacer()
                filterButton($preferences.pullFilters)
                Picker("State", selection: $preferences.pullState) {
                    ForEach(PRState.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if usesOpenList {
                openItems(prs, pages: $prPages, empty: "No open pull requests")
            } else if let listKey {
                searchedItems(listKey, noun: "pull requests")
            }
        case .issues:
            HStack {
                Button("New Issue…", systemImage: "plus") { showNewIssue = true }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                    .disabled(repo.isArchived)
                Spacer()
                filterButton($preferences.issueFilters)
                Picker("State", selection: $preferences.issueState) {
                    Text("Open").tag(PRState.open)
                    Text("Closed").tag(PRState.closed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if usesOpenList {
                openItems(issues, pages: $issuePages, empty: "No open issues")
            } else if let listKey {
                searchedItems(listKey, noun: "issues")
            }
        case .actions:
            RepoActionsSection(repo: repo, runs: runs, error: runsError, store: store,
                               isLoadingRuns: runsLoaded == nil && runsError == nil)
        case .releases:
            if releasesLoaded == nil && releasesError == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                ReleaseList(repo: repo, releases: releases, runs: runs, error: releasesError, store: store,
                            changed: acceptRelease, reload: loadReleases)
            }
        }
    }

    private func savePreferences() {
        store.repoLists[repo.id] = preferences
    }

    private func filterButton(_ filters: Binding<RepoItemFilters>) -> some View {
        Button(filters.wrappedValue.isEmpty ? "Filters" : "Filters Applied", systemImage: "line.3.horizontal.decrease") {
            filterDraft = filters.wrappedValue
            filtersPresented = true
        }
        .popover(isPresented: $filtersPresented) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Author", text: $filterDraft.author, prompt: Text("GitHub username"))
                TextField("Assignee", text: $filterDraft.assignee, prompt: Text("GitHub username"))
                TextField("Label", text: $filterDraft.label, prompt: Text("Exact label name"))
                HStack {
                    Button("Clear") {
                        filters.wrappedValue = RepoItemFilters()
                        filtersPresented = false
                    }
                    Spacer()
                    Button("Apply") {
                        filters.wrappedValue = filterDraft.normalized
                        filtersPresented = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(14)
            .frame(width: 285)
        }
    }

    @ViewBuilder
    private func searchedItems(_ key: HistoryKey, noun: String) -> some View {
        let entry = store.history[key]
        VStack(alignment: .leading, spacing: 8) {
            if let message = entry?.error {
                Text(message).font(.callout).foregroundStyle(.red)
            }
            if let entry, entry.isLoaded {
                itemGroup(entry.items, empty: "No matching \(noun)")
                if entry.hasMore {
                    MoreNotice(message: "\(entry.items.count) loaded.", action: store.canLoadOlder(key) ? "Load older" : nil,
                               isLoading: entry.isLoading, load: { Task { await store.loadOlder(key) } },
                               url: store.canLoadOlder(key) ? nil : webURL)
                }
            } else if entry?.error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: SearchLoad(key: key, updated: store.lastUpdated)) { await store.loadHistory(key) }
    }

    private struct SearchLoad: Equatable {
        let key: HistoryKey
        let updated: Date?
    }

    private func itemGroup(_ items: [WorkItem], empty: String) -> some View {
        ItemGroup(items: items, empty: empty, store: store, beforeOpen: {
            if let listKey { preferences.offsets[listKey] = scrollOffset }
            savePreferences()
        })
    }

    @ViewBuilder
    private func openItems(_ list: ItemPages, pages: Binding<Int>, empty: String) -> some View {
        if let error {
            Text(error).font(.callout).foregroundStyle(.red)
        }
        if itemsLoaded != nil {
            itemGroup(list.items, empty: empty)
            moreItems(list, pages: pages)
        } else if error == nil {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func moreItems(_ list: ItemPages, pages: Binding<Int>) -> some View {
        if list.hasMore {
            let canLoad = pages.wrappedValue < AppStore.openPageLimit
            MoreNotice(message: "\(list.items.count) of \(list.count) loaded.", action: canLoad ? "Load more" : nil,
                       isLoading: isLoadingMore, load: { loadMore(pages) },
                       url: canLoad ? nil : repo.url.appending(path: store.repoTab == .issues ? "issues" : "pulls"))
        }
    }

    private func loadMore(_ pages: Binding<Int>) {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        pages.wrappedValue += 1
        Task {
            do {
                try await loadItems()
                preferences.pullPages = prPages
                preferences.issuePages = issuePages
                savePreferences()
            } catch {
                pages.wrappedValue -= 1
                self.error = error.localizedDescription
            }
            isLoadingMore = false
        }
    }

    private func loadItems() async throws {
        #if DEBUG
        if store.isDemo {
            var open = ItemPages(items: (DemoData.pullRequests[.involved] ?? []).filter { $0.repo == repo.fullName })
            var raised = ItemPages(items: DemoData.issues.filter { $0.repo == repo.fullName })
            if issuePages > 1 {
                raised.items += DemoData.more(.issues).filter { $0.repo == repo.fullName }
            } else if repo.fullName == "octocat/pulse" {
                (raised.total, raised.hasMore) = (raised.items.count + 1, true)
            }
            open.total = open.items.count
            (prs, issues) = (open, raised)
            return
        }
        #endif
        itemsRequest += 1
        let request = itemsRequest
        let loaded = try await store.service.repoItems(repo, prPages: prPages, issuePages: issuePages)
        try Task.checkCancellation()
        guard request == itemsRequest else { return }
        (prs, issues) = (loaded.prs, loaded.issues)
        store.remember(prs.items + issues.items)
        error = nil
    }

    private func loadRuns(_ key: LoadKey) async {
        #if DEBUG
        if store.isDemo {
            runs = DemoData.runs.filter { $0.repo == repo.fullName }
            runsLoaded = key
            return
        }
        #endif
        do {
            let loaded = try await store.service.runs(in: repo.fullName, limit: 30)
            try Task.checkCancellation()
            runs = loaded
            runsLoaded = key
            runsError = nil
        } catch {
            if !Task.isCancelled { runsError = error.localizedDescription }
        }
    }

    private func acceptRelease(_ release: RepoRelease) {
        releaseRevision += 1
        releases.removeAll { $0.id == release.id }
        releases.insert(release, at: 0)
        releasesError = nil
    }

    private func loadReleases() async {
        let key = LoadKey(active: true, updated: store.lastUpdated)
        #if DEBUG
        if store.isDemo {
            releases = DemoData.releases(in: repo)
            releasesLoaded = key
            return
        }
        #endif
        let revision = releaseRevision
        do {
            let loaded = try await store.service.releases(in: repo.fullName)
            try Task.checkCancellation()
            guard revision == releaseRevision else { return }
            releases = loaded
            releasesLoaded = key
            releasesError = nil
        } catch {
            if !Task.isCancelled, revision == releaseRevision { releasesError = error.localizedDescription }
        }
    }
}

struct RepoSectionBar: View {
    let repo: Repo
    let selection: RepoTab
    var pullCount: Int? = nil
    var issueCount: Int? = nil
    let select: (RepoTab) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(RepoTab.allCases, id: \.self) { tab in
                    let selected = selection == tab
                    Button { select(tab) } label: {
                        HStack(spacing: 6) {
                            Label(tab.rawValue, systemImage: tab.symbol)
                            if let count = count(for: tab), count > 0 {
                                Text(count.formatted())
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .contentShape(.rect)
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().fill(Color.accentColor).frame(height: 2) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.never)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).allowsHitTesting(false) }
    }

    private func count(for tab: RepoTab) -> Int? {
        switch tab {
        case .pullRequests: pullCount ?? repo.openPRs
        case .issues: issueCount ?? repo.openIssues
        default: nil
        }
    }
}

struct NewIssueSheet: View {
    let store: AppStore
    private let initial: Repo?

    @Environment(\.dismiss) private var dismiss
    @State private var repoID: String?
    @State private var title = ""
    @State private var text = ""
    @State private var isSending = false
    @State private var error: String?

    init(initial: Repo?, store: AppStore) {
        self.initial = initial
        self.store = store
        _repoID = State(initialValue: initial?.id)
    }

    private var targets: [Repo] {
        var repos = store.repos.filter { !$0.isArchived }
        if let initial, !initial.isArchived, !repos.contains(where: { $0.id == initial.id }) {
            repos.insert(initial, at: 0)
        }
        return repos
    }
    private var repo: Repo? { targets.first { $0.id == repoID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Issue").font(.title3.bold())
            Picker("Repository", selection: $repoID) {
                Text("Choose a repository…").tag(String?.none)
                ForEach(targets) { Text($0.fullName).tag(String?.some($0.id)) }
            }
            TextField("Title", text: $title).textFieldStyle(.roundedBorder)
            TextEditor(text: $text)
                .font(.body)
                .frame(height: 180)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                if store.isDemo { Text("Disabled with demo data").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    guard let repo, !isSending else { return }
                    isSending = true
                    error = nil
                    Task {
                        defer { isSending = false }
                        do {
                            try await store.service.createIssue(in: repo, title: title, body: text)
                            dismiss()
                            await store.refresh()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                } label: {
                    LoadingLabel("Create Issue", working: "Creating Issue…", isWorking: isSending)
                }
                .buttonStyle(.borderedProminent)
                .disabled(repo == nil || title.trimmingCharacters(in: .whitespaces).isEmpty || isSending || store.isDemo)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// A bordered list of items that drill into the item detail.
struct ItemGroup: View {
    let items: [WorkItem]
    let empty: String
    let store: AppStore
    var grouped = false
    var beforeOpen: () -> Void = {}

    var body: some View {
        LazyVStack(spacing: 2) {
            if items.isEmpty {
                Text(empty)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            if grouped {
                GroupedRows(groups: items.groupedByRepo(\.repo), store: store) { row($0) }
            } else {
                ForEach(items) { row($0) }
            }
        }
        .card(padding: 6)
    }

    private func row(_ item: WorkItem) -> some View {
        Button {
            beforeOpen()
            store.open(.item(item))
        } label: {
            ItemRow(item: item, showsRepo: !grouped)
        }
            .buttonStyle(.plain)
    }
}
