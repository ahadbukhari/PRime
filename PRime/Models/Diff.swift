import Foundation

// Laying out the changed files of a pull request.

/// Whether the viewer has ticked a file off, as GitHub keeps it.
nonisolated enum ViewedState: String, Sendable, Decodable {
    case viewed = "VIEWED"
    case unviewed = "UNVIEWED"
    /// Ticked off, then changed by a later push.
    case dismissed = "DISMISSED"
}

nonisolated enum DiffStyle: String, CaseIterable, Sendable {
    case unified = "Unified"
    case split = "Side by Side"
}

extension ChangedFile {
    /// Changed lines beyond which a diff waits to be asked for.
    nonisolated static let largeChange = 1000

    /// Written by a tool, so rarely worth reading line by line.
    nonisolated var isGenerated: Bool {
        let name = (filename as NSString).lastPathComponent
        let lockFiles = ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Gemfile.lock",
                         "composer.lock", "poetry.lock", "uv.lock", "Package.resolved", "go.sum", "Podfile.lock"]
        let endings = [".min.js", ".min.css", ".js.map", ".css.map", ".pb.go", "_pb2.py", ".pb.swift", ".g.dart"]
        return lockFiles.contains(name) || endings.contains { name.hasSuffix($0) } || name.contains(".generated.")
    }

    /// Why the diff stays folded behind a button. Nil for ordinary files.
    nonisolated var deferralReason: String? {
        guard patch != nil else { return nil }
        if isGenerated { return "Generated file" }
        if additions + deletions > Self.largeChange { return "Large diff" }
        return nil
    }
}

/// One row of a side-by-side diff.
nonisolated enum SplitRow: Identifiable, Hashable, Sendable {
    /// A hunk header or note, across both sides.
    case full(DiffLine)
    /// The old file on the left, the new one on the right. An unchanged line is on both.
    case pair(left: DiffLine?, right: DiffLine?)

    var id: String {
        switch self {
        case .full(let line): "f\(line.id)"
        case .pair(let left, let right): "p\(left?.id ?? -1):\(right?.id ?? -1)"
        }
    }

    func contains(_ id: DiffLine.ID) -> Bool {
        switch self {
        case .full(let line): line.id == id
        case .pair(let left, let right): left?.id == id || right?.id == id
        }
    }

    /// Sets each run of removed lines beside the added lines that follow it.
    static func pairing(_ lines: [DiffLine]) -> [SplitRow] {
        var rows: [SplitRow] = []
        var removed: [DiffLine] = [], added: [DiffLine] = [], notes: [DiffLine] = []

        func flush() {
            for index in 0..<max(removed.count, added.count) {
                rows.append(.pair(left: index < removed.count ? removed[index] : nil,
                                  right: index < added.count ? added[index] : nil))
            }
            rows += notes.map(SplitRow.full)
            (removed, added, notes) = ([], [], [])
        }

        for line in lines {
            switch line.kind {
            case .deletion:
                // Removals after additions begin a new block.
                if !added.isEmpty { flush() }
                removed.append(line)
            case .addition:
                added.append(line)
            case .note:
                // "No newline at end of file" can fall between the two halves of a block.
                notes.append(line)
            case .context:
                flush()
                rows.append(.pair(left: line, right: line))
            case .hunk:
                flush()
                rows.append(.full(line))
            }
        }
        flush()
        return rows
    }
}

/// The changed files as folders, in the order the tree and the diffs show them.
nonisolated struct FileTree: Sendable {
    nonisolated enum Node: Sendable {
        /// `name` covers several levels when a folder holds nothing but another folder.
        case folder(name: String, path: String, children: [Node])
        case file(ChangedFile)
    }

    nonisolated struct Row: Identifiable, Sendable {
        let id: String
        let name: String
        let depth: Int
        /// Nil for a folder.
        let file: ChangedFile?
    }

    let roots: [Node]

    init(files: [ChangedFile]) {
        roots = Self.nodes(files.map { ($0.filename.split(separator: "/").map(String.init)[...], $0) }, under: "")
    }

    private static func nodes(_ entries: [(parts: ArraySlice<String>, file: ChangedFile)], under parent: String) -> [Node] {
        var folders: [String: [(ArraySlice<String>, ChangedFile)]] = [:]
        var files: [ChangedFile] = []
        for (parts, file) in entries {
            if parts.count > 1, let first = parts.first {
                folders[first, default: []].append((parts.dropFirst(), file))
            } else {
                files.append(file)
            }
        }
        let folderNodes: [Node] = folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
            var name = key
            var path = parent.isEmpty ? key : "\(parent)/\(key)"
            var inner = folders[key] ?? []
            // Join folders that only lead to one other folder.
            while let next = inner.first?.0.first, inner.allSatisfy({ $0.0.count > 1 && $0.0.first == next }) {
                name += "/\(next)"
                path += "/\(next)"
                inner = inner.map { ($0.0.dropFirst(), $0.1) }
            }
            return .folder(name: name, path: path, children: nodes(inner, under: path))
        }
        return folderNodes + files.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
            .map(Node.file)
    }

    /// Every file, top to bottom.
    var files: [ChangedFile] {
        rows(collapsed: []).compactMap(\.file)
    }

    /// The visible rows; what is inside a collapsed folder is left out.
    func rows(collapsed: Set<String>) -> [Row] {
        var result: [Row] = []
        func walk(_ nodes: [Node], depth: Int) {
            for node in nodes {
                switch node {
                case .folder(let name, let path, let children):
                    // The slash keeps a folder's id from matching a file's.
                    result.append(Row(id: path + "/", name: name, depth: depth, file: nil))
                    if !collapsed.contains(path + "/") { walk(children, depth: depth + 1) }
                case .file(let file):
                    result.append(Row(id: file.filename, name: (file.filename as NSString).lastPathComponent,
                                      depth: depth, file: file))
                }
            }
        }
        walk(roots, depth: 0)
        return result
    }
}

/// A patch parsed and coloured once, away from the main thread.
nonisolated struct PreparedDiff: Sendable {
    let patch: String
    let lines: [DiffLine]
    let splitRows: [SplitRow]
    /// Coloured stretches of each line, by line id. Lines without any are missing.
    let colors: [DiffLine.ID: [SyntaxSpan]]
    /// What changed within each replaced line, by line id.
    let emphasis: [DiffLine.ID: [Range<Int>]]
    let ignoresWhitespace: Bool

    /// Nothing is left to mark once whitespace is set aside.
    var hasOnlyWhitespaceChanges: Bool {
        ignoresWhitespace && !lines.contains { $0.kind == .addition || $0.kind == .deletion }
    }

    @concurrent
    static func make(patch: String, path: String, ignoringWhitespace: Bool = false) async -> PreparedDiff {
        var lines = DiffLine.parse(patch)
        if ignoringWhitespace { lines = DiffLine.ignoringWhitespace(lines) }
        return PreparedDiff(patch: patch, lines: lines, splitRows: SplitRow.pairing(lines),
                            colors: SyntaxHighlighter.colors(for: lines, path: path),
                            emphasis: WordDiff.ranges(in: lines, ignoringWhitespace: ignoringWhitespace),
                            ignoresWhitespace: ignoringWhitespace)
    }
}
