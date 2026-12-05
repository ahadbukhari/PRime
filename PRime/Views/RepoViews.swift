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
    @State private var readme: String?
    @State private var runs: [WorkflowRun] = []
    @State private var runsError: String?
    @State private var releases: [RepoRelease] = []
    @State private var releasesError: String?
    @State private var showDispatch = false
    @State private var showNewPullRequest = false
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: repo.url) {
                Image(systemName: repo.isPrivate ? "lock.fill" : "globe")
                Text(repo.owner)
            } actions: {
                if repo.isArchived { Pill(text: "Archived", color: .orange) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 18) {
                        IconTile(letter: repo.name, color: repo.tileColor, size: 68)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repo.name).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                            Text(repo.description.isEmpty ? "No description" : repo.description)
                                .foregroundStyle(.secondary)
                        }
                    }
                    FieldGroup {
                        Field(label: "default branch") {
                            Text(repo.defaultBranch ?? "—").font(.system(size: 13, design: .monospaced))
                        }
                        Field(label: "details") {
                            HStack(spacing: 18) {
                                if let language = repo.language {
                                    HStack(spacing: 6) {
                                        Circle().fill(Color(hex: repo.languageColor ?? "")).frame(width: 9, height: 9)
                                        Text(language)
                                    }
                                }
                                Label("\(repo.stars)", systemImage: "star.fill")
                                Label("\(repo.forks)", systemImage: "tuningfork")
                                Text(repo.isPrivate ? "Private" : "Public").foregroundStyle(.secondary)
                            }
                        }
                        Field(label: "website") {
                            Link(repo.url.absoluteString, destination: repo.url)
                        }
                    }
                    Picker("Section", selection: $store.repoTab) {
                        Text("PRs (\(prs.count))").tag(RepoTab.pullRequests)
                        Text("Issues (\(issues.count))").tag(RepoTab.issues)
                        Text("Actions (\(runs.count))").tag(RepoTab.actions)
                        Text("Releases (\(releases.count))").tag(RepoTab.releases)
                        Text("README").tag(RepoTab.readme)
                    }
                    .segmentedStyle(fill: true)
                    .frame(maxWidth: 560)
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                    content
                }
                .padding(24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showDispatch) {
            DispatchSheet(repo: repo.fullName, branch: repo.defaultBranch ?? "main", store: store)
        }
        .sheet(isPresented: $showNewPullRequest) {
            NewPullRequestSheet(initial: repo, store: store) { item in
                prs.items.insert(item, at: 0)
                prs.total += 1
                store.open(.item(item))
            }
        }
        .task(id: store.lastUpdated) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            switch store.repoTab {
            case .pullRequests:
                Button("New Pull Request…", systemImage: "arrow.triangle.pull") { showNewPullRequest = true }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                    .disabled(repo.isArchived)
                itemGroup(prs.items, empty: "No open pull requests")
                moreItems(prs, pages: $prPages)
            case .issues:
                itemGroup(issues.items, empty: "No open issues")
                moreItems(issues, pages: $issuePages)
            case .actions:
                Button("Run Workflow…", systemImage: "play.fill") { showDispatch = true }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                    .disabled(store.isDemo || repo.isArchived)
                if let runsError { Text(runsError).font(.callout).foregroundStyle(.red) }
                VStack(spacing: 2) {
                    if runs.isEmpty {
                        Text("No workflow runs")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    ForEach(runs) { run in
                        Button { store.open(.run(run)) } label: { RunRow(run: run) }
                            .buttonStyle(.plain)
                    }
                }
                .card(padding: 6)
            case .releases:
                ReleaseList(repo: repo, releases: releases, runs: runs, error: releasesError, store: store,
                            reload: loadReleases)
            case .readme:
                if let readme {
                    MarkdownView(text: readme)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(padding: 20)
                } else {
                    Text("No README").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func itemGroup(_ items: [WorkItem], empty: String) -> some View {
        ItemGroup(items: items, empty: empty, store: store)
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
        guard request == itemsRequest else { return }
        (prs, issues) = (loaded.prs, loaded.issues)
        error = nil
    }

    private func load() async {
        #if DEBUG
        if store.isDemo {
            try? await loadItems()
            runs = DemoData.runs.filter { $0.repo == repo.fullName }
            releases = DemoData.releases(in: repo)
            readme = "# \(repo.name)\n\n\(repo.description)\n\n## Getting started\n- Clone the repository\n- Open it in Xcode"
            isLoading = false
            return
        }
        #endif
        do {
            async let text = store.service.readme(repo)
            try await loadItems()
            // A README failure should not hide the pull requests and issues.
            readme = (try? await text) ?? readme
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        isLoading = false
        await loadReleases()
        do {
            runs = try await store.service.runs(in: repo.fullName, limit: 30)
            runsError = nil
        } catch {
            if !Task.isCancelled { runsError = error.localizedDescription }
        }
    }

    private func loadReleases() async {
        guard !store.isDemo else { return }
        do {
            releases = try await store.service.releases(in: repo.fullName)
            releasesError = nil
        } catch {
            if !Task.isCancelled { releasesError = error.localizedDescription }
        }
    }
}

struct NewIssueSheet: View {
    let store: AppStore

    @Environment(\.dismiss) private var dismiss
    @State private var repoID: String?
    @State private var title = ""
    @State private var text = ""
    @State private var isSending = false
    @State private var error: String?

    init(initial: Repo?, store: AppStore) {
        self.store = store
        _repoID = State(initialValue: initial?.id)
    }

    private var targets: [Repo] { store.repos.filter { !$0.isArchived } }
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
                Button("Create Issue") {
                    guard let repo else { return }
                    isSending = true
                    Task {
                        do {
                            try await store.service.createIssue(in: repo, title: title, body: text)
                            dismiss()
                            await store.refresh()
                        } catch {
                            self.error = error.localizedDescription
                            isSending = false
                        }
                    }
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

    var body: some View {
        VStack(spacing: 2) {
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
        Button { store.open(.item(item)) } label: { ItemRow(item: item, showsRepo: !grouped) }
            .buttonStyle(.plain)
    }
}
