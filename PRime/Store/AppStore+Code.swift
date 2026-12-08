import Foundation

/// Small, session-only caches for content that can be displayed while GitHub is checked.
struct RecentContent<Key: Hashable, Value> {
    let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []

    subscript(key: Key) -> Value? { values[key] }

    mutating func store(_ value: Value, for key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        values[key] = value
        if order.count > capacity { values.removeValue(forKey: order.removeFirst()) }
    }

    mutating func remove(_ key: Key) {
        order.removeAll { $0 == key }
        values.removeValue(forKey: key)
    }
}

nonisolated struct CodeFileContent: Sendable {
    let file: CodeFile
    let lines: [String]
    let colors: [[SyntaxSpan]]
}

/// What has been read of repositories' code, kept so that going back shows it at once.
struct CodeBrowser {
    /// The branch picked for a repository, by "owner/name".
    var refs: [String: String] = [:]
    var branches: [String: [Branch]] = [:]
    var folders: [CodeLocation: CodeListing] = [:]
    var files = RecentContent<CodeLocation, CodeFileContent>(capacity: 16)
}

extension AppStore {
    /// The root of a repository on the branch last picked for it.
    func codeRoot(of repo: Repo) -> CodeLocation {
        CodeLocation(repo: repo, ref: code.refs[repo.fullName] ?? repo.defaultBranch ?? "HEAD")
    }

    /// Opens a folder or file. One step deeper replaces the code page rather than stacking another on it;
    /// back and forward remember the way.
    func browse(_ location: CodeLocation) {
        code.refs[location.repo.fullName] = location.ref
        if location.path.isEmpty {
            showCodeRoot(of: location.repo)
        } else if case .code = path.last {
            path[path.count - 1] = .code(location)
        } else {
            path.append(.code(location))
        }
    }

    /// Returns to the repository's own page, with its Code tab showing.
    private func showCodeRoot(of repo: Repo) {
        var target = path
        if case .code = target.last { target.removeLast() }
        let isBelow: Bool = if case .repo(let below) = target.last ?? selected {
            below.id == repo.id
        } else if target.isEmpty, case .repo(let page) = selection {
            page.id == repo.id
        } else {
            false
        }
        if !isBelow { target.append(.repo(repo)) }
        path = target
        repoTab = .code
    }

    /// Reads a folder, then the last commit of each entry and the README. Throws only if the folder can't be read.
    func loadFolder(_ location: CodeLocation) async throws {
        #if DEBUG
        if isDemo {
            code.folders[location] = try DemoData.folder(location)
            return
        }
        #endif
        let session = generation
        var listing = try await service.folder(location)
        guard !Task.isCancelled, session == generation else { return }
        // Nothing moved since the last look, so what was read about these files still holds.
        if let known = code.folders[location], known.head == listing.head {
            listing.commits = known.commits
            listing.readme = known.readme
        }
        code.folders[location] = listing

        async let readme: Void = loadReadme(for: listing, at: location, session: session)
        let missing = listing.entries.map(\.path).filter { listing.commits[$0] == nil }
        // Capped: a folder of thousands would cost many slow requests.
        let wanted = Array(missing.prefix(200))
        for start in stride(from: 0, to: wanted.count, by: GitHubService.commitBatchSize) {
            guard !Task.isCancelled, session == generation else { return }
            let batch = Array(wanted[start..<min(start + GitHubService.commitBatchSize, wanted.count)])
            // The names are already on screen; without the commits they are still usable.
            guard let commits = try? await service.lastCommits(of: batch, in: location.repo, at: listing.head),
                  !Task.isCancelled, session == generation,
                  code.folders[location]?.head == listing.head else { break }
            code.folders[location]?.commits.merge(commits) { $1 }
        }
        await readme
    }

    private func loadReadme(for listing: CodeListing, at location: CodeLocation, session: Int) async {
        guard listing.readme == nil, let entry = listing.readmeEntry else { return }
        var file = location
        file.path = entry.path
        file.isDirectory = false
        if let text = try? await service.file(file).text,
           !Task.isCancelled, session == generation,
           code.folders[location]?.head == listing.head {
            code.folders[location]?.readme = text
        }
    }

    func file(_ location: CodeLocation) async throws -> CodeFile {
        #if DEBUG
        if isDemo { return try DemoData.file(location) }
        #endif
        return try await service.file(location)
    }

    func loadFileContent(_ location: CodeLocation) async throws -> CodeFileContent {
        let session = generation
        let file = try await file(location)
        try Task.checkCancellation()
        guard session == generation else { throw CancellationError() }
        let known = code.files[location]
        if let known, known.file == file {
            code.files.store(known, for: location)
            return known
        }

        let content = await Task.detached {
            let lines = file.lines
            return CodeFileContent(file: file, lines: lines,
                                   colors: SyntaxHighlighter.colors(forFile: lines, path: location.path))
        }.value
        try Task.checkCancellation()
        guard session == generation else { throw CancellationError() }
        let bytes = max(file.size, file.text?.utf8.count ?? 0, file.image?.count ?? 0)
        if bytes <= 512_000 {
            code.files.store(content, for: location)
        } else {
            code.files.remove(location)
        }
        return content
    }

    func loadBranches(of repo: Repo) async {
        #if DEBUG
        if isDemo {
            code.branches[repo.fullName] = DemoData.branches
            return
        }
        #endif
        guard code.branches[repo.fullName] == nil else { return }
        let session = generation
        if let branches = try? await service.branches(of: repo), session == generation {
            code.branches[repo.fullName] = branches
        }
    }
}
