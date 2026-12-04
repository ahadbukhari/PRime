import SwiftUI

/// Items belonging to one repository, kept in the order they were given.
struct RepoGroup<Item: Identifiable>: Identifiable {
    let repo: String
    var items: [Item]
    var id: String { repo }
}

extension Array where Element: Identifiable {
    /// Groups by repository; groups appear in the order their first element does.
    func groupedByRepo(_ repo: (Element) -> String) -> [RepoGroup<Element>] {
        var groups: [RepoGroup<Element>] = []
        var positions: [String: Int] = [:]
        for element in self {
            let name = repo(element)
            if let position = positions[name] {
                groups[position].items.append(element)
            } else {
                positions[name] = groups.count
                groups.append(RepoGroup(repo: name, items: [element]))
            }
        }
        return groups
    }
}

/// Collapsible heading above a repository's items.
struct RepoGroupHeader: View {
    let repo: String
    let count: Int
    let isCollapsed: Bool
    let toggle: () -> Void

    private var parts: (owner: String, name: String) {
        (String(repo.prefix { $0 != "/" }), String(repo.drop { $0 != "/" }.dropFirst()))
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                if repo.isEmpty {
                    IconTile(symbol: "square.and.pencil", color: .gray, size: 20)
                    Text("Drafts").fontWeight(.semibold)
                } else {
                    IconTile(letter: parts.name, color: .forRepo(repo), size: 20)
                    Text("\(Text(parts.owner + "/").foregroundStyle(.secondary))\(Text(parts.name).fontWeight(.semibold))")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Text("\(count)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.07), in: .capsule)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.canvas, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Repository sections with collapsible headers, for use inside a stack.
struct GroupedRows<Item: Identifiable, Row: View>: View {
    let groups: [RepoGroup<Item>]
    let store: AppStore
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ForEach(groups) { group in
            // A search always shows its matches, even in collapsed repositories.
            let collapsed = store.search.isEmpty && store.collapsedRepos.contains(group.repo)
            RepoGroupHeader(repo: group.repo, count: group.items.count, isCollapsed: collapsed) {
                store.collapsedRepos.formSymmetricDifference([group.repo])
            }
            .padding(.top, group.id == groups.first?.id ? 0 : 8)
            if !collapsed {
                ForEach(group.items) { row($0) }
            }
        }
    }
}
