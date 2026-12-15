import SwiftUI

/// Search GitHub, browsed paths, and app destinations from one keyboard-driven panel.
/// Arrows choose, return opens, ⌘return opens on GitHub and escape closes.
struct QuickOpenPanel: View {
    let store: AppStore

    private enum Remote {
        case idle
        case searching
        case waiting(until: Date)
        case found(GitHubSearchResults)
        case failed(String)
    }

    private enum Scope: String, CaseIterable {
        case all = "All"
        case gitHub = "GitHub"
        case files = "Files"
        case pages = "Go To"

        var searchesGitHub: Bool { self == .all || self == .gitHub }
    }

    private struct SearchInput: Equatable {
        let text: String
        let scope: Scope
        let attempt: Int
    }

    private struct Section: Identifiable {
        let title: String
        let results: [QuickResult]
        var id: String { title }
    }

    /// How long typing must pause before GitHub is asked.
    private static let debounce = Duration.milliseconds(450)

    @State private var query = ""
    @State private var scope = Scope.all
    @State private var chosen: QuickResult.ID?
    @State private var remote = Remote.idle
    @State private var remoteInput: SearchInput?
    /// Bumped to try a failed search again.
    @State private var attempt = 0
    /// How tall the results are, so that a short list doesn't leave a tall panel.
    @State private var resultsHeight: CGFloat = 440
    @FocusState private var focused: Bool

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var input: SearchInput {
        if text.lowercased().hasPrefix("file:") {
            return SearchInput(text: String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces),
                               scope: .files, attempt: attempt)
        }
        return SearchInput(text: text, scope: scope, attempt: attempt)
    }

    private var currentRemote: Remote { remoteInput == input ? remote : .idle }

    private var sections: [Section] {
        let input = input
        if input.scope == .files {
            let files = input.text.isEmpty ? store.quickOpen.recent.filter {
                if case .code = $0 { return true }
                return false
            } : store.quickFiles(input.text)
            return files.isEmpty ? [] : [Section(title: input.text.isEmpty ? "Recently Opened" : "Browsed Files and Folders",
                                                  results: files)]
        }
        if input.scope == .pages {
            return [
                Section(title: "Current Repository", results: store.quickRepositorySections(input.text)),
                Section(title: "Go To", results: store.quickPages(input.text))
            ].filter { !$0.results.isEmpty }
        }
        let reference = QuickReference(text, currentRepo: store.currentRepositoryName)
        let exact = reference.map(store.exactMatch)
        let local = exact.map { ($0.repos, $0.items) } ?? store.quickMatches(text)
        let repos = local.0.map { QuickResult.repo($0) }
        let items = local.1.map { QuickResult.item($0) }
        var sections: [Section]
        let recent = store.quickOpen.recent.filter {
            if scope == .gitHub, case .code = $0 { return false }
            return true
        }
        if text.isEmpty && !recent.isEmpty {
            sections = [Section(title: "Recently Opened", results: recent)]
        } else {
            sections = [
                Section(title: text.isEmpty ? "Repositories" : "Matching Repositories", results: repos),
                Section(title: text.isEmpty ? "Recently Updated" : "Pull Requests and Issues", results: items)
            ]
        }
        if scope == .all, reference?.number == nil, !text.contains("://") {
            let pages = Section(title: "Go to", results: store.quickPages(text))
            let files = Section(title: "Browsed Files and Folders", results: store.quickFiles(text))
            if text.isEmpty { sections.append(pages) }
            else { sections.insert(contentsOf: [pages, files], at: 0) }
        }
        if case .found(let found) = currentRemote {
            // What is already listed above isn't repeated.
            let shown = Set(sections.flatMap(\.results).map(\.id))
            let others = (found.repos.map { QuickResult.repo($0) } + found.items.map { QuickResult.item($0) })
                .filter { !shown.contains($0.id) }
            sections.append(Section(title: "On GitHub", results: others))
        }
        return sections.filter { !$0.results.isEmpty }
    }

    var body: some View {
        let sections = sections
        let results = sections.flatMap(\.results)
        let current = results.first { $0.id == chosen } ?? results.first

        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { close() }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                field(results: results, current: current)
                scopeBar
                Rectangle().fill(Theme.line).frame(height: 1)
                list(sections, current: current)
                Rectangle().fill(Theme.line).frame(height: 1)
                footer(current: current)
            }
            .frame(maxWidth: 640)
            .background(Theme.surface, in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
            .padding(.horizontal, 24)
            .padding(.top, 60)
            .padding(.bottom, 30)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { focused = true }
        .onChange(of: input) { chosen = nil }
        .task(id: input) { await search(input) }
    }

    private func field(results: [QuickResult], current: QuickResult?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search or go to…", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($focused)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    move(press.key == .downArrow ? 1 : -1, in: results, from: current)
                    return .handled
                }
                .onKeyPress(keys: [.return]) { press in
                    activate(current, onGitHub: press.modifiers.contains(.command))
                    return .handled
                }
                .onKeyPress(keys: [.tab]) { press in
                    cycleScope(press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .onSubmit { activate(current, onGitHub: false) }
                .onExitCommand { close() }
            if !query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") {
                    query = ""
                    focused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 17))
        .padding(.horizontal, 18)
        .frame(height: 54)
    }

    private var scopeBar: some View {
        HStack(spacing: 6) {
            ForEach(Scope.allCases, id: \.self) { option in
                let selected = input.scope == option
                Button { selectScope(option) } label: {
                    Text(option.rawValue)
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private func selectScope(_ option: Scope) {
        if text.lowercased().hasPrefix("file:") { query = input.text }
        scope = option
        focused = true
    }

    private func cycleScope(_ step: Int) {
        let options = Scope.allCases
        let index = options.firstIndex(of: input.scope) ?? 0
        selectScope(options[(index + step + options.count) % options.count])
    }

    private func list(_ sections: [Section], current: QuickResult?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        Text(section.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.results) { result in
                            Button { activate(result, onGitHub: false) } label: {
                                QuickRow(result: result, isSelected: result.id == current?.id)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(result.id == current?.id ? .isSelected : [])
                            .id(result.id)
                        }
                    }
                    status(isEmpty: sections.isEmpty)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { resultsHeight = $0 }
            }
            .frame(maxHeight: min(resultsHeight, 440))
            .onChange(of: input) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: chosen) { _, id in
                // The first row brings its heading with it.
                if let id, id != sections.first?.results.first?.id { proxy.scrollTo(id) }
                else { proxy.scrollTo("top", anchor: .top) }
            }
        }
    }

    /// Where the search of GitHub stands.
    @ViewBuilder
    private func status(isEmpty: Bool) -> some View {
        Group {
            if input.scope == .files {
                if isEmpty {
                    Text(input.text.isEmpty ? "Search files and folders you’ve browsed" : "No matching files in browsed folders")
                }
            } else if input.scope == .pages {
                if isEmpty { Text("No matching app destinations") }
            } else {
                switch currentRemote {
                case .idle:
                    if isEmpty {
                        Text(text.isEmpty ? "Nothing loaded yet" : "No loaded matches")
                    }
                    if !text.isEmpty && text.count < AppStore.shortestSearch {
                        Text("Type \(AppStore.shortestSearch) characters to search all of GitHub")
                    }
                case .searching:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Searching GitHub…")
                    }
                case .waiting(let until):
                    HStack(spacing: 4) {
                        Image(systemName: "hourglass")
                        Text("GitHub's search limit is reached. Searching again in")
                        Text(timerInterval: Date.now...max(until, .now), countsDown: true).monospacedDigit()
                    }
                case .found(let found):
                    if found.repos.isEmpty && found.items.isEmpty { Text("Nothing found on GitHub") }
                    else if isEmpty { Text("No other matches") }
                case .failed(let message):
                    HStack(spacing: 8) {
                        Text(message).foregroundStyle(.red).lineLimit(2)
                        Button("Try Again") {
                            attempt += 1
                            focused = true
                        }
                    }
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func footer(current: QuickResult?) -> some View {
        HStack(spacing: 14) {
            Text("↑↓ Select")
            Text("↹ Scope")
            Text("↩ Open")
            if current?.webURL != nil { Text("⌘↩ Open on GitHub") }
            Spacer()
            Text("esc Close")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: 30)
    }

    // MARK: - Actions

    private func move(_ step: Int, in results: [QuickResult], from current: QuickResult?) {
        guard !results.isEmpty else { return }
        let index = results.firstIndex { $0.id == current?.id } ?? 0
        // Past either end comes round to the other.
        chosen = results[(index + step + results.count) % results.count].id
    }

    private func activate(_ result: QuickResult?, onGitHub: Bool) {
        guard let result else { return }
        if onGitHub {
            guard let url = result.webURL else { return }
            NSWorkspace.shared.open(url)
            close()
        } else {
            store.jump(to: result)
        }
    }

    private func close() {
        store.quickOpen.isShown = false
    }

    /// Cancelled and started again by every change of the query, which is what debounces it.
    private func search(_ input: SearchInput) async {
        remoteInput = input
        remote = .idle
        guard input.scope.searchesGitHub else { return }
        let text = input.text
        if let reference = QuickReference(text, currentRepo: store.currentRepositoryName) {
            remote = .searching
            do {
                let local = store.exactMatch(reference)
                if local.repos.isEmpty && local.items.isEmpty { try await Task.sleep(for: Self.debounce) }
                let result = try await store.resolveQuickReference(reference)
                try Task.checkCancellation()
                remote = .found(result)
            } catch {
                if !Task.isCancelled { remote = .failed(error.localizedDescription) }
            }
            return
        }
        guard text.count >= AppStore.shortestSearch else {
            remote = .idle
            return
        }
        if let known = store.cachedSearch(text) {
            remote = .found(known)
            return
        }
        remote = .searching
        do {
            try await Task.sleep(for: Self.debounce)
            while true {
                let allowed = store.quickOpen.budget.nextAllowed()
                if allowed > .now {
                    remote = .waiting(until: allowed)
                    try await Task.sleep(for: .seconds(allowed.timeIntervalSinceNow + 0.1))
                    remote = .searching
                }
                do {
                    let results = try await store.searchGitHub(text)
                    try Task.checkCancellation()
                    remote = .found(results)
                    return
                } catch is SearchLimited {
                    // The budget now holds GitHub's time; wait for it.
                    try await Task.sleep(for: .seconds(1))
                }
            }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            if !Task.isCancelled { remote = .failed(error.localizedDescription) }
        }
    }
}

private struct QuickRow: View {
    let result: QuickResult
    let isSelected: Bool

    var body: some View {
        switch result {
        case .page(let page):
            TileRow(title: page.rawValue, subtitle: "PRime", isSelected: isSelected) {
                Image(systemName: page.symbol).frame(width: 30)
            } trailing: {
                EmptyView()
            }
        case .code(let location):
            TileRow(title: location.name,
                    subtitle: "\(location.repo.fullName) · \(location.path)", isSelected: isSelected) {
                Image(systemName: location.isDirectory ? "folder" : "doc.text").frame(width: 30)
            } trailing: {
                EmptyView()
            }
        case .repoSection(let repo, let tab):
            TileRow(title: tab.rawValue, subtitle: repo.fullName, isSelected: isSelected) {
                Image(systemName: tab.symbol).frame(width: 30)
            } trailing: {
                EmptyView()
            }
        case .repo(let repo):
            TileRow(title: repo.fullName, subtitle: repo.description.isEmpty ? "Repository" : repo.description,
                    isSelected: isSelected) {
                IconTile(letter: repo.name, color: repo.tileColor, size: 30)
            } trailing: {
                if repo.isPrivate { Image(systemName: "lock.fill").help("Private") }
            }
        case .item(let item):
            TileRow(title: item.title,
                    subtitle: "\(item.reference) · \(item.kind == .pullRequest ? "Pull request" : "Issue")",
                    isSelected: isSelected) {
                ItemTile(item: item, size: 30)
            } trailing: {
                Text(item.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
            }
        }
    }
}
