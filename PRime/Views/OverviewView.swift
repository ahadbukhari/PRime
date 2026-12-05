import SwiftUI

struct OverviewView: View {
    let store: AppStore

    private var greeting: String {
        guard let viewer = store.viewer else { return "Overview" }
        let name = viewer.name?.split(separator: " ").first.map(String.init) ?? viewer.login
        return "Hello, \(name)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(greeting).font(.largeTitle.bold())
                    if let updated = store.lastUpdated {
                        // At launch this can be what was saved days ago, so the day matters then.
                        Text(Calendar.current.isDateInToday(updated)
                             ? "Updated \(updated.formatted(date: .omitted, time: .shortened))"
                             : "Updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 0) {
                    stat("Review requests", store.reviewRequestCount, "eye", .blue, .pullRequests(.reviewRequested))
                    statDivider
                    stat("My open PRs", store.openCount(.pulls(.created)), "arrow.triangle.pull", .green, .pullRequests(.created))
                    statDivider
                    stat("Issues", store.openCount(.issues), "smallcircle.filled.circle", .orange, .issues)
                    statDivider
                    stat("Repositories", store.repos.count, "folder", .purple, .repositories)
                    statDivider
                    stat("Projects", store.projects.filter { !$0.isClosed }.count, "rectangle.split.3x1", .pink, .projects)
                }
                .card(padding: 6)

                itemSection("Waiting for your review", store.pullRequests[.reviewRequested] ?? [],
                            empty: "Nobody is waiting on you.")
                itemSection("Your pull requests", store.pullRequests[.created] ?? [],
                            empty: "You have no open pull requests.")

                let failures = store.runs.filter { $0.state == .failure && $0.matches(store.search) }
                if !failures.isEmpty {
                    Text("Recent failed workflows").font(.title3.bold())
                    VStack(spacing: 2) {
                        GroupedRows(groups: Array(failures.prefix(5)).groupedByRepo(\.repo), store: store) { run in
                            Button { store.open(.run(run)) } label: { RunRow(run: run) }
                                .buttonStyle(.plain)
                        }
                    }
                    .card(padding: 6)
                }

                let repos = store.repos.filter { $0.matches(store.search) }
                if !repos.isEmpty {
                    Text("Recently active repositories").font(.title3.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                        ForEach(repos.prefix(6)) { repo in
                            Button { store.open(.repo(repo)) } label: { RepoCard(repo: repo) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
    }

    private var statDivider: some View {
        Rectangle().fill(Theme.line).frame(width: 1, height: 30)
    }

    private func stat(_ title: String, _ value: Int, _ icon: String, _ color: Color,
                      _ target: SidebarSelection) -> some View {
        Button {
            store.selection = target
        } label: {
            HStack(spacing: 9) {
                IconTile(symbol: icon, color: color, size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(value)").font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func itemSection(_ title: String, _ items: [WorkItem], empty: String) -> some View {
        Text(title).font(.title3.bold())
        ItemGroup(items: Array(items.filter { $0.matches(store.search) }.prefix(5)),
                  empty: store.isLoading ? "Loading…" : store.search.isEmpty ? empty : "No matches",
                  store: store, grouped: true)
    }
}
