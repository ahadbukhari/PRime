import SwiftUI

/// A folder or file below a repository's root, with the way back up above it.
struct CodeBrowserView: View {
    let location: CodeLocation
    let store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: location.webURL) {
                Breadcrumbs(location: location, store: store)
            } actions: {
                Button("Copy Path", systemImage: "doc.on.doc") { Pasteboard.copy(location.path) }
                    .headerButtonStyle()
                    .help("Copy path")
            }
            RepoSectionBar(repo: location.repo, selection: .code) { tab in
                guard tab != .code else { return }
                store.browse(store.codeRoot(of: location.repo))
                store.repoTab = tab
            }
            ScrollView {
                Group {
                    if location.isDirectory {
                        CodeFolderView(location: location, store: store)
                            .frame(maxWidth: 860)
                    } else {
                        CodeFileView(location: location, store: store)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Repository, folders and file, each but the last a link.
private struct Breadcrumbs: View {
    let location: CodeLocation
    let store: AppStore

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                Button(location.repo.name) {
                    var root = location
                    root.path = ""
                    root.isDirectory = true
                    store.browse(root)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.blue)
                ForEach(location.trail, id: \.path) { step in
                    Text("/").foregroundStyle(.tertiary)
                    if step.path == location.path {
                        Text(step.name).fontWeight(.semibold).textSelection(.enabled)
                    } else {
                        Button(step.name) { store.browse(step) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.blue)
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .scrollIndicators(.never)
        .defaultScrollAnchor(.trailing, for: .initialOffset)
    }
}

/// The branch picker, the latest commit, the files and the README of a folder, laid out as on github.com.
struct CodeFolderView: View {
    let location: CodeLocation
    let store: AppStore

    @State private var error: String?

    private var listing: CodeListing? { store.code.folders[location] }

    private struct LoadKey: Equatable {
        let location: CodeLocation
        let updated: Date?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                BranchPicker(location: location, store: store)
                Spacer(minLength: 0)
                if let listing, listing.commitCount > 0 {
                    Link(destination: commitsURL) {
                        Label(counted(listing.commitCount, "commit"), systemImage: "clock.arrow.circlepath")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Show the history on GitHub")
                }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            if let listing {
                if listing.head.isEmpty {
                    Text("This repository is empty").foregroundStyle(.secondary)
                } else {
                    files(listing)
                    if let readme = listing.readme, let entry = listing.readmeEntry {
                        readmeCard(readme, entry: entry)
                    }
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
            }
        }
        .onChange(of: location) { error = nil }
        .task(id: LoadKey(location: location, updated: store.lastUpdated)) {
            do {
                try await store.loadFolder(location)
                error = nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var commitsURL: URL {
        location.repo.url.appending(path: "commits/\(location.ref)\(location.path.isEmpty ? "" : "/\(location.path)")")
    }

    private func files(_ listing: CodeListing) -> some View {
        VStack(spacing: 0) {
            if let latest = listing.latest {
                HStack(spacing: 8) {
                    Avatar(url: latest.avatar, login: latest.author, size: 22)
                    Text(latest.author).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    Text(latest.headline).foregroundStyle(.secondary).lineLimit(1).help(latest.headline)
                    Spacer(minLength: 8)
                    Link(latest.shortOID, destination: location.repo.url.appending(path: "commit/\(latest.oid)"))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(latest.date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.system(size: 13))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.04))
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            LazyVStack(spacing: 0) {
                if !location.path.isEmpty {
                    Button { store.browse(location.parent) } label: {
                        CodeRow(symbol: "folder.fill", tint: Theme.blue, name: "..", commit: nil)
                    }
                    .buttonStyle(.plain)
                    .help("Parent folder")
                    .accessibilityLabel("Parent folder")
                }
                ForEach(listing.entries) { entry in
                    if entry.id != listing.entries.first?.id || !location.path.isEmpty {
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                    row(entry, commit: listing.commits[entry.path])
                }
            }
        }
        .background(Theme.surface)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }

    private func row(_ entry: CodeEntry, commit: CommitSummary?) -> some View {
        var target = location
        target.path = entry.path
        target.isDirectory = entry.kind == .folder
        return Button {
            // A submodule lives in another repository, which GitHub knows how to find.
            if entry.kind == .submodule {
                var page = target
                page.isDirectory = true
                NSWorkspace.shared.open(page.webURL)
            } else {
                store.browse(target)
            }
        } label: {
            CodeRow(symbol: entry.symbol, tint: entry.kind == .folder ? Theme.blue : .secondary,
                    name: entry.name, commit: commit)
        }
        .buttonStyle(.plain)
        .help(entry.kind == .submodule ? "Submodule: opens on GitHub" : entry.kind == .symlink ? "Symbolic link" : "")
        .contextMenu {
            Link(destination: target.webURL) { Label("Open on GitHub", systemImage: "safari") }
            Button("Copy Path", systemImage: "doc.on.doc") { Pasteboard.copy(entry.path) }
        }
    }

    private func readmeCard(_ text: String, entry: CodeEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(entry.name, systemImage: "book")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Rectangle().fill(Theme.line).frame(height: 1)
            Group {
                if CodeListing.isMarkdown(entry.name) {
                    MarkdownView(text: text)
                } else {
                    Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Theme.surface, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
        .padding(.top, 6)
    }
}

private extension CodeEntry {
    var symbol: String {
        switch kind {
        case .folder: "folder.fill"
        case .file: "doc"
        case .symlink: "arrow.up.forward.square"
        case .submodule: "shippingbox.fill"
        }
    }
}

/// Name, last commit message and when, in three columns.
private struct CodeRow: View {
    let symbol: String
    let tint: Color
    let name: String
    let commit: CommitSummary?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 90, maxWidth: 230, alignment: .leading)
            Text(commit?.headline ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let commit {
                    Text(commit.date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                } else {
                    Text("")
                }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: 78, alignment: .trailing)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(hovering ? Color.primary.opacity(0.05) : .clear)
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }
}

private struct BranchPicker: View {
    let location: CodeLocation
    let store: AppStore

    private var branches: [Branch] {
        let known = store.code.branches[location.repo.fullName] ?? []
        // The branch on screen is always listed, even before the others arrive.
        return known.contains { $0.name == location.ref } ? known : [Branch(name: location.ref, updated: nil)] + known
    }

    var body: some View {
        Menu {
            Picker("Branch", selection: Binding(get: { location.ref }, set: pick)) {
                ForEach(branches, id: \.name) { branch in
                    Text(branch.name == location.repo.defaultBranch ? "\(branch.name) (default)" : branch.name)
                        .tag(branch.name)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(location.ref, systemImage: "arrow.triangle.branch")
                .lineLimit(1)
        }
        .fixedSize()
        .help("Switch branch")
        .task(id: location.repo.id) { await store.loadBranches(of: location.repo) }
    }

    private func pick(_ ref: String) {
        guard ref != location.ref else { return }
        var target = location
        target.ref = ref
        if target.path.isEmpty {
            store.code.refs[location.repo.fullName] = ref
        } else {
            store.browse(target)
        }
    }
}

// MARK: - Files

private struct CodeFileView: View {
    let location: CodeLocation
    let store: AppStore

    @State private var refreshedContent: CodeFileContent?
    @State private var isRefreshing = false
    private var content: CodeFileContent? { refreshedContent ?? store.code.files[location] }
    @State private var error: String?
    @State private var showsSource = false

    private var isMarkdown: Bool { CodeListing.isMarkdown(location.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            if let content {
                card(content)
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
            }
        }
        .task {
            isRefreshing = true
            defer { isRefreshing = false }
            do {
                refreshedContent = try await store.loadFileContent(location)
                error = nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func card(_ content: CodeFileContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if isMarkdown && content.file.text != nil {
                    Picker("View", selection: $showsSource) {
                        Text("Preview").tag(false)
                        Text("Code").tag(true)
                    }
                    .segmentedStyle()
                    .controlSize(.regular)
                }
                if isRefreshing {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel("Checking for file changes")
                        .help("Checking for file changes…")
                }
                Text(summary(content))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(location.ref)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let text = content.file.text {
                    Button("Copy File", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help(content.file.isTruncated ? "Copy the part shown" : "Copy file")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            Rectangle().fill(Theme.line).frame(height: 1)
            contents(content)
            if content.file.isTruncated {
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack {
                    Text("This file is too large to show in full.").foregroundStyle(.secondary)
                    Link("View it on GitHub", destination: location.webURL)
                }
                .font(.callout)
                .padding(14)
            }
        }
        .background(Theme.surface)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }

    private func summary(_ content: CodeFileContent) -> String {
        let size = Int64(content.file.size).formatted(.byteCount(style: .file))
        return content.file.text == nil ? size : "\(counted(content.lines.count, "line")) · \(size)"
    }

    @ViewBuilder
    private func contents(_ content: CodeFileContent) -> some View {
        if let data = content.file.image, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: min(image.size.width, 800), maxHeight: 600)
                .frame(maxWidth: .infinity)
                .padding(20)
        } else if let text = content.file.text, !content.file.isBinary {
            if isMarkdown && !showsSource {
                MarkdownView(text: text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            } else if content.lines.isEmpty {
                Text("This file is empty").foregroundStyle(.secondary).padding(14)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(content.lines.indices, id: \.self) { index in
                        line(content, index)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .padding(.vertical, 8)
            }
        } else {
            HStack {
                Text("PRime can't show this kind of file.").foregroundStyle(.secondary)
                Link("View it on GitHub", destination: location.webURL)
            }
            .font(.callout)
            .padding(14)
        }
    }

    private func line(_ content: CodeFileContent, _ index: Int) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(index + 1)")
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 44, alignment: .trailing)
            Text(AttributedString(code: content.lines[index],
                                  spans: index < content.colors.count ? content.colors[index] : []))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
        }
        .padding(.vertical, 1)
    }
}
