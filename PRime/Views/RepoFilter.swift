import SwiftUI

/// Above a pull request list: choose a repository to see all of its pull requests.
struct RepoFilterBar: View {
    /// What the list holds before narrowing, which can include repositories you don't belong to.
    let listed: [WorkItem]
    let store: AppStore
    @State private var isChoosing = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isChoosing.toggle()
            } label: {
                HStack(spacing: 9) {
                    if let repo = store.prRepo {
                        IconTile(letter: String(repo.drop { $0 != "/" }.dropFirst()), color: .forRepo(repo), size: 20)
                        Text(repo).lineLimit(1).truncationMode(.middle)
                    } else {
                        IconTile(symbol: "folder.fill", color: .blue, size: 20)
                        Text("All Repositories")
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.primary.opacity(0.06), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help("Show all pull requests of one repository")
            .accessibilityLabel("Repository: \(store.prRepo ?? "All Repositories")")
            .popover(isPresented: $isChoosing, arrowEdge: .bottom) {
                RepoChooser(listed: listed, store: store) { isChoosing = false }
            }
            if store.prRepo != nil {
                Button("Show All Repositories", systemImage: "xmark") { store.prRepo = nil }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.06), in: .circle)
                    .contentShape(.circle)
                    .buttonStyle(.plain)
                    .help("Show All Repositories")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

private struct RepoChooser: View {
    let listed: [WorkItem]
    let store: AppStore
    let close: () -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    private struct Option: Identifiable {
        let name: String
        let openCount: Int?
        var id: String { name }
    }

    /// Repositories with open pull requests come first; the rest keep their most-recently-pushed order.
    private var options: [Option] {
        var seen = Set<String>()
        var all = store.repos.map { Option(name: $0.fullName, openCount: $0.openPRs) }
        seen.formUnion(all.map(\.name))
        all += listed.map(\.repo)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .map { Option(name: $0, openCount: nil) }
        let matches = all.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        return matches.filter { $0.openCount != 0 } + matches.filter { $0.openCount == 0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a repository", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit { if let first = options.first { choose(first.name) } }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    if query.isEmpty {
                        row(nil, count: nil)
                    }
                    ForEach(options) { row($0.name, count: $0.openCount) }
                    if options.isEmpty {
                        Text("No repository matches.").foregroundStyle(.secondary).padding(16)
                    }
                }
                .padding(6)
            }
            .frame(height: 320)
        }
        .frame(width: 320)
        .background(Theme.surface)
        .onAppear { searching = true }
    }

    private func row(_ name: String?, count: Int?) -> some View {
        ChooserRow(isSelected: name == store.prRepo) {
            choose(name)
        } label: {
            if let name {
                IconTile(letter: String(name.drop { $0 != "/" }.dropFirst()), color: .forRepo(name), size: 20)
                Text(name).lineLimit(1).truncationMode(.middle)
            } else {
                IconTile(symbol: "folder.fill", color: .blue, size: 20)
                Text("All Repositories")
            }
            Spacer(minLength: 6)
            if let count, count > 0 {
                Label("\(count)", systemImage: "arrow.triangle.pull")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("\(count) open pull requests")
            }
        }
    }

    private func choose(_ name: String?) {
        store.prRepo = name
        close()
    }
}

private struct ChooserRow<Content: View>: View {
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder let label: Content
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                label
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.blue)
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background(Color.primary.opacity(hovering ? 0.08 : isSelected ? 0.05 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
