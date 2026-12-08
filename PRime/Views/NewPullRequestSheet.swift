import SwiftUI

struct NewPullRequestSheet: View {
    let store: AppStore
    /// Called with the new pull request once GitHub has it.
    let created: (WorkItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var repoID: String?
    @State private var branches: [Branch] = []
    @State private var base = ""
    @State private var head = ""
    @State private var comparison: BranchComparison?
    @State private var title = ""
    @State private var text = ""
    /// What was filled in automatically, so that anything typed by hand is never overwritten.
    @State private var suggested = (title: "", body: "")
    @State private var draft = false
    @State private var preview = false
    @State private var isLoading = false
    @State private var isSending = false
    @State private var error: String?

    init(initial: Repo?, store: AppStore, created: @escaping (WorkItem) -> Void) {
        self.store = store
        self.created = created
        _repoID = State(initialValue: initial.flatMap { $0.isArchived ? nil : $0.id })
    }

    private var targets: [Repo] { store.repos.filter { !$0.isArchived } }
    private var repo: Repo? { targets.first { $0.id == repoID } }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canCreate: Bool {
        repo != nil && !head.isEmpty && !base.isEmpty && head != base && !trimmedTitle.isEmpty
            && (comparison?.ahead ?? 1) > 0 && !isSending && !store.isDemo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile(symbol: "arrow.triangle.pull", color: .green, size: 30)
                Text("New Pull Request").font(.title3.bold())
            }
            Form {
                Picker("Repository", selection: $repoID) {
                    Text("Choose a repository…").tag(String?.none)
                    ForEach(targets) { Text($0.fullName).tag(String?.some($0.id)) }
                }
                Picker("Merge from", selection: $head) {
                    Text("Choose a branch…").tag("")
                    ForEach(branches) { Text($0.name).tag($0.name) }
                }
                .disabled(branches.isEmpty)
                Picker("Into", selection: $base) {
                    Text("Choose a branch…").tag("")
                    ForEach(branches) { Text($0.name).tag($0.name) }
                }
                .disabled(branches.isEmpty)
            }
            status
            TextField("Title", text: $title).textFieldStyle(.roundedBorder)
            HStack {
                Text("Description")
                Spacer()
                Picker("Mode", selection: $preview) {
                    Text("Write").tag(false)
                    Text("Preview").tag(true)
                }
                .segmentedStyle()
            }
            Group {
                if preview {
                    ScrollView {
                        MarkdownView(text: text.isEmpty ? "Nothing to preview." : text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                } else {
                    TextEditor(text: $text).font(.body)
                }
            }
            .frame(height: 160)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            Toggle("Create as draft", isOn: $draft)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if store.isDemo { Text("Disabled with demo data").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: create) {
                    LoadingLabel(draft ? "Create Draft" : "Create Pull Request",
                                 working: draft ? "Creating Draft…" : "Creating Pull Request…", isWorking: isSending)
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canCreate)
                    .help("Create (⌘↩)")
            }
        }
        .padding(20)
        .frame(width: 560)
        .task(id: repoID) { await loadBranches() }
        .task(id: [repoID ?? "", base, head]) { await compare() }
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 8) {
            if isLoading {
                ProgressView().controlSize(.small)
                Text("Loading…")
            } else if !head.isEmpty && head == base {
                Label("Choose two different branches.", systemImage: "exclamationmark.triangle.fill")
            } else if let comparison {
                if comparison.ahead == 0 {
                    Label("\(head) has nothing that \(base) lacks.", systemImage: "exclamationmark.triangle.fill")
                } else {
                    Label("\(comparison.ahead) commit\(comparison.ahead == 1 ? "" : "s")",
                          systemImage: "point.3.connected.trianglepath.dotted")
                    Label("\(comparison.files)\(comparison.files >= 300 ? "+" : "") file\(comparison.files == 1 ? "" : "s")",
                          systemImage: "doc")
                    if comparison.behind > 0 { Text("\(comparison.behind) behind \(base)") }
                }
            } else if repo != nil && branches.count == 1 {
                Text("This repository has only one branch. Push another one first.")
            } else {
                Text("Push your branch to GitHub, then choose it here.")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func loadBranches() async {
        branches = []
        base = ""
        head = ""
        comparison = nil
        error = nil
        guard let repo else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var loaded: [Branch]
            #if DEBUG
            loaded = store.isDemo ? DemoData.branches : try await store.service.branches(of: repo)
            #else
            loaded = try await store.service.branches(of: repo)
            #endif
            guard !Task.isCancelled else { return }
            branches = loaded
            base = loaded.first { $0.name == repo.defaultBranch }?.name ?? ""
            head = loaded.first { $0.name != base }?.name ?? ""
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func compare() async {
        comparison = nil
        guard let repo, !head.isEmpty, !base.isEmpty, head != base else { return }
        error = nil
        do {
            let result: BranchComparison
            #if DEBUG
            result = store.isDemo ? DemoData.comparison : try await store.service.compare(base: base, head: head, in: repo.fullName)
            #else
            result = try await store.service.compare(base: base, head: head, in: repo.fullName)
            #endif
            guard !Task.isCancelled else { return }
            comparison = result
            let next = result.suggestion(for: head)
            if title.isEmpty || title == suggested.title { title = next.title }
            if text.isEmpty || text == suggested.body { text = next.body }
            suggested = next
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func create() {
        guard canCreate, let repo else { return }
        let request = NewPullRequest(title: trimmedTitle, head: head, base: base, body: text, draft: draft)
        isSending = true
        error = nil
        Task {
            do {
                let item = try await store.service.createPullRequest(request, in: repo.fullName)
                dismiss()
                created(item)
                await store.refresh(everything: false)
            } catch {
                self.error = error.localizedDescription
                isSending = false
            }
        }
    }
}
