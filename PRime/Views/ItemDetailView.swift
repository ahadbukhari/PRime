import SwiftUI

struct ItemDetailView: View {
    let store: AppStore

    @State private var item: WorkItem
    @State private var detail: ItemDetail?
    @State private var tab = 0
    @State private var comment = ""
    @State private var preview = false
    @FocusState private var commentFocused: Bool
    @State private var isLoading = false
    @State private var isActing = false
    @State private var message: String?
    @State private var failed = false
    @State private var pendingMerge: MergeMethod?
    @State private var confirmClose = false
    @AppStorage("mergeMethod") private var preferredMethod = MergeMethod.merge

    init(item: WorkItem, store: AppStore) {
        self.store = store
        _item = State(initialValue: item)
    }

    private var isOwn: Bool { item.author == store.viewer?.login }
    private var isOpen: Bool { item.state == .open }
    private var canAct: Bool { detail != nil && !isActing && !store.isDemo }
    private var trimmedComment: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: item.url) {
                Avatar(url: item.authorAvatar, login: item.repo.isEmpty ? item.author : item.repo, size: 20)
                Text(item.reference).lineLimit(1)
            } actions: {
                if isActing { ProgressView().controlSize(.small) }
                if item.kind != .draft && item.state != .merged {
                    Button(isOpen ? "Close" : "Reopen", systemImage: isOpen ? "xmark.circle" : "arrow.uturn.backward.circle") {
                        if isOpen {
                            confirmClose = true
                        } else {
                            perform("Reopened #\(item.number).") { [item] in try await store.service.setState(item, open: true) }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAct)
                }
            }
            if let message {
                HStack {
                    Image(systemName: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? .red : .green)
                    Text(message)
                    Spacer()
                    Button("Dismiss") { self.message = nil }
                }
                .padding(10)
                .background((failed ? Color.red : .green).opacity(0.1))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if item.kind == .pullRequest {
                        actions
                    }
                    fields
                    if item.kind == .pullRequest {
                        Picker("Section", selection: $tab) {
                            Text("Conversation").tag(0)
                            Text("Files (\(detail?.files.count ?? 0))").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    if tab == 0 {
                        conversation
                    } else {
                        FilesView(files: detail?.files ?? [], isLoading: isLoading)
                    }
                    Text("Last updated \(item.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            if item.kind != .draft && tab == 0 {
                composer
            }
        }
        .confirmationDialog("Merge #\(item.number) into \(item.baseBranch ?? "the base branch")?",
                            isPresented: Binding(get: { pendingMerge != nil },
                                                 set: { if !$0 { pendingMerge = nil } }),
                            presenting: pendingMerge) { method in
            Button(method.label) {
                perform("Merged #\(item.number).") { [item] in try await store.service.merge(item, method: method) }
            }
        }
        .confirmationDialog("Close #\(item.number)\(item.kind == .pullRequest ? " without merging" : "")?",
                            isPresented: $confirmClose) {
            Button("Close", role: .destructive) {
                perform("Closed #\(item.number).") { [item] in try await store.service.setState(item, open: false) }
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            ItemTile(item: item, size: 68)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    Pill(text: item.isDraftPR ? "Draft" : item.kind == .draft ? "Draft item" : item.state.rawValue.capitalized,
                         color: item.tint)
                    ReviewBadge(status: item.reviewStatus)
                    if isOpen && item.mergeable == "CONFLICTING" {
                        Pill(text: "Merge conflicts", icon: "exclamationmark.triangle.fill", color: .red)
                    }
                    LabelChips(labels: item.labels)
                }
            }
        }
    }

    private var fields: some View {
        FieldGroup {
            Field(label: "author") {
                HStack(spacing: 8) {
                    Avatar(url: item.authorAvatar, login: item.author, size: 20)
                    Text(item.author)
                }
            }
            if !item.repo.isEmpty {
                Field(label: "repository") { Text(item.repo).textSelection(.enabled) }
            }
            if let head = item.headBranch, let base = item.baseBranch {
                Field(label: "branch") {
                    Text("\(head) → \(base)").font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                }
            }
            if item.kind == .pullRequest {
                Field(label: "changes") {
                    HStack(spacing: 10) {
                        Text("+\(item.additions)").foregroundStyle(.green)
                        Text("−\(item.deletions)").foregroundStyle(.red)
                        Spacer()
                        if item.ciStatus != .none {
                            CIIndicator(status: item.ciStatus)
                            Text(item.ciStatus == .success ? "Checks passed" : item.ciStatus == .failure ? "Checks failed" : "Checks running")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    /// Why some actions are unavailable, shown under the buttons.
    private var actionNote: String? {
        if store.isDemo { return "Actions are turned off while showing demo data." }
        if detail == nil { return isLoading ? "Loading details…" : "Details couldn't be loaded, so actions are off." }
        if item.isDraftPR { return "Draft pull requests can't be merged." }
        if item.mergeable == "CONFLICTING" { return "Resolve the merge conflicts before merging." }
        if !isOwn && trimmedComment.isEmpty { return "To request changes, write your feedback in the comment box first." }
        return nil
    }

    @ViewBuilder
    private var actions: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    MergeButton(methods: item.mergeMethods, commits: item.commitCount, preferred: $preferredMethod,
                                canMerge: !item.isDraftPR && item.mergeable != "CONFLICTING" && canAct
                                    && !item.mergeMethods.isEmpty) { pendingMerge = $0 }

                    if !isOwn {
                        Button("Approve", systemImage: "checkmark") {
                            let note = trimmedComment
                            perform("Pull request approved.", clearsComment: true) { [item] in
                                try await store.service.submitReview(item, event: "APPROVE", body: note)
                            }
                        }
                        .buttonStyle(ActionStyle(color: Color(hex: "1F8F45"), prominent: true))
                        .disabled(!canAct)
                        Button("Request Changes", systemImage: "exclamationmark.bubble") {
                            let note = trimmedComment
                            perform("Changes requested.", clearsComment: true) { [item] in
                                try await store.service.submitReview(item, event: "REQUEST_CHANGES", body: note)
                            }
                        }
                        .buttonStyle(ActionStyle(color: Color(hex: "C2620A")))
                        .disabled(trimmedComment.isEmpty || !canAct)
                    }
                }
                if let actionNote {
                    Label(actionNote, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var conversation: some View {
        ConversationView(item: item, detail: detail, isLoading: isLoading, actions: CommentActions(
            canReact: canAct,
            react: { subject, content, add in
                perform(add ? "Reaction added." : "Reaction removed.") {
                    try await store.service.setReaction(content, on: subject, added: add)
                }
            },
            quote: item.kind == .draft ? nil : { quote($0) }))
    }

    private func quote(_ source: ItemComment) {
        let quoted = source.body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        comment = (comment.isEmpty ? "" : comment + "\n\n") + "\(quoted)\n\n"
        preview = false
        commentFocused = true
    }

    private var composer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                if preview {
                    ScrollView {
                        MarkdownView(text: trimmedComment.isEmpty ? "Nothing to preview." : comment)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(height: 140)
                    .background(Theme.canvas, in: .rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
                } else {
                    TextField("Write a comment… Markdown is supported", text: $comment, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...8)
                        .focused($commentFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.canvas, in: .rect(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
                }
                HStack(spacing: 10) {
                    Picker("Mode", selection: $preview) {
                        Image(systemName: "pencil").tag(false).help("Write")
                        Image(systemName: "eye").tag(true).help("Preview")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    ControlGroup {
                        Button("Bold", systemImage: "bold") { insert("**bold text**") }
                        Button("Code", systemImage: "chevron.left.forwardslash.chevron.right") { insert("`code`") }
                        Button("Quote", systemImage: "text.quote") { insert("\n> quote") }
                        Button("Task List", systemImage: "checklist") { insert("\n- [ ] task") }
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                    .disabled(preview)
                    Spacer()
                    Button("Comment") {
                        let text = trimmedComment
                        perform("Comment posted.", clearsComment: true) { [item] in
                            try await store.service.postComment(item, body: text)
                        }
                    }
                    .buttonStyle(ActionStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(trimmedComment.isEmpty || !canAct)
                    .help("Post comment (⌘↩)")
                }
            }
            .padding(14)
        }
    }

    private func insert(_ snippet: String) {
        let text = comment.isEmpty ? String(snippet.drop { $0 == "\n" }) : comment + (snippet.hasPrefix("\n") ? "" : " ") + snippet
        comment = text
        commentFocused = true
    }

    private func load() async {
        guard item.kind != .draft else { return }
        #if DEBUG
        if store.isDemo {
            detail = DemoData.detail(for: item)
            return
        }
        #endif
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await store.service.detail(for: item)
            detail = loaded
            item = loaded.item
        } catch {
            if !Task.isCancelled { show(error.localizedDescription, failed: true) }
        }
    }

    private func perform(_ success: String, clearsComment: Bool = false,
                         _ action: @escaping () async throws -> Void) {
        guard !isActing else { return }
        isActing = true
        message = nil
        Task {
            do {
                try await action()
                if clearsComment {
                    comment = ""
                    preview = false
                }
                show(success, failed: false)
                await load()
                await store.refresh(everything: false)
            } catch {
                show(error.localizedDescription, failed: true)
            }
            isActing = false
        }
    }

    private func show(_ text: String, failed: Bool) {
        message = text
        self.failed = failed
    }
}

struct FilesView: View {
    let files: [ChangedFile]
    let isLoading: Bool

    var body: some View {
        LazyVStack(spacing: 12) {
            ForEach(files) { FileDiff(file: $0, startsExpanded: files.count <= 5) }
            if files.isEmpty {
                if isLoading { ProgressView() } else { Text("No changed files").foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Header strip of the detail pane: back button, context, actions.
struct DetailBar<Context: View, Actions: View>: View {
    let store: AppStore
    let url: URL?
    @ViewBuilder let context: Context
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                context
                Spacer(minLength: 8)
                actions
                if let url {
                    Link(destination: url) { Image(systemName: "safari") }
                        .foregroundStyle(.primary)
                        .help("Open on GitHub")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 20)
            .frame(height: 46)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

private struct FileDiff: View {
    let file: ChangedFile
    @State private var expanded: Bool

    init(file: ChangedFile, startsExpanded: Bool) {
        self.file = file
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                    Text(file.filename).font(.callout.monospaced()).lineLimit(1).truncationMode(.head)
                    if file.status != "modified" { Pill(text: file.status, color: .blue) }
                    Spacer()
                    Text("+\(file.additions)").foregroundStyle(.green)
                    Text("−\(file.deletions)").foregroundStyle(.red)
                }
                .font(.caption.monospacedDigit())
                .padding(10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if expanded {
                Divider()
                diff
            }
        }
        .card(padding: 0)
    }

    @ViewBuilder
    private var diff: some View {
        if let patch = file.patch {
            let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
            // Very large patches are truncated to keep scrolling smooth.
            let shown = Array(lines.prefix(600).enumerated())
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : String(line))
                            .font(.system(.caption, design: .monospaced))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DiffColor.background(for: line))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
                .padding(.vertical, 6)
            }
            if lines.count > shown.count {
                Text("\(lines.count - shown.count) more lines not shown.")
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            }
        } else {
            Text("Binary file or diff too large to display.")
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }

}
