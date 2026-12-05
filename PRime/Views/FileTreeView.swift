import SwiftUI

/// The changed files as folders. Picking one brings its diff into view.
struct FileTreeView: View {
    let model: FilesModel
    let review: DiffReview

    var body: some View {
        @Bindable var model = model
        let query = model.filter.trimmingCharacters(in: .whitespaces)
        // While filtering, every match is shown, whatever is folded.
        let rows = query.isEmpty ? model.tree.rows(collapsed: model.collapsedFolders)
            : FileTree(files: model.files.filter { $0.filename.localizedCaseInsensitiveContains(query) }).rows(collapsed: [])
        let comments = review.commentCounts

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter files", text: $model.filter).textFieldStyle(.plain)
                if !model.filter.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { model.filter = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Theme.surface, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            .padding(8)

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { row in
                        if let file = row.file {
                            FileRow(name: row.name, depth: row.depth, file: file,
                                    comments: comments[file.filename] ?? 0,
                                    viewed: model.viewed?[file.filename],
                                    isSelected: model.selected == file.filename) { model.reveal(file.filename) }
                        } else {
                            folder(row)
                        }
                    }
                    if rows.isEmpty && !query.isEmpty {
                        Text("No matching files").font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
        .background(Theme.canvas)
    }

    private func folder(_ row: FileTree.Row) -> some View {
        let collapsed = model.filter.isEmpty && model.collapsedFolders.contains(row.id)
        return Button {
            // Folding means nothing while every match is shown.
            guard model.filter.isEmpty else { return }
            if model.collapsedFolders.remove(row.id) == nil { model.collapsedFolders.insert(row.id) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 11)
                Image(systemName: "folder.fill").foregroundStyle(Theme.blue.opacity(0.75))
                Text(row.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .padding(.leading, CGFloat(row.depth) * 12 + 4)
            .frame(height: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Folder \(row.name), \(collapsed ? "collapsed" : "expanded")")
    }
}

private struct FileRow: View {
    let name: String
    let depth: Int
    let file: ChangedFile
    let comments: Int
    let viewed: ViewedState?
    let isSelected: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 5) {
                Image(systemName: file.symbol)
                    .foregroundStyle(isSelected ? .white : file.statusColor)
                    .frame(width: 13)
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(file.status == "removed")
                    .foregroundStyle(isSelected ? .white : viewed == .viewed ? .secondary : .primary)
                Spacer(minLength: 4)
                Group {
                    if comments > 0 {
                        Label("\(comments)", systemImage: "bubble.right").labelStyle(CountStyle())
                    }
                    if viewed == .viewed {
                        Image(systemName: "checkmark").help("Viewed")
                    } else if viewed == .dismissed {
                        Image(systemName: "circle.fill").font(.system(size: 6))
                            .foregroundStyle(isSelected ? .white : .orange)
                            .help("Changed since you viewed it")
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
            }
            .font(.system(size: 12))
            .padding(.leading, CGFloat(depth) * 12 + 18)
            .padding(.trailing, 7)
            .frame(height: 24)
            .background(isSelected ? Theme.blue : hovering ? Color.primary.opacity(0.05) : .clear,
                        in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(file.filename)  +\(file.additions) −\(file.deletions)")
        .accessibilityLabel("\(file.filename), \(file.status)\(viewed == .viewed ? ", viewed" : "")")
    }
}

private struct CountStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title.monospacedDigit()
        }
    }
}

extension ChangedFile {
    var symbol: String {
        switch status {
        case "added": "plus.square"
        case "removed": "minus.square"
        case "renamed", "copied": "arrow.right.square"
        default: "dot.square"
        }
    }

    var statusColor: Color {
        switch status {
        case "added": .green
        case "removed": .red
        case "renamed", "copied": .blue
        default: .orange
        }
    }
}
