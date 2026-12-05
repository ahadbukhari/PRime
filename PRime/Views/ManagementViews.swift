import SwiftUI

/// What editing the reviewers, assignees and labels of a pull request needs.
struct ListEditing {
    let item: WorkItem
    let store: AppStore
    /// False while another action runs, and with demo data.
    let canSend: Bool
    let apply: (ManagedList, ListChange) -> Void
}

/// The pencil beside a list, opening its chooser.
struct ListEditButton: View {
    let list: ManagedList
    let detail: ItemDetail
    let editing: ListEditing
    @State private var isChoosing = false

    private var title: String { "Edit \(list.rawValue)" }

    /// What is on the list now.
    private var current: [ListChoice] {
        switch list {
        case .reviewers:
            detail.reviewers.filter { $0.state == "REQUESTED" }.map(choice)
        case .assignees:
            detail.assignees.map { ListChoice(id: $0.login, title: $0.login, avatar: $0.avatar) }
        case .labels:
            detail.item.labels.map { ListChoice(id: $0.name, title: $0.name, color: $0.color) }
        }
    }

    /// Offered first although not on the list: those who reviewed already, to ask them again.
    private var suggested: [ListChoice] {
        guard list == .reviewers else { return [] }
        return detail.reviewers.filter { $0.state != "REQUESTED" && $0.person.login != editing.item.author }.map(choice)
    }

    private func choice(_ reviewer: Reviewer) -> ListChoice {
        ListChoice(id: reviewer.requestID, title: reviewer.person.login, avatar: reviewer.person.avatar)
    }

    var body: some View {
        Button(title, systemImage: "pencil") { isChoosing.toggle() }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .contentShape(.rect)
            .help(title)
            .popover(isPresented: $isChoosing, arrowEdge: .leading) {
                ListChooser(list: list, current: current, suggested: suggested, editing: editing) { isChoosing = false }
            }
    }
}

/// Tick and untick, then send the difference in one go.
private struct ListChooser: View {
    let list: ManagedList
    let current: [ListChoice]
    let suggested: [ListChoice]
    let editing: ListEditing
    let close: () -> Void

    @State private var selected: Set<String>
    /// Everything ticked at some point, so that it stays listed whatever is searched for.
    @State private var picked: [ListChoice] = []
    @State private var found: [ListChoice] = []
    @State private var query = ""
    @State private var isLoading = true
    @State private var error: String?
    @FocusState private var searching: Bool

    init(list: ManagedList, current: [ListChoice], suggested: [ListChoice], editing: ListEditing,
         close: @escaping () -> Void) {
        self.list = list
        self.current = current
        self.suggested = suggested
        self.editing = editing
        self.close = close
        _selected = State(initialValue: Set(current.map(\.id)))
    }

    private var options: [ListChoice] {
        let pinned = (current + suggested + picked).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
        }
        var seen = Set<String>()
        return (pinned + found).filter { seen.insert($0.id).inserted }
    }

    private var change: ListChange {
        let before = Set(current.map(\.id))
        return ListChange(added: selected.subtracting(before).sorted(), removed: before.subtracting(selected).sorted())
    }

    private var prompt: String {
        switch list {
        case .reviewers: "Find a person or team"
        case .assignees: "Find a person"
        case .labels: "Find a label"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                if isLoading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(10)
                    }
                    ForEach(options) { row($0) }
                    if options.isEmpty && !isLoading && error == nil {
                        Text("Nothing matches.").foregroundStyle(.secondary).padding(16)
                    }
                }
                .padding(6)
            }
            .frame(height: 260)
            Divider()
            HStack(spacing: 10) {
                if editing.store.isDemo {
                    Text("Disabled with demo data").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply") {
                    editing.apply(list, change)
                    close()
                }
                .buttonStyle(ActionStyle(prominent: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(change.isEmpty || !editing.canSend)
                .help("Apply (⌘↩)")
            }
            .padding(10)
        }
        .frame(width: 320)
        .background(Theme.surface)
        .onAppear { searching = true }
        .task(id: query) { await search() }
    }

    private func row(_ choice: ListChoice) -> some View {
        ChooserRow(isSelected: selected.contains(choice.id)) {
            if selected.remove(choice.id) == nil {
                selected.insert(choice.id)
                picked.append(choice)
            }
        } label: {
            if let color = choice.color {
                Circle().fill(Color(hex: color)).frame(width: 10, height: 10).frame(width: 20)
            } else if choice.isTeam {
                IconTile(symbol: "person.2.fill", color: .indigo, size: 20)
            } else {
                Avatar(url: choice.avatar, login: choice.title, size: 20)
            }
            Text(choice.title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
        }
    }

    private func search() async {
        isLoading = true
        // Waits for a pause in typing before asking GitHub.
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled else { return }
        #if DEBUG
        if editing.store.isDemo {
            found = DemoData.choices(for: list, matching: query)
            isLoading = false
            return
        }
        #endif
        do {
            let result = try await editing.store.service.choices(for: list, of: editing.item, matching: query)
            guard !Task.isCancelled else { return }
            found = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            found = []
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}
