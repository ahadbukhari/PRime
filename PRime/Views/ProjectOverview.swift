import SwiftUI

/// What a board adds up to.
struct ProjectStats {
    struct Slice: Identifiable {
        let id: String
        let name: String
        let color: Color
        let count: Int
    }

    let slices: [Slice]
    let total: Int
    let pullRequests: Int
    let issues: Int
    let drafts: Int
    let contributors: [Person]
    let repositories: [String]
    let recent: [WorkItem]

    init(board: ProjectBoard) {
        let known = Set(board.columns.map(\.id))
        var slices = board.columns.map { option in
            Slice(id: option.id, name: option.name, color: Color(projectColor: option.color),
                  count: board.cards.count { $0.statusOptionID == option.id })
        }
        let unassigned = board.cards.count { card in card.statusOptionID.map { !known.contains($0) } ?? true }
        if unassigned > 0 {
            slices.append(Slice(id: "none", name: "No Status", color: .gray.opacity(0.5), count: unassigned))
        }
        self.slices = slices
        total = board.cards.count
        let items = board.cards.map(\.item)
        pullRequests = items.count { $0.kind == .pullRequest }
        issues = items.count { $0.kind == .issue }
        drafts = items.count { $0.kind == .draft }
        var seen = Set<String>()
        contributors = items.compactMap { item in
            item.kind != .draft && seen.insert(item.author).inserted
                ? Person(login: item.author, avatar: item.authorAvatar) : nil
        }
        repositories = Set(items.map(\.repo).filter { !$0.isEmpty }).sorted()
        recent = Array(items.filter { $0.kind != .draft }.sorted { $0.updatedAt > $1.updatedAt }.prefix(5))
    }
}

/// A single bar split by status.
struct StatusBar: View {
    let slices: [ProjectStats.Slice]
    let total: Int

    var body: some View {
        GeometryReader { proxy in
            let shown = slices.filter { $0.count > 0 }
            let space = proxy.size.width - CGFloat(max(shown.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(shown) { slice in
                    Rectangle()
                        .fill(slice.color.gradient)
                        .frame(width: max(space * CGFloat(slice.count) / CGFloat(max(total, 1)), 0))
                        .help("\(slice.name): \(slice.count)")
                }
            }
        }
        .frame(height: 8)
        .background(Color.primary.opacity(0.07))
        .clipShape(.capsule)
        .accessibilityElement()
        .accessibilityLabel(slices.map { "\($0.name): \($0.count)" }.joined(separator: ", "))
    }
}

/// The strip above the board: what the project is for and how far along it is.
struct ProjectSummaryStrip: View {
    let project: Project
    let stats: ProjectStats
    let showOverview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(project.summary.isEmpty ? "No short description" : project.summary)
                    .font(.callout)
                    .foregroundStyle(project.summary.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Read more", action: showOverview).buttonStyle(.link)
            }
            StatusBar(slices: stats.slices, total: stats.total)
            HStack(spacing: 14) {
                ForEach(stats.slices) { slice in
                    HStack(spacing: 5) {
                        Circle().fill(slice.color).frame(width: 8, height: 8)
                        Text("\(slice.name) \(slice.count)")
                    }
                }
                Spacer(minLength: 0)
                Text("\(stats.total) item\(stats.total == 1 ? "" : "s")")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// The project's full description page.
struct ProjectOverviewPage: View {
    let project: Project
    let stats: ProjectStats?
    let info: ProjectInfo?
    let infoError: String?
    let store: AppStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                description
                if let stats, stats.total > 0 { progress(stats) }
                facts
                if let stats, !stats.recent.isEmpty {
                    section("Recently updated", "clock.arrow.circlepath")
                    ItemGroup(items: stats.recent, empty: "", store: store)
                }
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            IconTile(symbol: "rectangle.split.3x1.fill", color: .pink, size: 68)
            VStack(alignment: .leading, spacing: 6) {
                Text(project.title).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                Text(project.summary.isEmpty ? "No short description" : project.summary)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Pill(text: project.isClosed ? "Closed" : "Open", color: project.isClosed ? .gray : .green)
                    if let isPublic = info?.isPublic {
                        Pill(text: isPublic ? "Public" : "Private", icon: isPublic ? "globe" : "lock.fill", color: .blue)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var description: some View {
        section("Description", "doc.richtext")
        Group {
            if let info {
                if info.readme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("This project has no README yet. Add goals, links and how you work, and it shows up here.")
                            .foregroundStyle(.secondary)
                        Link(destination: project.url) { Label("Edit on GitHub", systemImage: "square.and.pencil") }
                    }
                } else {
                    MarkdownView(text: info.readme)
                }
            } else if let infoError {
                Text(infoError).foregroundStyle(.red)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20)
    }

    @ViewBuilder
    private func progress(_ stats: ProjectStats) -> some View {
        section("Progress", "chart.bar.fill")
        VStack(alignment: .leading, spacing: 14) {
            StatusBar(slices: stats.slices, total: stats.total)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(stats.slices) { slice in
                    GridRow {
                        HStack(spacing: 7) {
                            Circle().fill(slice.color).frame(width: 9, height: 9)
                            Text(slice.name)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(slice.count)").gridColumnAlignment(.trailing)
                        Text(Double(slice.count) / Double(stats.total), format: .percent.precision(.fractionLength(0)))
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            .monospacedDigit()
            Divider()
            HStack(spacing: 18) {
                Label("\(stats.pullRequests) pull requests", systemImage: "arrow.triangle.pull")
                Label("\(stats.issues) issues", systemImage: "smallcircle.filled.circle")
                Label("\(stats.drafts) drafts", systemImage: "square.and.pencil")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .card(padding: 18)
    }

    private var repositories: [String] {
        Set((info?.repositories ?? []) + (stats?.repositories ?? [])).sorted()
    }

    @ViewBuilder
    private var facts: some View {
        section("About", "info.circle")
        FieldGroup {
            Field(label: "owner") { Text("\(project.owner) · project #\(project.number)").textSelection(.enabled) }
            if let creator = info?.creator {
                Field(label: "created by") {
                    HStack(spacing: 8) {
                        Avatar(url: creator.avatar, login: creator.login, size: 20)
                        Text(creator.login)
                    }
                }
            }
            Field(label: "dates") {
                HStack(spacing: 18) {
                    if let created = info?.createdAt {
                        Text("Created \(created.formatted(date: .abbreviated, time: .omitted))")
                    }
                    Text("Updated \(project.updatedAt.formatted(.relative(presentation: .named)))")
                        .foregroundStyle(.secondary)
                }
            }
            if let people = stats?.contributors, !people.isEmpty {
                Field(label: "contributors") { PeopleRow(people: people) }
            }
            if !repositories.isEmpty {
                Field(label: "repositories") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(repositories, id: \.self) { repository($0) }
                    }
                }
            }
            Field(label: "website") { Link(project.url.absoluteString, destination: project.url) }
        }
    }

    @ViewBuilder
    private func repository(_ name: String) -> some View {
        let label = HStack(spacing: 8) {
            IconTile(letter: String(name.drop { $0 != "/" }.dropFirst()), color: .forRepo(name), size: 20)
            Text(name)
        }
        if let repo = store.repos.first(where: { $0.fullName == name }) {
            Button { store.open(.repo(repo)) } label: {
                HStack {
                    label
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    private func section(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.title3.bold())
    }
}
