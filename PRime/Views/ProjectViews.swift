import SwiftUI

struct ProjectListView: View {
    let store: AppStore

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                ForEach(store.projects.filter { store.search.isEmpty || $0.title.localizedCaseInsensitiveContains(store.search) }) { project in
                    Button {
                        store.selection = .project(project)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                IconTile(symbol: "rectangle.split.3x1.fill", color: .pink, size: 32)
                                Text(project.title).font(.headline).lineLimit(1)
                                Spacer()
                                if project.isClosed { Pill(text: "Closed", color: .gray) }
                            }
                            Text("\(project.owner) #\(project.number)").font(.caption).foregroundStyle(.secondary)
                            Text(project.summary.isEmpty ? "No description" : project.summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2, reservesSpace: true)
                            HStack {
                                Label("\(project.itemCount) items", systemImage: "rectangle.stack")
                                Spacer()
                                Text(project.updatedAt, format: .relative(presentation: .named))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .overlay {
            if store.projects.isEmpty {
                if let error = store.projectsError {
                    ContentUnavailableView("Can't load projects", systemImage: "lock", description: Text(error))
                } else if store.isLoading {
                    ProgressView("Loading projects…")
                } else {
                    ContentUnavailableView("No projects", systemImage: "rectangle.split.3x1",
                                           description: Text("GitHub Projects you own or that belong to your organisations appear here."))
                }
            }
        }
        .background(Theme.canvas)
    }
}

struct ProjectBoardView: View {
    let project: Project
    let store: AppStore

    @State private var board: ProjectBoard?
    @State private var movingCards: Set<String> = []
    @State private var info: ProjectInfo?
    @State private var infoError: String?
    @State private var error: String?
    @AppStorage("projectTab") private var tab = Tab.board

    enum Tab: String {
        case board, overview
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: project.url) {
                Text(project.title).font(.system(size: 14, weight: .semibold))
                Text("\(project.owner) #\(project.number)").foregroundStyle(.secondary)
            } actions: {
                Picker("View", selection: $tab) {
                    Label("Board", systemImage: "rectangle.split.3x1").tag(Tab.board)
                    Label("Overview", systemImage: "doc.richtext").tag(Tab.overview)
                }
                .segmentedStyle()
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if tab == .overview {
                ProjectOverviewPage(project: project, stats: board.map { ProjectStats(board: $0) }, info: info,
                                    infoError: infoError, store: store)
            } else if let board {
                ProjectSummaryStrip(project: project, stats: ProjectStats(board: board)) { tab = .overview }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        let unassigned = cards(in: nil, board)
                        if !unassigned.isEmpty || board.columns.isEmpty {
                            column(nil, unassigned, board)
                        }
                        ForEach(board.columns) { option in
                            column(option, cards(in: option.id, board), board)
                        }
                    }
                    .padding(16)
                }
            } else if error == nil {
                ProgressView("Loading board…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .task(id: store.lastUpdated) { await load() }
        .task(id: store.lastUpdated) { await loadInfo() }
    }

    private func loadInfo() async {
        #if DEBUG
        if store.isDemo {
            info = DemoData.info(for: project)
            return
        }
        #endif
        do {
            info = try await store.service.projectInfo(for: project)
            infoError = nil
        } catch {
            if !Task.isCancelled && info == nil { infoError = error.localizedDescription }
        }
    }

    private func cards(in optionID: String?, _ board: ProjectBoard) -> [ProjectCard] {
        let known = Set(board.columns.map(\.id))
        return board.cards.filter { card in
            let column = card.statusOptionID.flatMap { known.contains($0) ? $0 : nil }
            return column == optionID && card.item.matches(store.search)
        }
    }

    private func column(_ option: StatusOption?, _ cards: [ProjectCard], _ board: ProjectBoard) -> some View {
        let color = Color(projectColor: option?.color ?? "GRAY")
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(color.gradient).frame(height: 4)
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(option?.name ?? "No Status").font(.system(size: 14, weight: .bold)).lineLimit(1)
                Spacer()
                Text("\(cards.count)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.25), in: .capsule)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(color.opacity(0.14))

            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(cards) { card in
                        Button { store.open(.item(card.item)) } label: {
                            BoardCard(item: card.item, isMoving: movingCards.contains(card.id))
                        }
                            .buttonStyle(.plain)
                            .draggable(card.id)
                            .contextMenu {
                                Menu("Move to") {
                                    ForEach(board.columns) { target in
                                        Button(target.name) { move(card.id, to: target.id) }
                                    }
                                    Button("No Status") { move(card.id, to: nil) }
                                }
                                if let url = card.item.url { Link("Open on GitHub", destination: url) }
                            }
                    }
                    if cards.isEmpty {
                        Text(store.search.isEmpty ? "Drop cards here" : "No matches")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 70)
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(color.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 290)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(color.opacity(0.06))
        .clipShape(.rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(color.opacity(0.22)))
        .contentShape(.rect)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, !movingCards.contains(id), board.cards.contains(where: { $0.id == id }) else { return false }
            move(id, to: option?.id)
            return true
        }
    }

    private func load() async {
        #if DEBUG
        if store.isDemo {
            if board == nil { board = DemoData.board(for: project) }
            store.remember(board?.cards.map(\.item) ?? [])
            return
        }
        #endif
        do {
            let loaded = try await store.service.board(for: project)
            board = loaded
            store.remember(loaded.cards.map(\.item))
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    /// Moves the card immediately and rolls back if GitHub rejects the change.
    private func move(_ cardID: String, to optionID: String?) {
        guard let current = board,
              let index = current.cards.firstIndex(where: { $0.id == cardID }),
              current.cards[index].statusOptionID != optionID else { return }
        let previous = current.cards[index].statusOptionID
        board?.cards[index].statusOptionID = optionID
        guard !store.isDemo else { return }
        movingCards.insert(cardID)
        Task {
            defer { movingCards.remove(cardID) }
            do {
                try await store.service.moveCard(cardID, in: current, to: optionID)
                error = nil
            } catch {
                if let i = board?.cards.firstIndex(where: { $0.id == cardID }) {
                    board?.cards[i].statusOptionID = previous
                }
                self.error = "Couldn't move the card: \(error.localizedDescription)"
            }
        }
    }
}

private struct BoardCard: View {
    let item: WorkItem
    let isMoving: Bool
    @State private var hovering = false

    private var accent: Color { item.repo.isEmpty ? .gray : .forRepo(item.repo) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                ItemTile(item: item, size: 24)
                Text(item.kind == .draft ? "Draft" : "\(item.repo) #\(item.number)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 3)
                Spacer(minLength: 4)
                if isMoving {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel("Moving card")
                        .help("Moving card…")
                } else {
                    CIIndicator(status: item.ciStatus).font(.system(size: 13))
                }
            }
            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            if !item.labels.isEmpty || item.isDraftPR || item.reviewStatus != .none {
                VStack(alignment: .leading, spacing: 5) {
                    if item.isDraftPR { Pill(text: "Draft", color: .gray) }
                    ReviewBadge(status: item.reviewStatus)
                    if !item.labels.isEmpty { HStack(spacing: 4) { LabelChips(labels: item.labels) } }
                }
            }
            if item.kind != .draft {
                HStack(spacing: 6) {
                    Avatar(url: item.authorAvatar, login: item.author, size: 18)
                    Text(item.author).lineLimit(1)
                    Spacer(minLength: 4)
                    if item.kind == .pullRequest {
                        Text("+\(item.additions)").foregroundStyle(.green)
                        Text("−\(item.deletions)").foregroundStyle(.red)
                    }
                    if item.commentCount > 0 {
                        Label("\(item.commentCount)", systemImage: "bubble.right").labelStyle(.titleAndIcon)
                    }
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .padding(.leading, 15)
        .padding(.trailing, 11)
        .background(Theme.surface)
        .overlay(alignment: .leading) { Rectangle().fill(accent).frame(width: 4) }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hovering ? accent.opacity(0.7) : Theme.line))
        .shadow(color: .black.opacity(hovering ? 0.14 : 0.06), radius: hovering ? 7 : 3, y: hovering ? 3 : 1)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}
